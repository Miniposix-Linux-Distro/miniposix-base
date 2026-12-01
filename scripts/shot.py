#!/usr/bin/env python3
"""Screenshot helper for the QEMU test runs.

    python3 scripts/shot.py shots 6 1.0      # 6 shots, 1.0 s apart -> build/shots/
    python3 scripts/shot.py serial "ls /"    # type a line into the serial console
"""
import os
import socket
import struct
import sys
import time
import zlib

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MON = os.path.join(REPO, "build/mon.sock")
SERIAL = os.path.join(REPO, "build/serial.sock")
SHOTS = os.path.join(REPO, "build/shots")


def hmp(cmd):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(3)
    s.connect(MON)
    try:
        s.recv(65536)
    except Exception:
        pass
    s.sendall((cmd + "\n").encode())
    data = b""
    try:
        while True:
            chunk = s.recv(65536)
            if not chunk:
                break
            data += chunk
            if b"(qemu)" in data:
                break
    except Exception:
        pass
    s.close()
    return data.decode(errors="replace")


def ppm_to_png(src, dst):
    with open(src, "rb") as f:
        data = f.read()
    if not data.startswith(b"P6"):
        raise SystemExit("not a P6 ppm")
    fields = []
    i = 2
    while len(fields) < 3:
        while i < len(data) and data[i : i + 1].isspace():
            i += 1
        if data[i : i + 1] == b"#":
            while i < len(data) and data[i : i + 1] != b"\n":
                i += 1
            continue
        j = i
        while j < len(data) and not data[j : j + 1].isspace():
            j += 1
        fields.append(int(data[i:j]))
        i = j
    i += 1
    w, h, _maxv = fields
    px = data[i : i + w * h * 3]
    raw = b"".join(b"\x00" + px[y * w * 3 : (y + 1) * w * 3] for y in range(h))

    def chunk(kind, payload):
        body = kind + payload
        return (
            struct.pack(">I", len(payload))
            + body
            + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)
        )

    png = (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(raw, 6))
        + chunk(b"IEND", b"")
    )
    with open(dst, "wb") as f:
        f.write(png)


def shots(count, interval):
    os.makedirs(SHOTS, exist_ok=True)
    for n in range(count):
        ppm = os.path.join(SHOTS, f"shot{n:02d}.ppm")
        png = os.path.join(SHOTS, f"shot{n:02d}.png")
        out = hmp(f"screendump {ppm}")
        if not os.path.exists(ppm):
            time.sleep(0.6)
        if os.path.exists(ppm):
            ppm_to_png(ppm, png)
            os.remove(ppm)
            print(f"{png}", flush=True)
        else:
            print(f"shot{n:02d}: failed {out.strip()[:80]}", flush=True)
        time.sleep(interval)


def serial(line, wait=2.0):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(1.0)
    s.connect(SERIAL)
    time.sleep(0.3)
    try:
        s.recv(65536)
    except Exception:
        pass
    s.sendall((line + "\n").encode())
    end = time.time() + wait
    data = b""
    while time.time() < end:
        try:
            chunk = s.recv(65536)
            if not chunk:
                break
            data += chunk
        except socket.timeout:
            continue
    s.close()
    sys.stdout.write(data.decode(errors="replace"))


if __name__ == "__main__":
    mode = sys.argv[1] if len(sys.argv) > 1 else "shots"
    if mode == "shots":
        n = int(sys.argv[2]) if len(sys.argv) > 2 else 5
        dt = float(sys.argv[3]) if len(sys.argv) > 3 else 1.0
        shots(n, dt)
    elif mode == "convert":
        ppm_to_png(sys.argv[2], sys.argv[3])
    elif mode == "serial":
        serial(sys.argv[2] if len(sys.argv) > 2 else "echo hello")
    else:
        print(__doc__)
