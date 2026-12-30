-- SPDX-License-Identifier: MIT
-- Speed History - LuCI controller.

module("luci.controller.speed_history", package.seeall)

local fs         = require "nixio.fs"
local sys        = require "luci.sys"
local util       = require "luci.util"
local jsonc      = require "luci.jsonc"
local http       = require "luci.http"
local dispatcher = require "luci.dispatcher"
local uci        = require("luci.model.uci").cursor()

local VERSION   = "1.4.0"
local PKG       = "luci-app-speed-history"
local CONFIG    = "speed_history"
local STATE_DIR = "/etc/speed-history"
local DAYS_DIR  = STATE_DIR .. "/days"
local RUN_DIR   = "/tmp/speed-history"
local RAM_DAYS_DIR = RUN_DIR .. "/data/days"
local STORAGE_STATUS = RUN_DIR .. "/storage.json"
local HEARTBEAT = RUN_DIR .. "/heartbeat"
local REPO      = "balyiyen/luci-app-speed-history"
local UPDATE_CACHE = RUN_DIR .. "/update-cache.json"
local DATE_RE   = "^%d%d%d%d%-%d%d%-%d%d$"
-- Anonymous feedback relay (Cloudflare Worker in feedback-worker/). Empty =
-- the feedback button is hidden on the page.
local FEEDBACK_URL = "https://speed-history-feedback.speed-history-feedback-worker.workers.dev/feedback"

function index()
    entry({"admin", "services", "speed_history"},
          template("speed_history/main"), _("📈 Speed History"), 61).dependent = false

    entry({"admin", "services", "speed_history", "api"},
          call("action_api")).leaf = true
end

local function cfg_str(key, default)
    local v = uci:get(CONFIG, "main", key)
    if v == nil or v == "" then return default end
    return tostring(v)
end

local function cfg_num(key, default)
    local v = tonumber(uci:get(CONFIG, "main", key))
    if not v then return default end
    return v
end

-- Line cap in Mbps; 0 means automatic (highest download seen so far).
local function line_speed_cfg()
    local v = cfg_num("line_speed", 0)
    if v < 0 then v = 0 end
    return v
end

local function read_json(path)
    local raw = fs.readfile(path)
    if not raw or raw == "" then return nil end
    local ok, obj = pcall(jsonc.parse, raw)
    if ok then return obj end
    return nil
end

local function storage_cfg()
    local v = cfg_str("storage", "ram")
    if v ~= "ram" and v ~= "flash" and v ~= "usb" then v = "ram" end
    return v
end

local function usb_flush_seconds_cfg()
    local v = cfg_num("usb_flush_seconds", 600)
    v = math.floor(v + 0.5)
    if v < 60 then v = 60 end
    if v > 86400 then v = 86400 end
    return v
end

local function unescape_mount(s)
    s = s:gsub("\\040", " "):gsub("\\011", "\t"):gsub("\\012", "\n"):gsub("\\134", "\\")
    return s
end

local function is_external_dev(dev)
    return dev:match("^/dev/sd[a-z]+%d*$") ~= nil
        or dev:match("^/dev/hd[a-z]+%d*$") ~= nil
        or dev:match("^/dev/mmcblk[1-9]%d*$") ~= nil
        or dev:match("^/dev/mmcblk[1-9]%d*p%d+$") ~= nil
end

