"""Check selection before PCM on a dedicated listener with a separate controller.

Use an isolated loopback test room. The receiver has already registered and
sent both clock probes when the source selects it. Do not skip any wire lines
between the command and the first stereo sample.
"""
import base64
import contextlib
import os
import shlex
import struct
import threading
import time
import uuid

from host import Host
from test_group_drag import MacRoom
from test_receiver_interop import Peer, stream


def enabled(line, key):
    if line.get("listener") != key or line.get("phase") != "on":
        return False
    rows = [r for r in line["receivers"] if r["id"] == key]
    assert len(rows) == 1
    return (rows[0]["on"] is True and line.get("mute") is not True
            and line.get("calibration") != "running")


def check_start(peer, key, label, start):
    early = marked = 0
    ready = False
    ready_ms = None
    while time.monotonic() - start < 3:
        line = peer.line(3)
        assert line and not line.get("bye")
        if "phase" in line:
            assert line.get("listener") == key
            ready = enabled(line, key)
            if ready and ready_ms is None:
                ready_ms = round(1000 * (time.monotonic() - start))
        elif "pcm" in line:
            block = base64.b64decode(line["pcm"], validate=True)
            assert len(block) == 352 * 4
            left, right = struct.unpack_from("<hh", block, 176 * 4)
            marker = abs(left - 4800) < 5 and abs(right + 2400) < 5
            if not ready:
                early += 1
                marked += int(marker)
            elif marker:
                print("order", label, "early=%d marked=%d readyMs=%d" %
                      (early, marked, ready_ms), flush=True)
                return early
    raise AssertionError("no selected state followed by a stereo marker")


def exercise(host):
    with contextlib.ExitStack() as stack:
        def peer(*args):
            return stack.enter_context(contextlib.closing(Peer(host, *args)))

        owner = uuid.uuid4().hex
        panel = peer(0, owner)
        device = uuid.uuid4().hex
        receiver = peer(0, device)
        key = receiver.register()
        receiver.probe()
        receiver.probe()
        source = peer(44100, owner)
        done = threading.Event()
        writer = threading.Thread(target=stream, args=(source, done), daemon=True)
        writer.start()
        stack.callback(writer.join, 1)
        stack.callback(done.set)
        panel.until("phase", lambda x: x == "on", reject_audio=True)
        panel.command("rvol " + key + " 40")
        failures = []
        for label in ("first", "reselect"):
            disabled = receiver.until("phase", lambda x: x == "on", reject_audio=True)
            assert disabled["listener"] == key and not enabled(disabled, key)
            start = time.monotonic()
            panel.command("receiver " + key + " 1")
            failures.append(check_start(receiver, key, label, start))
            if label == "first":
                panel.command("receiver " + key + " 0")
                receiver.until("flush", lambda value: value is True)
        panel.command("mute 1")
        receiver.until("flush", lambda value: value is True)
        muted = receiver.until("mute", lambda value: value is True, reject_audio=True)
        assert not enabled(muted, key)
        start = time.monotonic()
        panel.command("mute 0")
        failures.append(check_start(receiver, key, "resume", start))
        # A late join must start off, even if its identity and display name
        # match a previous registration. The other speaker keeps its timeline.
        other = peer()
        keep = other.register()
        panel.command("rvol " + keep + " 24")
        panel.command("receiver " + keep + " 1")
        before = other.marker(24)
        receiver.close()
        panel.until("receivers", lambda rows: [row["id"] for row in rows] == [keep],
                    reject_audio=True)
        replacement = peer(0, device)
        new_key = replacement.register()
        assert new_key not in (key, keep)
        replacement.probe()
        replacement.probe()
        panel.command("receiver " + key + " 1", "not_found")
        state = panel.command("rvol " + new_key + " 40")
        flags = {row["id"]: row["on"] for row in state["receivers"]}
        assert flags == {keep: True, new_key: False}
        start = time.monotonic()
        panel.command("receiver " + new_key + " 1")
        failures.append(check_start(replacement, new_key, "rejoin", start))
        after = other.marker(24)
        assert after["stream"] == before["stream"] and after["frame"] > before["frame"]
        panel.command("off")
        done.set()
        writer.join(1)
        assert not writer.is_alive()
        for listener in (replacement, other):
            listener.until("flush", lambda value: value is True)
            listener.until("phase", lambda x: x == "off", reject_audio=True)
            listener.close()
        panel.until("receivers", lambda rows: not rows, reject_audio=True)
        assert not any(failures), "listener received PCM before its selected state"
        print("PASS selection before audio, deselection, unmute, rejoin, stop and cleanup")


if __name__ == "__main__":
    program = os.environ.get("OSCSYNC_FAKES")
    port = os.environ.get("HOMESOUND_DRAG_PORT")
    if port and not program:
        exercise(MacRoom(int(port)))
    elif program and not port:
        command = [program] if os.name == "nt" else shlex.split(program)
        room = Host(program=command + ["panel-room"])
        try:
            exercise(room)
        finally:
            room.stop()
    else:
        print("Skipped listener order (set one isolated test room)")
