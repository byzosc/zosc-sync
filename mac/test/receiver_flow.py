#!/usr/bin/env python3
"""Run on a Mac: python3 test/receiver_flow.py <path to oscsync-probe>.
An isolated v2 host and a fake speaker. No device, audio file or persistent identity.
"""
import base64
import json
import socket
import struct
import subprocess
import sys
import time

PACKET = base64.b64encode(struct.pack("<hh", 4096, -8192) * 352).decode()
SILENCE = base64.b64encode(bytes(1408)).decode()
LISTENER = "f00dcafe"


def check(executable, case):
    with socket.socket() as server:
        server.bind((socket.inet_ntoa(struct.pack("!I", socket.INADDR_LOOPBACK)), 0))
        server.listen(1)
        server.settimeout(4)
        command = [executable, "receiver", str(server.getsockname()[1]), "3"]
        with subprocess.Popen(command, stdout=subprocess.PIPE, text=True) as proc:
            conn, _ = server.accept()
            with conn, conn.makefile("rb") as incoming:
                conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                conn.settimeout(2)

                def send(**data):
                    conn.sendall(json.dumps(data).encode() + b"\n")

                def read_command():
                    kind, size = struct.unpack("<BI", incoming.read(5))
                    assert kind == 2 and size <= 100
                    return incoming.read(size).decode()

                hello = incoming.readline(201).split(maxsplit=4)
                assert len(hello) == 5 and hello[:3] == [b"OSCSYNC", b"2", b"0"]
                if case == "unsupported":
                    send(phase="off")
                    assert incoming.read(1) == b""
                else:
                    send(phase="waiting", reason="queue")
                    send(phase="off", receivers=[], acks=0)
                    assert read_command() == "listen"
                    selected = case != "idle"
                    row = dict(id=LISTENER, name="Probe", on=selected, volume=30)

                    def state(**more):
                        send(phase="on", receivers=[row], listener=LISTENER, acks=1, canRoute=False, **more)

                    state()
                    # Two different monotonic origins. The second run also uses a very large host clock.
                    start = time.monotonic_ns()
                    base = 8_000_000_000_000_000 if case == "far" else 7_000_000

                    def now():
                        return base + (time.monotonic_ns() - start) // 1000

                    def reply():
                        name, stamp = read_command().split()
                        assert name == "clock"
                        send(clock=int(stamp), t2=now(), t3=now())

                    # Audio and clock replies share the same TCP connection.
                    # The first mix can already be queued behind admission.
                    early = case in ("before_clock", "flush_before_clock")
                    if not early:
                        reply()
                    first = now() + (-200_000 if case == "late" else 120_000)
                    for i in [0, 1, 3, 4, 5, 6]:
                        send(stream=9, frame=123456 + i * 352, at=first + round(i * 352e6 / 44100),
                             pcm=SILENCE if case == "zero" else PACKET)
                    if case in ("flush", "flush_before_clock"):
                        send(flush=True)
                    elif case == "muted":
                        state(mute=True)
                    elif case == "calibration":
                        state(calibration="running")
                    elif case == "damaged":
                        send(stream=9, frame=1, at=first + 1, pcm=PACKET)
                    elif case == "new":
                        send(stream=10, frame=0, at=first + 1, pcm=SILENCE)
                    if early:
                        reply()
                    if case != "disconnect":
                        reply()
                        send(phase="off", bye=True, reason="turned_off")
            out, _ = proc.communicate(timeout=5)
            result = out.strip().splitlines()[-1]
            good = case in ("gap", "far", "before_clock")
            assert proc.returncode == (0 if good else 1), (case, result)
            assert result.startswith("OK receiver " if good else "FAIL receiver "), (case, result)
            stats = dict(field.split("=") for field in result.split()[2:])
            if good:
                assert int(stats["clocks"]) >= 2 and int(stats["missing"]) == 1
                # Six audible blocks at 48 kHz, never seven, even with the missing third packet.
                assert 4500 < int(stats["nonzero"]) < 4700, stats
                assert 0 <= int(stats["maxErrorUs"]) < 1000
            else:
                assert int(stats["nonzero"]) == 0
            if case == "late":
                assert int(stats["late"]) == 6
            if case == "flush_before_clock":
                assert int(stats["flushes"]) == 1 and int(stats["packets"]) == 0
            print("PASS", case, result)


if __name__ == "__main__":
    for scenario in ("gap", "far", "before_clock", "flush_before_clock", "late", "zero", "flush", "idle", "muted", "calibration",
                     "damaged", "new", "disconnect", "unsupported"):
        check(sys.argv[1], scenario)
