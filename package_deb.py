#!/usr/bin/env python3
"""把 dist/ 下的 dylib 与 control 打成 RootHide(roothide) 可安装 deb（ar + xz）。

包内路径带 var/jb 前缀（roothide 的 dpkg 会重定向到隐藏 jbroot），
Architecture 固定 iphoneos-arm64e，与既往 CtCleaner / DNSFast 出包方式一致。
"""
import io
import os
import plistlib
import shutil
import subprocess
import sys
import tarfile

W = os.path.dirname(os.path.abspath(__file__))
DIST = os.path.join(W, "dist")
DATA_SRC = os.path.join(DIST, "Library")
CTL = os.path.join(W, "control")
WORK = os.path.join(W, "pkgwork")
PREFIX = "var/jb/Library"

VERSION = "1.0.0"
for line in open(os.path.join(CTL, "control"), encoding="utf-8"):
    if line.startswith("Version: "):
        VERSION = line.split(":", 1)[1].strip()
        break

OUT = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
    DIST, f"BaiduTBad_{VERSION}_RootHide.deb")

# 只注入百度贴吧主 App
BUNDLES = ["com.baidu.tieba"]
FILTER_PLIST = plistlib.dumps({"Filter": {"Bundles": BUNDLES}}, fmt=plistlib.FMT_BINARY)

# 注入过滤 plist 必须与 dylib 同名同目录，ElleKit 才认
PLIST_PATH = os.path.join(DATA_SRC, "MobileSubstrate/DynamicLibraries/BaiduTBad.plist")
os.makedirs(os.path.dirname(PLIST_PATH), exist_ok=True)
with open(PLIST_PATH, "wb") as fh:
    fh.write(FILTER_PLIST)

shutil.rmtree(WORK, ignore_errors=True)
os.makedirs(WORK)


def entries(root):
    out = []
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames.sort()
        filenames.sort()
        rel = os.path.relpath(dirpath, root)
        dname = PREFIX if rel == "." else PREFIX + "/" + rel.replace(os.sep, "/")
        out.append((dname, os.path.join(root, rel) if rel != "." else root, True))
        for f in sorted(filenames):
            r = os.path.relpath(os.path.join(dirpath, f), root).replace(os.sep, "/")
            out.append((PREFIX + "/" + r, os.path.join(root, r), False))
    return out


def add_tar(t, name, src, isdir, mode):
    ti = tarfile.TarInfo(name)
    ti.uid = ti.gid = 0
    ti.uname = "root"
    ti.gname = "wheel"
    ti.mtime = 0
    if isdir:
        ti.type = tarfile.DIRTYPE
        ti.mode = 0o755
        t.addfile(ti)
    else:
        st = os.lstat(src)
        ti.type = tarfile.REGTYPE
        ti.mode = mode
        ti.size = st.st_size
        with open(src, "rb") as fh:
            t.addfile(ti, fh)


def add_bytes_tar(t, name, data, mode):
    ti = tarfile.TarInfo(name)
    ti.uid = ti.gid = 0
    ti.uname = "root"
    ti.gname = "wheel"
    ti.mtime = 0
    ti.type = tarfile.REGTYPE
    ti.mode = mode
    ti.size = len(data)
    t.addfile(ti, io.BytesIO(data))


data_tar = os.path.join(WORK, "data.tar")
with tarfile.open(data_tar, "w", format=tarfile.GNU_FORMAT) as t:
    for name, src, isdir in entries(DATA_SRC):
        if src.endswith(".plist"):
            add_bytes_tar(t, name, FILTER_PLIST, 0o644)
        else:
            mode = 0o755 if (isdir or src.endswith(".dylib")) else 0o644
            add_tar(t, name, src, isdir, mode)

control_tar = os.path.join(WORK, "control.tar")
with tarfile.open(control_tar, "w", format=tarfile.GNU_FORMAT) as t:
    ti = tarfile.TarInfo("./")
    ti.type = tarfile.DIRTYPE
    ti.mode = 0o755
    ti.uid = ti.gid = 0
    ti.uname = ti.gname = "root"
    ti.mtime = 0
    ti.size = 0
    t.addfile(ti)
    ctl_path = os.path.join(CTL, "control")
    st = os.stat(ctl_path)
    ti = tarfile.TarInfo("./control")
    ti.type = tarfile.REGTYPE
    ti.mode = 0o644
    ti.uid = ti.gid = 0
    ti.uname = ti.gname = "root"
    ti.size = st.st_size
    ti.mtime = int(st.st_mtime)
    with open(ctl_path, "rb") as fh:
        t.addfile(ti, fh)

for f in ("data", "control"):
    p = os.path.join(WORK, f + ".tar")
    subprocess.check_call(["xz", "-9e", "-f", "-k", p])

with open(os.path.join(WORK, "debian-binary"), "w") as fh:
    fh.write("2.0\n")

if os.path.exists(OUT):
    os.remove(OUT)
subprocess.check_call(
    ["ar", "rc", OUT, "debian-binary", "control.tar.xz", "data.tar.xz"], cwd=WORK)
print("built", OUT, os.path.getsize(OUT), "bytes")
