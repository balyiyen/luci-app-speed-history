#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build an architecture-independent OpenWrt .ipk without the SDK.

OpenWrt .ipk files are gzipped tarballs containing debian-binary, data.tar.gz
and control.tar.gz. This mirrors what luci.mk produces so the package can be
installed with `opkg install` on OpenWrt 24.10 and older.
"""
from __future__ import annotations

import gzip
import io
import os
import re
import shutil
import tarfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PKG_DIR = ROOT / "luci-app-speed-history"
DIST_DIR = ROOT / "dist"


def read_makefile() -> dict[str, str]:
    text = (PKG_DIR / "Makefile").read_text(encoding="utf-8")
    # Join backslash-continued lines.
    text = re.sub(r"\\\n\s*", " ", text)
    values: dict[str, str] = {}
    for key in ("PKG_NAME", "PKG_VERSION", "PKG_RELEASE", "PKG_LICENSE",
                "LUCI_DEPENDS", "LUCI_MAINTAINER", "LUCI_URL", "LUCI_DESCRIPTION"):
        m = re.search(rf"^{key}\s*:?=\s*(.*)$", text, re.M)
        values[key] = m.group(1).strip() if m else ""
    m = re.search(r"^define Package/[\w-]+/postrm\n(.*?)^endef", text, re.M | re.S)
    values["postrm"] = m.group(1).replace("$$", "$") if m else ""
    return values


def tar_gz(entries: list[tuple[str, bytes | None, int]], mtime: int) -> bytes:
    buf = io.BytesIO()
    with gzip.GzipFile(filename="", mode="wb", fileobj=buf, mtime=0) as gz:
        with tarfile.open(fileobj=gz, mode="w", format=tarfile.USTAR_FORMAT) as tf:
            for arcname, content, mode in entries:
                ti = tarfile.TarInfo(arcname)
                ti.uid = 0
                ti.gid = 0
                ti.uname = "root"
                ti.gname = "root"
                ti.mtime = mtime
                ti.mode = mode
                if content is None:
                    ti.type = tarfile.DIRTYPE
                    ti.size = 0
                    tf.addfile(ti)
                else:
                    ti.type = tarfile.REGTYPE
                    ti.size = len(content)
                    tf.addfile(ti, io.BytesIO(content))
    return buf.getvalue()


def collect_data() -> list[tuple[str, bytes | None, int]]:
    files: dict[str, tuple[bytes, int]] = {}
    dirs: set[str] = {"."}

    def add(arc: str, src: Path) -> None:
        arc = arc.lstrip("/")
        rel = "./" + arc
        data = src.read_bytes()
        mode = 0o755 if arc.startswith(("etc/init.d/", "etc/uci-defaults/", "usr/bin/")) else 0o644
        files[rel] = (data, mode)
        parts = arc.split("/")
        for i in range(1, len(parts)):
            dirs.add("/".join(parts[:i]))

    root = PKG_DIR / "root"
    for src in sorted(root.rglob("*")):
        if src.is_file():
            add(str(src.relative_to(root)).replace(os.sep, "/"), src)

    luasrc = PKG_DIR / "luasrc"
    for src in sorted(luasrc.rglob("*")):
        if src.is_file():
            sub = str(src.relative_to(luasrc)).replace(os.sep, "/")
            add("usr/lib/lua/luci/" + sub, src)

    entries: list[tuple[str, bytes | None, int]] = [("./", None, 0o755)]
    for d in sorted(dirs - {"."}):
        entries.append(("./" + d, None, 0o755))
    for name in sorted(files):
        data, mode = files[name]
        entries.append((name, data, mode))
    return entries


def build() -> Path:
    mk = read_makefile()
    name = mk["PKG_NAME"]
    version = mk["PKG_VERSION"]
    release = mk["PKG_RELEASE"]
    epoch = int(os.environ.get("SOURCE_DATE_EPOCH", str(int(time.time()))))

    data_entries = collect_data()
    data_size = sum(len(c) for _, c, _ in data_entries if c is not None)
    data_tgz = tar_gz(data_entries, epoch)

    deps = [d.lstrip("+") for d in mk["LUCI_DEPENDS"].split() if d.strip()]
    dep_line = ", ".join(["libc"] + [d for d in deps if d != "libc"])
    desc = re.sub(r"\s+", " ", mk["LUCI_DESCRIPTION"]).strip()
    control_txt = (
        f"Package: {name}\n"
        f"Version: {version}-r{release}\n"
        f"Depends: {dep_line}\n"
        f"Source: /feed/{name}\n"
        f"SourceName: {name}\n"
        f"License: {mk['PKG_LICENSE']}\n"
        f"Section: luci\n"
        f"SourceDateEpoch: {epoch}\n"
        f"URL: {mk['LUCI_URL']}\n"
        f"Maintainer: {mk['LUCI_MAINTAINER']}\n"
        f"Architecture: all\n"
        f"Installed-Size: {data_size}\n"
        f"Description: {desc}\n"
    ).encode("utf-8")

    postinst = (
        b'#!/bin/sh\n'
        b'[ "${IPKG_NO_SCRIPT}" = "1" ] && exit 0\n'
        b'[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0\n'
        b'. ${IPKG_INSTROOT}/lib/functions.sh\n'
        b'default_postinst $0 $@\n'
    )
    postinst_pkg = (
        b'#!/bin/sh\n'
        b'[ -n "${IPKG_INSTROOT}" ] || {\n'
        b'\trm -f /tmp/luci-indexcache /tmp/luci-indexcache.*\n'
        b'\trm -rf /tmp/luci-modulecache/\n'
        b'\tkillall -HUP rpcd 2>/dev/null\n'
        b'}\n'
        b'exit 0\n'
    )
    prerm = (
        b'#!/bin/sh\n'
        b'[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0\n'
        b'. ${IPKG_INSTROOT}/lib/functions.sh\n'
        b'default_prerm $0 $@\n'
    )
    postrm_text = mk["postrm"]
    if not postrm_text.startswith("#!"):
        postrm_text = "#!/bin/sh\n" + postrm_text
    postrm = postrm_text.encode("utf-8")

    control_entries: list[tuple[str, bytes | None, int]] = [
        ("./", None, 0o755),
        ("./control", control_txt, 0o644),
        ("./conffiles", b"/etc/config/speed_history\n", 0o644),
        ("./postinst", postinst, 0o755),
        ("./postinst-pkg", postinst_pkg, 0o755),
        ("./prerm", prerm, 0o755),
    ]
    if mk["postrm"].strip():
        control_entries.append(("./postrm", postrm, 0o755))
    control_tgz = tar_gz(control_entries, epoch)

    outer_entries: list[tuple[str, bytes | None, int]] = [
        ("./debian-binary", b"2.0\n", 0o644),
        ("./data.tar.gz", data_tgz, 0o644),
        ("./control.tar.gz", control_tgz, 0o644),
    ]
    outer = tar_gz(outer_entries, epoch)

    DIST_DIR.mkdir(parents=True, exist_ok=True)
    out = DIST_DIR / f"{name}_{version}-r{release}_all.ipk"
    out.write_bytes(outer)
    stable = DIST_DIR / f"{name}.ipk"
    shutil.copyfile(out, stable)
    print(f"built {out.relative_to(ROOT)} ({len(outer)} bytes)")
    print(f"built {stable.relative_to(ROOT)}")
    return out


if __name__ == "__main__":
    build()
