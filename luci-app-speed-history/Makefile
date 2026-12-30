# SPDX-License-Identifier: MIT
include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-speed-history
PKG_VERSION:=1.3.0
PKG_RELEASE:=1
PKG_LICENSE:=MIT

LUCI_TITLE:=Speed History - hourly and per-device peak bandwidth
LUCI_DESCRIPTION:=Shows which hour of the day hit which total WAN speed and how fast \
 each LAN device got. Samples WAN counters and per-IPv4 nftables counters every second. \
 History is kept in RAM by default; internal flash or USB storage can be selected. \
 Includes an anonymous feedback button (text, screenshot, optional image).
LUCI_DEPENDS:=+luci-base +ucode +ucode-mod-fs +ucode-mod-uci +curl
LUCI_PKGARCH:=all
LUCI_MAINTAINER:=balyiyen <balyiyen@users.noreply.github.com>
LUCI_URL:=https://github.com/balyiyen/luci-app-speed-history

define Package/luci-app-speed-history/conffiles
/etc/config/speed_history
endef

define Package/luci-app-speed-history/postrm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0

# During an upgrade the new core is already unpacked; keep history data,
# runtime state and the nftables table. Never touch /tmp/speed-history here:
# a self-update package may be installing from there.
case "$$1" in *upgrade*) exit 0 ;; esac
if [ -f /usr/share/speed-history/daemon.uc ]; then
	exit 0
fi

nft delete table inet speed_history 2>/dev/null
rm -rf /etc/speed-history /tmp/speed-history
rm -f /tmp/speed-history-update.ipk /tmp/speed-history-update.apk
rm -f /tmp/speed-history-auto-update.ipk /tmp/speed-history-auto-update.apk
rm -f /etc/config/speed_history /etc/config/speed_history-opkg
rm -f /etc/uci-defaults/99_speed_history_line_speed
rm -f /etc/uci-defaults/99_speed_history_v120
rm -rf /usr/share/speed-history
rm -rf /usr/lib/lua/luci/view/speed_history
rm -rf /www/luci-static/resources/speed_history
rm -f /usr/lib/lua/luci/controller/speed_history.lua
rm -rf /tmp/luci-modulecache
rm -f /tmp/luci-indexcache /tmp/luci-indexcache.*
exit 0
endef

include $(TOPDIR)/feeds/luci/luci.mk

# call BuildPackage - OpenWrt buildroot signature
