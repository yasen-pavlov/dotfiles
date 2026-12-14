#!/usr/bin/env python3
"""Pointer events for the nested compositor only (zwlr_virtual_pointer_v1, raw Wayland wire).

usage (with XDG_RUNTIME_DIR and WAYLAND_DISPLAY of the nested Hyprland):
  vpointer.py click X Y [left|right|middle]   move to output pixel X,Y and click
  vpointer.py move X Y                        move only (hover)
  vpointer.py scroll X Y STEPS                move, then wheel STEPS (negative = up)
Coordinates are pixels of the 1920x1200 nested output.
"""
import os
import socket
import struct
import sys
import time

W, H = 1920, 1200
BUTTONS = {"left": 0x110, "right": 0x111, "middle": 0x112}


class Conn:
    def __init__(self):
        path = os.path.join(os.environ["XDG_RUNTIME_DIR"], os.environ["WAYLAND_DISPLAY"])
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.connect(path)
        self.next_id = 2
        self.buf = b""

    def new_id(self):
        i = self.next_id
        self.next_id += 1
        return i

    def send(self, obj, opcode, payload=b""):
        size = 8 + len(payload)
        self.sock.sendall(struct.pack("<II", obj, (size << 16) | opcode) + payload)

    def events(self, timeout=0.5):
        self.sock.settimeout(timeout)
        try:
            while True:
                chunk = self.sock.recv(65536)
                if not chunk:
                    break
                self.buf += chunk
        except socket.timeout:
            pass
        out = []
        while len(self.buf) >= 8:
            obj, word = struct.unpack("<II", self.buf[:8])
            size = word >> 16
            if len(self.buf) < size:
                break
            out.append((obj, word & 0xFFFF, self.buf[8:size]))
            self.buf = self.buf[size:]
        return out


def wl_string(s):
    b = s.encode() + b"\0"
    pad = (4 - len(b) % 4) % 4
    return struct.pack("<I", len(b)) + b + b"\0" * pad


def read_string(data, off):
    (n,) = struct.unpack_from("<I", data, off)
    s = data[off + 4 : off + 4 + n - 1].decode()
    return s, off + 4 + n + ((4 - n % 4) % 4)


def main():
    cmd = sys.argv[1]
    x, y = int(sys.argv[2]), int(sys.argv[3])
    c = Conn()
    registry = c.new_id()
    c.send(1, 1, struct.pack("<I", registry))  # wl_display.get_registry
    globals_ = {}
    for obj, op, data in c.events():
        if obj == registry and op == 0:
            name = struct.unpack_from("<I", data, 0)[0]
            iface, off = read_string(data, 4)
            version = struct.unpack_from("<I", data, off)[0]
            globals_[iface] = (name, version)
    if "zwlr_virtual_pointer_manager_v1" not in globals_ or "wl_seat" not in globals_:
        sys.exit("vpointer: the compositor offers no virtual pointer")

    def bind(iface, version):
        name, _ = globals_[iface]
        oid = c.new_id()
        c.send(registry, 0, struct.pack("<I", name) + wl_string(iface) + struct.pack("<II", version, oid))
        return oid

    seat = bind("wl_seat", 1)
    manager = bind("zwlr_virtual_pointer_manager_v1", 1)
    pointer = c.new_id()
    c.send(manager, 0, struct.pack("<II", seat, pointer))  # create_virtual_pointer
    now = lambda: int(time.monotonic() * 1000) & 0xFFFFFFFF

    # Two absolute moves a pixel apart: the second is a real motion over the target, so the
    # surface under it has pointer focus before the button.
    for dx in (1, 0):
        c.send(pointer, 1, struct.pack("<IIIII", now(), x + dx, y, W, H))  # motion_absolute
        c.send(pointer, 4)  # frame
        c.events(0.05)
        time.sleep(0.1)
    if cmd == "click":
        button = BUTTONS[sys.argv[4] if len(sys.argv) > 4 else "left"]
        c.send(pointer, 2, struct.pack("<III", now(), button, 1))
        c.send(pointer, 4)
        time.sleep(0.05)
        c.send(pointer, 2, struct.pack("<III", now(), button, 0))
        c.send(pointer, 4)
    elif cmd == "scroll":
        steps = int(sys.argv[4])
        for _ in range(abs(steps)):
            value = 15 if steps > 0 else -15
            c.send(pointer, 7, struct.pack("<IIii", now(), 0, value * 256, 1 if steps > 0 else -1))  # axis_discrete
            c.send(pointer, 4)
            time.sleep(0.05)
    time.sleep(0.1)
    c.send(pointer, 8)  # destroy
    c.events(0.1)


if __name__ == "__main__":
    main()