local function external_mounts()
    local out, seen = {}, {}
    local raw = fs.readfile("/proc/mounts")
    if not raw then return out end
    for line in raw:gmatch("[^\n]+") do
        local dev, mp, fstype = line:match("^(%S+)%s+(%S+)%s+(%S+)")
        if dev and is_external_dev(dev)
           and not fstype:match("^(tmpfs|devtmpfs|proc|sysfs|squashfs|overlay|iso9660|udf|autofs|none)$") then
            mp = unescape_mount(mp)
            if mp ~= "/" and not seen[mp] and fs.access(mp, "w") then
                seen[mp] = true
                out[#out + 1] = mp
            end
        end
    end
    return out
end

local function resolve_storage(selected)
    selected = selected or storage_cfg()
    if selected == "flash" then
        return { mode = "flash", wanted = "flash", dir = DAYS_DIR,
                 flush_sec = 1800, mount = "", fallback = false }
    end
    if selected == "usb" then
        local mounts = external_mounts()
        if #mounts > 0 then
            local mp = mounts[1]
            return { mode = "usb", wanted = "usb", dir = mp .. "/speed-history/days",
                     flush_sec = usb_flush_seconds_cfg(), mount = mp, fallback = false }
        end
        return { mode = "ram", wanted = "usb", dir = RAM_DAYS_DIR,
                 flush_sec = 60, mount = "", fallback = true }
    end
    return { mode = "ram", wanted = "ram", dir = RAM_DAYS_DIR,
             flush_sec = 60, mount = "", fallback = false }
end

-- Prefer the directory the collector daemon is actually using (it reports it
-- in /tmp/speed-history/storage.json), but only when it matches the current
-- UCI selection. Otherwise derive the effective storage from the config.
local function effective_storage()
    local st = read_json(STORAGE_STATUS)
    if type(st) == "table" and type(st.dir) == "string" and st.dir ~= ""
       and st.wanted == storage_cfg()
       and (st.mode == "ram" or st.mode == "flash" or st.mode == "usb") then
        return {
            mode = st.mode,
            wanted = st.wanted,
            dir = st.dir,
            flush_sec = tonumber(st.flush_sec) or 60,
            mount = st.mount or "",
            fallback = (st.fallback == true)
        }
    end
    return resolve_storage()
end

local function move_day_files(from_dir, to_dir)
    if not from_dir or not to_dir or from_dir == to_dir or not fs.access(from_dir) then
        return
    end
    sys.call("mkdir -p " .. util.shellquote(to_dir))
    if not fs.access(to_dir) then return end
    local out = sys.exec("ls -1 " .. util.shellquote(from_dir) .. " 2>/dev/null") or ""
    for name in out:gmatch("[^\r\n]+") do
        if name:match("^%d%d%d%d%-%d%d%-%d%d%.json$") then
            local src = from_dir .. "/" .. name
            local dst = to_dir .. "/" .. name
            local data = fs.readfile(src)
            if data then
                local ok = fs.writefile(dst, data)
                if ok then fs.unlink(src) end
            end
        end
    end
end

local function days_list(today, days_dir)
    local days = {}
    local seen = {}
    local out = sys.exec("ls -1 " .. util.shellquote(days_dir) .. " 2>/dev/null") or ""
    for name in out:gmatch("[^\r\n]+") do
        local d = name:match("^(%d%d%d%d%-%d%d%-%d%d)%.json$")
        if d and not seen[d] and d <= today then
            seen[d] = true
            days[#days + 1] = d
        end
    end
    if not seen[today] then
        days[#days + 1] = today
    end
    table.sort(days, function(a, b) return a > b end)
    return days
end

local function read_day(days_dir, date)
    local raw = fs.readfile(days_dir .. "/" .. date .. ".json")
    if not raw or raw == "" then return nil end
    local ok, obj = pcall(jsonc.parse, raw)
    if not ok or type(obj) ~= "table" then return nil end
    -- Version 1 files were recorded with the old broken interval timer.
    if tonumber(obj.v) ~= 2 then return nil end
    if type(obj.hourly) ~= "table" then obj.hourly = {} end
    if type(obj.devices) ~= "table" then obj.devices = {} end
    return obj
end

-- Highest download and upload throughput (bytes/s) recorded in the stored
-- history so far. The download peak is the automatic line cap when
-- speed_history.main.line_speed is empty; the upload peak is the base for
-- upload percentages (the line cap setting is a download speed).
local function max_seen(days_dir)
    local best_dl, best_ul = 0, 0
    local today = os.date("%Y-%m-%d")
    local out = sys.exec("ls -1 " .. util.shellquote(days_dir) .. " 2>/dev/null") or ""
    for name in out:gmatch("[^\r\n]+") do
        local d = name:match("^(%d%d%d%d%-%d%d%-%d%d)%.json$")
        if d and d <= today then
            local day = read_day(days_dir, d)
            if day and type(day.hourly) == "table" then
                for i = 1, 24 do
                    local e = day.hourly[i]
                    if type(e) == "table" then
                        local dl = tonumber(e.dl) or 0
                        if dl > best_dl then best_dl = dl end
                        local ul = tonumber(e.ul) or 0
                        if ul > best_ul then best_ul = ul end
                    end
                end
            end
        end
    end
    return { dl = best_dl, ul = best_ul }
end

local function empty_day(date, iface)
    local hourly = {}
    for i = 1, 24 do
        hourly[i] = { dl = 0, dl_at = "", ul = 0, ul_at = "" }
    end
    return {
        v = 2,
        day = date,
        iface = iface or "",
        hourly = hourly,
        devices = {},
        updated = 0
    }
end

local function heartbeat()
    local st = { running = false, last_seen = 0, last_seen_at = "", iface = "", age = -1 }
    local raw = fs.readfile(HEARTBEAT)
    if not raw or raw == "" then return st end
    local ts, iface = raw:match("^(%d+)%s+(%S+)")
    ts = tonumber(ts)
    if not ts then return st end
    st.last_seen = ts
    st.last_seen_at = os.date("%H:%M:%S", ts)
    if iface and iface ~= "-" then st.iface = iface end
    st.age = os.time() - ts
    st.running = (st.age >= -5 and st.age <= 15)
    return st
end

-- --- self-update ---------------------------------------------------------
-- Installed version comes from the package database; the newest stable tag
-- comes from GitHub Releases. Comparison is numeric (v1.0.10 > v1.0.9) and
-- the opkg "-rN" release suffix is ignored.

local function installed_version()
    local raw = fs.readfile("/usr/lib/opkg/info/" .. PKG .. ".control")
    if raw then
        local v = raw:match("\nVersion:%s*([^\n]+)") or raw:match("^Version:%s*([^\n]+)")
        if v then return util.trim(v) end
    end

    raw = fs.readfile("/lib/apk/db/installed")
    if raw then
        local wanted = false
        for line in raw:gmatch("[^\n]+") do
            local p = line:match("^P:(.+)$")
            if p then
                wanted = (util.trim(p) == PKG)
            elseif wanted then
                local v = line:match("^V:(.+)$")
                if v then return util.trim(v) end
            end
        end
    end

    return nil
end

local function ver_parts(v)
    local s = tostring(v or ""):match("^[vV]?([%d%.]+)") or "0"
    local t = {}
    for n in s:gmatch("%d+") do t[#t + 1] = tonumber(n) end
    return t
end

local function ver_cmp(a, b)
    local x, y = ver_parts(a), ver_parts(b)
    for i = 1, math.max(#x, #y) do
        local xi, yi = x[i] or 0, y[i] or 0
        if xi ~= yi then return (xi > yi) and 1 or -1 end
    end
    return 0
end

-- Published stable tags, newest first; cached for 15 minutes so automatic
-- page checks stay well inside GitHub's anonymous rate limit.
local function remote_tags(force)
    local cache = read_json(UPDATE_CACHE)
    if not force and cache and cache.ts and cache.tags and (os.time() - (tonumber(cache.ts) or 0)) < 900 then
        return cache.tags
    end

    local out = sys.exec("curl -fsSL --connect-timeout 6 --max-time 12 " ..
        "-H 'User-Agent: " .. PKG .. "' " ..
        "'https://api.github.com/repos/" .. REPO .. "/releases?per_page=30' 2>/dev/null")
    out = out and util.trim(out) or ""

    -- A GitHub releases listing is always a JSON array; anything else means
    -- the API was unreachable (no network, DNS failure, rate limit, 404).
    if out == "" or out:sub(1, 1) ~= "[" then return nil end

    local tags = {}
    local pos = 1
    while true do
        local s, e, tag = out:find('"tag_name"%s*:%s*"([^"]+)"', pos)
        if not s then break end
        local nxt = out:find('"tag_name"', e + 1) or (#out + 1)
        local chunk = out:sub(e, nxt)
        if not chunk:find('"prerelease"%s*:%s*true') and not chunk:find('"draft"%s*:%s*true') then
            tags[#tags + 1] = tag
        end
        pos = nxt
    end

    sys.call("mkdir -p " .. util.shellquote(RUN_DIR))
    fs.writefile(UPDATE_CACHE, jsonc.stringify({ ts = os.time(), tags = tags }))
    return tags
end

local function newest_tag(tags)
    local best = nil
    for _, tag in ipairs(tags or {}) do
        if not best or ver_cmp(tag, best) > 0 then best = tag end
    end
    return best
end

local function check_token()
    local token = http.formvalue("token") or ""
    return token ~= "" and token == (dispatcher.context.authtoken or "")
end

local function read_trim(path)
    local raw = fs.readfile(path)
    if not raw then return "" end
    return util.trim(raw)
end

local function openwrt_release()
    local out = {}
    local raw = fs.readfile("/etc/openwrt_release")
    if not raw then return out end
    for line in raw:gmatch("[^\r\n]+") do
        local k, v = line:match("^([%w_]+)='([^']*)'")
        if not k then k, v = line:match('^([%w_]+)="([^"]*)"') end
        if k then out[k] = v end
    end
    return out
end

-- Sanitised diagnostics for the feedback button. Contains no passwords,
-- tokens or device names: only package/router versions, settings, storage
-- state, collector state and the last 30 Speed History log lines.
local function diag_payload()
    local rel = openwrt_release()
    local today = os.date("%Y-%m-%d")
    local eff = effective_storage()
    local st = heartbeat()
    local mounts = external_mounts()
    local uptime = 0
    local up_raw = fs.readfile("/proc/uptime")
    if up_raw then
        uptime = math.floor(tonumber(up_raw:match("^(%d+%.?%d*)")) or 0)
    end
    local last_write_at = ""
    local ok_stat, fst = pcall(fs.stat, eff.dir .. "/" .. today .. ".json")
    if ok_stat and type(fst) == "table" and fst.mtime then
        last_write_at = os.date("%H:%M:%S", fst.mtime)
    end
    local logs = util.trim(sys.exec("logread 2>/dev/null | grep -i 'speed[-_]history' | tail -n 30") or "")
    if #logs > 6000 then logs = logs:sub(-6000) end

    local iface = cfg_str("interface", "")
    if iface == "" then iface = st.iface or "" end
    local mx = max_seen(eff.dir)

    return {
        package = PKG,
        version = installed_version() or VERSION,
        router = {
            model = read_trim("/tmp/sysinfo/model"),
            board = read_trim("/tmp/sysinfo/board_name"),
            openwrt = rel.DISTRIB_RELEASE or "",
            target = rel.DISTRIB_TARGET or "",
            arch = rel.DISTRIB_ARCH or "",
            kernel = read_trim("/proc/sys/kernel/osrelease"),
            uptime_seconds = uptime,
            local_time = os.date("%Y-%m-%d %H:%M:%S %z")
        },
        config = {
            interface = iface,
            lan_interface = cfg_str("lan_interface", "br-lan"),
            line_speed_mbps = line_speed_cfg(),
            max_seen_bps = mx.dl,
            max_seen_ul_bps = mx.ul,
            sample_ms = cfg_num("sample_ms", 1000),
            retention_days = cfg_num("retention_days", 30),
            auto_update = (uci:get(CONFIG, "main", "auto_update") ~= "0"),
            storage = storage_cfg(),
            usb_flush_seconds = usb_flush_seconds_cfg()
        },
        storage = {
            wanted = eff.wanted or storage_cfg(),
            active = eff.mode,
            dir = eff.dir,
            mount = eff.mount or "",
            fallback = (eff.fallback == true),
            flush_seconds = eff.flush_sec or 60,
            last_write_at = last_write_at,
            usb_available = (#mounts > 0)
        },
        collector = {
            running = st.running,
            last_seen_at = st.last_seen_at,
            age_seconds = st.age,
            iface = st.iface
        },
        recent_logs = logs
    }
end

local function handle_post()
    if not check_token() then
        http.status(403, "Forbidden")
        http.write_json({ status = "err", msg = "csrf" })
        return
    end

    local op = http.formvalue("op") or ""

    if op == "updatecheck" then
        local cur  = installed_version() or VERSION
        local tags = remote_tags(http.formvalue("force") == "1")
        local best = newest_tag(tags)
        local has  = (best and ver_cmp(best, cur) > 0) and true or false
        local auto = uci:get(CONFIG, "main", "auto_update")
        http.write_json({
            status      = "ok",
            current     = cur,
            latest      = best,
            has_update  = has,
            offline     = (tags == nil),
            auto_update = (auto ~= "0")
        })
        return
    end

    if op == "update" then
        local cur  = installed_version() or VERSION
        local best = newest_tag(remote_tags(true))
        if not best or not best:match("^v?%d[%w%.%-]*$") or ver_cmp(best, cur) <= 0 then
            http.write_json({ status = "err", msg = "latest" })
            return
        end

        local apk   = (sys.call("command -v apk >/dev/null 2>&1") == 0)
        local asset = apk and (PKG .. ".apk") or (PKG .. ".ipk")
        -- Keep the package outside RUN_DIR so a postrm from the old version
        -- can never delete the file that is being installed.
        local file  = "/tmp/speed-history-update." .. (apk and "apk" or "ipk")
        local url   = string.format("https://github.com/%s/releases/download/%s/%s",
                                    REPO, best, asset)

        sys.call("mkdir -p " .. util.shellquote(RUN_DIR))
        fs.unlink(file)
        sys.call(string.format(
            "curl -fsSL --connect-timeout 8 --max-time 90 -o %s %s >/dev/null 2>&1",
            util.shellquote(file), util.shellquote(url)))

        local size = 0
        local ok, st = pcall(fs.stat, file)
        if ok and st then size = tonumber(st.size) or 0 end

        if size < 4000 then
            fs.unlink(file)
            http.write_json({ status = "err", msg = "download" })
            return
        end

        local install = apk
            and string.format("apk add --allow-untrusted %s", util.shellquote(file))
            or  string.format("opkg install %s", util.shellquote(file))

        local job = install .. " >" .. util.shellquote(RUN_DIR .. "/update.log") .. " 2>&1; " ..
            "rm -f " .. util.shellquote(file) .. "; " ..
            "/etc/init.d/speed_history enable >/dev/null 2>&1; " ..
            "/etc/init.d/speed_history restart >/dev/null 2>&1"

        local detach = ""
        if sys.call("command -v setsid >/dev/null 2>&1") == 0 then
            detach = "setsid "
        end
        sys.call(string.format("( %ssh -c %s >/dev/null 2>&1 & ) >/dev/null 2>&1",
            detach, util.shellquote("sleep 3; " .. job)))

        http.write_json({ status = "ok", version = best })
        return
    end

    -- The page has no language of its own: it follows the LuCI interface
    -- language so the theme chrome (menu, logout, footer) and the page text
    -- are always the same language. The TR/EN buttons switch this setting.
    if op == "lang" then
        local val = http.formvalue("value") or ""
        if val ~= "tr" and val ~= "en" then
            http.write_json({ status = "err", msg = "lang" })
            return
        end
        uci:set("luci", "main", "lang", val)
        if uci:commit("luci") == false then
            http.write_json({ status = "err", msg = "commit" })
            return
        end
        http.write_json({ status = "ok", lang = val })
        return
    end

    -- Line cap (Mbps): empty/0 = automatic (highest download seen so far).
    if op == "linespeed" then
        local raw = util.trim(http.formvalue("value") or "")
        local num = 0
        if raw ~= "" and raw ~= "auto" and raw ~= "0" then
            num = tonumber(raw)
            if not num or num ~= num or num < 1 or num > 100000 then
                http.write_json({ status = "err", msg = "range" })
                return
            end
            num = math.floor(num * 1000 + 0.5) / 1000
        end
        uci:set(CONFIG, "main", "line_speed", (num == 0) and "" or tostring(num))
        if uci:commit(CONFIG) == false then
            http.write_json({ status = "err", msg = "commit" })
            return
        end
        http.write_json({ status = "ok", line_mbps = num })
        return
    end

    -- Storage location: ram (default), flash or usb. The collector is
    -- restarted around the change so its current day is flushed first and
    -- existing day files can follow the move to the new storage.
    if op == "storage" then
        local val = http.formvalue("value") or ""
        if val ~= "ram" and val ~= "flash" and val ~= "usb" then
            http.write_json({ status = "err", msg = "storage" })
            return
        end
        local set_usb = nil
        local raw_min = util.trim(http.formvalue("usb_minutes") or "")
        if raw_min ~= "" then
            local m = tonumber((raw_min:gsub(",", ".")))
            if not m or m ~= m or m < 1 or m > 1440 then
                http.write_json({ status = "err", msg = "minutes" })
                return
            end
            set_usb = math.floor(m * 60 + 0.5)
            if set_usb < 60 then set_usb = 60 end
            if set_usb > 86400 then set_usb = 86400 end
        end
        local old_sel = storage_cfg()
        local old_usb = usb_flush_seconds_cfg()
        local changed = (old_sel ~= val) or (set_usb ~= nil and set_usb ~= old_usb)
        if changed then
            local old_dir = effective_storage().dir
            uci:set(CONFIG, "main", "storage", val)
            if set_usb then
                uci:set(CONFIG, "main", "usb_flush_seconds", tostring(set_usb))
            end
            if uci:commit(CONFIG) == false then
                http.write_json({ status = "err", msg = "commit" })
                return
            end
            sys.call("/etc/init.d/speed_history stop >/dev/null 2>&1")
            local new_eff = effective_storage()
            if new_eff.dir ~= old_dir then
                move_day_files(old_dir, new_eff.dir)
            end
            sys.call("/etc/init.d/speed_history start >/dev/null 2>&1")
        end
        http.write_json({ status = "ok", storage = val,
            usb_flush_seconds = set_usb or usb_flush_seconds_cfg() })
        return
    end

    if op == "autoupdate" then
        local val = (http.formvalue("value") == "1") and "1" or "0"
        uci:set(CONFIG, "main", "auto_update", val)
        uci:commit(CONFIG)
        -- The collector reads auto_update from UCI at startup, so reload it.
        sys.call("/etc/init.d/speed_history reload >/dev/null 2>&1")
        http.write_json({ status = "ok", auto_update = (val == "1") })
        return
    end

    -- Sanitised diagnostics shown/sent by the feedback dialog.
    if op == "diag" then
        http.write_json({ status = "ok", diag = diag_payload() })
        return
    end

    http.status(400, "Bad Request")
    http.write_json({ status = "err", msg = "unknown op" })
end

function action_api()
    http.prepare_content("application/json")
    http.header("Cache-Control", "no-store")

    if (http.getenv("REQUEST_METHOD") or "GET") == "POST" then
        handle_post()
        return
    end

    local today = os.date("%Y-%m-%d")
    local date = http.formvalue("date") or today
    if not date:match(DATE_RE) or date > today then
        date = today
    end

    local eff = effective_storage()
    local active_dir = eff.dir
    local selected = storage_cfg()
    local mounts = external_mounts()
    local last_write_at = ""
    local ok_stat, fst = pcall(fs.stat, active_dir .. "/" .. today .. ".json")
    if ok_stat and type(fst) == "table" and fst.mtime then
        last_write_at = os.date("%H:%M:%S", fst.mtime)
    end

    local days = days_list(today, active_dir)
    local exists = false
    for _, d in ipairs(days) do
        if d == date then exists = true break end
    end
    if not exists then
        date = today
    end

    local st = heartbeat()
    local data = read_day(active_dir, date)
    if not data and date == today then
        data = empty_day(today, st.iface)
    end

    local iface = cfg_str("interface", "")
    if iface == "" then iface = st.iface end
    if iface == "" and data and data.iface then iface = data.iface end
    local mx = max_seen(active_dir)

    http.write_json({
        ok = true,
        version = installed_version() or VERSION,
        today = today,
        date = date,
        days = days,
        config = {
            interface = iface or "",
            line_mbps = line_speed_cfg(),
            max_seen_bps = mx.dl,
            max_seen_ul_bps = mx.ul,
            sample_ms = cfg_num("sample_ms", 1000),
            retention_days = cfg_num("retention_days", 30),
            auto_update = (uci:get(CONFIG, "main", "auto_update") ~= "0"),
            storage = selected,
            storage_active = eff.mode,
            storage_dir = active_dir,
            storage_mount = eff.mount or "",
            storage_fallback = (eff.fallback == true),
            storage_usb_available = (#mounts > 0),
            storage_usb_mount = mounts[1] or "",
            usb_flush_seconds = usb_flush_seconds_cfg(),
            flush_seconds = eff.flush_sec or 60,
            last_write_at = last_write_at,
            feedback_url = FEEDBACK_URL
        },
        status = {
            running = st.running,
            last_seen = st.last_seen,
            last_seen_at = st.last_seen_at,
            age = st.age
        },
        data = data
    })
end
