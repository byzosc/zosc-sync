"""Two 240 ms marked passages for the mobile memory-output test in sink mode.

Run on the same computer as an isolated MacHost test, never a live host.
Start the existing mobile receiver in sink mode on the same test port.
The mobile test checks both signs, 24% gain, and silence after each stop.
"""
import contextlib
import os
import queue
import struct
import threading
import time
import uuid

from test_group_drag import MacRoom
from test_receiver_interop import Peer


def short_passages(host, platform):
    # The two phone fixtures expect different stereo markers.
    left, right = {"ios": (12000, -8000), "android": (12452, -8192)}[platform]
    silence = bytes(441 * 4)
    owner = uuid.uuid4().hex
    with contextlib.ExitStack() as stack:
        panel = stack.enter_context(contextlib.closing(Peer(host, 0, owner)))
        hello = panel.until("host", reject_audio=True)
        if hello["host"].get("id") != "homesound-test-room" or any(hello["targets"].values()):
            raise ValueError("expected an isolated test room with both outputs off")
        source = stack.enter_context(contextlib.closing(Peer(host, 44100, owner)))
        closed = threading.Event()
        pulses = queue.SimpleQueue()

        def send():
            deadline = time.monotonic()
            while not closed.is_set():
                try:
                    data = pulses.get_nowait()
                except queue.Empty:
                    data = silence
                try:
                    source.packet(1, data)
                except OSError:
                    return
                deadline += 0.01
                closed.wait(max(0, deadline - time.monotonic()))

        writer = threading.Thread(target=send, daemon=True)
        writer.start()
        stack.callback(writer.join, 1)
        stack.callback(closed.set)
        panel.until("phase", lambda x: x == "on", reject_audio=True)
        # Ask for fresh status without touching any output. Volume linking is off
        # in this isolated profile. Polling only lasts until the guest arrives.
        timeout = time.monotonic() + 12
        while True:
            report = panel.command("link 0")
            if report["receivers"]:
                break
            assert time.monotonic() < timeout, "missing memory listener"
            time.sleep(0.03)
        registered = time.monotonic()
        guest, = report["receivers"]
        assert guest["name"] == "Guest" and not guest["on"]
        key = guest["id"]
        panel.command("rvol " + key + " 24")
        for n, sign in enumerate((1, -1)):
            # Allow clock probes and select shortly after a periodic report.
            when = registered + 1.05 + n * 1.5
            time.sleep(max(0, when - time.monotonic()))
            start = panel.command("receiver " + key + " 1")
            assert start["receivers"][0]["on"] and pulses.empty()
            packet = struct.pack("<hh", sign * left, sign * right) * 441
            for _ in range(24):
                pulses.put(packet)
            time.sleep(1.1)
            assert writer.is_alive() and pulses.empty()
            panel.command("receiver " + key + " 0")
            print("PASS sent passage", n + 1, "markedFrames=10584 gain=24", flush=True)
        panel.command("off")
        closed.set()
        panel.until("receivers", lambda rows: not rows, reject_audio=True)


if __name__ == "__main__":
    short_passages(MacRoom(int(os.environ["HOMESOUND_DRAG_PORT"])),
                   os.environ["HOMESOUND_TEST_SINK"])
