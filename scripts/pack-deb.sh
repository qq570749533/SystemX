#!/bin/bash
set -euo pipefail
ROOT="$1"; CONTROL="$2"; OUT="$3"
python3 - "$ROOT" "$CONTROL" "$OUT" <<'PY'
import io, os, sys, tarfile
root, control, out = sys.argv[1:4]
lines = [l for l in open(control).read().splitlines() if l.strip()]
size = sum(os.path.getsize(os.path.join(d, f)) for d, _, fs in os.walk(root) for f in fs) // 1024 + 1
ctrl = ("\n".join(lines) + f"\nInstalled-Size: {size}\n").encode()

def tar_xz(build):
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:xz", format=tarfile.PAX_FORMAT) as tf:
        build(tf)
    return buf.getvalue()

def add_control(tf):
    info = tarfile.TarInfo("./control")
    info.size = len(ctrl); info.mode = 0o644; info.mtime = 0
    tf.addfile(info, io.BytesIO(ctrl))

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
