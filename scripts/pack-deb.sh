#!/bin/bash
set -euo pipefail
ROOT="$1"; CONTROL="$2"; OUT="$3"
python3 - "$ROOT" "$CONTROL" "$OUT" <<'PY'
import io, os, sys, tarfile
root, control, out = sys.argv[1:4]
raw = open(control).read()
lines = raw.splitlines()
# control 空行会让 dpkg 解析失败:直接报错,不静默过滤
if any(not l.strip() for l in lines):
    raise SystemExit("control contains blank line")
if not lines:
    raise SystemExit("control is empty")
size = sum(os.path.getsize(os.path.join(d, f)) for d, _, fs in os.walk(root) for f in fs) // 1024 + 1
lines = [l for l in lines if not l.startswith("Installed-Size:")]
ctrl = ("\n".join(lines) + f"\nInstalled-Size: {size}\n").encode()

def tar_xz(build):
    buf = io.BytesIO()
    # USTAR:手机 dpkg 不认 PAX 扩展头(x/g typeflag),禁止使用
    with tarfile.open(fileobj=buf, mode="w:xz", format=tarfile.USTAR_FORMAT) as tf:
        build(tf)
    data = buf.getvalue()
    # 断言无 PAX 扩展头:解压后逐个 tar header 查 typeflag
    import lzma
    raw_tar = lzma.decompress(data)
    offset = 0
    while offset + 512 <= len(raw_tar):
        header = raw_tar[offset:offset + 512]
        if header == b"\0" * 512:
            break
        typeflag = header[156:157]
        assert typeflag not in (b"x", b"g"), f"PAX header in tar: {typeflag}"
        size_field = header[124:136].split(b"\0")[0].strip()
        member_size = int(size_field, 8) if size_field else 0
        offset += 512 + ((member_size + 511) // 512) * 512
    return data

def add_control(tf):
    info = tarfile.TarInfo("./control")
    info.size = len(ctrl); info.mode = 0o644; info.mtime = 0
    tf.addfile(info, io.BytesIO(ctrl))
    for name in ("postinst", "prerm"):
        path = os.path.join("debian", name)
        # 缺失即失败:静默漏打包会让卸载清理失效且无报错
        if not os.path.isfile(path):
            raise SystemExit(f"missing debian/{name}")
        data = open(path, "rb").read()
        if b"\r\n" in data:
            raise SystemExit(f"CRLF in debian/{name}")
        info = tarfile.TarInfo("./" + name)
        info.size = len(data); info.mode = 0o755; info.mtime = 0
        tf.addfile(info, io.BytesIO(data))

def add_data(tf):
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames.sort()
        for name in sorted(dirnames + filenames):
            path = os.path.join(dirpath, name)
            arc = "./" + os.path.relpath(path, root)
            info = tf.gettarinfo(path, arc)
            info.mtime = 0; info.uid = info.gid = 0; info.uname = info.gname = "root"
            if info.isfile():
                with open(path, "rb") as fh:
                    tf.addfile(info, fh)
            else:
                tf.addfile(info)

members = [("debian-binary", b"2.0\n"),
           ("control.tar.xz", tar_xz(add_control)),
           ("data.tar.xz", tar_xz(add_data))]
with open(out, "wb") as f:
    f.write(b"!<arch>\n")
    for name, data in members:
        header = (name + "/").encode().ljust(16, b" ") + b"0".ljust(12, b" ") \
            + b"0".ljust(6, b" ") + b"0".ljust(6, b" ") \
            + b"100644".ljust(8, b" ") + str(len(data)).encode().ljust(10, b" ") + b"`\n"
        assert len(header) == 60
        f.write(header); f.write(data)
        if len(data) % 2:
            f.write(b"\n")
print(out, os.path.getsize(out))
PY
