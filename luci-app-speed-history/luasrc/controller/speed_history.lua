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

local VERSION   = "1.1.0"
local PKG       = "luci-app-speed-history"
local CONFIG    = "speed_history"
local STATE_DIR = "/etc/speed-history"
local DAYS_DIR  = STATE_DIR .. "/days"
local RUN_DIR   = "/tmp/speed-history"
local HEARTBEAT = RUN_DIR .. "/heartbeat"
local REPO      = "balyiyen/luci-app-speed-history"
local UPDATE_CACHE = RUN_DIR .. "/update-cache.json"
local DATE_RE   = "^%d%d%d%d%-%d%d%-%d%d$"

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

local function days_list(today)
    local days = {}
    local seen = {}
    local out = sys.exec("ls -1 " .. DAYS_DIR .. " 2>/dev/null") or ""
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

local function read_json(path)
    local raw = fs.readfile(path)
    if not raw or raw == "" then return nil end
    local ok, obj = pcall(jsonc.parse, raw)
    if ok then return obj end
    return nil
end

local function read_day(date)
    local raw = fs.readfile(DAYS_DIR .. "/" .. date .. ".json")
    if not raw or raw == "" then return nil end
    local ok, obj = pcall(jsonc.parse, raw)
    if not ok or type(obj) ~= "table" then return nil end
    if type(obj.hourly) ~= "table" then obj.hourly = {} end
    if type(obj.devices) ~= "table" then obj.devices = {} end
    return obj
end

-- Highest download throughput (bytes/s) recorded in the stored history so far.
-- Used as the automatic line cap when speed_history.main.line_speed is empty.
local function max_seen_dl()
    local best = 0
    local today = os.date("%Y-%m-%d")
    local out = sys.exec("ls -1 " .. DAYS_DIR .. " 2>/dev/null") or ""
    for name in out:gmatch("[^\r\n]+") do
        local d = name:match("^(%d%d%d%d%-%d%d%-%d%d)%.json$")
        if d and d <= today then
            local day = read_day(d)
            if day and type(day.hourly) == "table" then
                for i = 1, 24 do
                    local e = day.hourly[i]
                    if type(e) == "table" then
                        local v = tonumber(e.dl) or 0
                        if v > best then best = v end
                    end
                end
            end
        end
    end
    return best
end

local function empty_day(date, iface)
    local hourly = {}
    for i = 1, 24 do
        hourly[i] = { dl = 0, dl_at = "", ul = 0, ul_at = "" }
    end
    return {
        v = 1,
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

    if op == "autoupdate" then
        local val = (http.formvalue("value") == "1") and "1" or "0"
        uci:set(CONFIG, "main", "auto_update", val)
        uci:commit(CONFIG)
        -- The collector reads auto_update from UCI at startup, so reload it.
        sys.call("/etc/init.d/speed_history reload >/dev/null 2>&1")
        http.write_json({ status = "ok", auto_update = (val == "1") })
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

    local days = days_list(today)
    local exists = false
    for _, d in ipairs(days) do
        if d == date then exists = true break end
    end
    if not exists then
        date = today
    end

    local st = heartbeat()
    local data = read_day(date)
    if not data and date == today then
        data = empty_day(today, st.iface)
    end

    local iface = cfg_str("interface", "")
    if iface == "" then iface = st.iface end
    if iface == "" and data and data.iface then iface = data.iface end

    http.write_json({
        ok = true,
        version = installed_version() or VERSION,
        today = today,
        date = date,
        days = days,
        config = {
            interface = iface or "",
            line_mbps = line_speed_cfg(),
            max_seen_bps = max_seen_dl(),
            sample_ms = cfg_num("sample_ms", 1000),
            retention_days = cfg_num("retention_days", 30),
            auto_update = (uci:get(CONFIG, "main", "auto_update") ~= "0")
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
