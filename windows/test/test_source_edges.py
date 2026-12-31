"""A fresh source must keep its first PCM and the audio following a delivery gap.

Only use isolated loopback test rooms. Three registered speakers share the
same name. Check the raw stereo samples, not the host's reported input level.
"""
import base64
import contextlib
import os
import shlex
import socket
import struct
import threading
import time
import uuid

from host import Host
from test_group_drag import MacRoom, burst
from test_receiver_interop import Peer


class EdgePeer(Peer):
    def finish(self):
        # The control socket can have status replies queued at shutdown.
        # Keep reading to EOF so a close doesn't reset the test channel.
        self.c.shutdown(socket.SHUT_WR)
        end = time.monotonic() + 4
        while True:
            left = end - time.monotonic()
            assert left > 0, 'host did not close after EOF'
            state = self.line(left)
            if state is None:
                break
            assert 'pcm' not in state, 'audio after flush or on a control socket'
        self.close()


def send_parts(phone, rate, sign):
    # Brief opposite-polarity markers at the start of each delivery. The
    # second part starts after a deliberate network pause, without a stop.
    for part in (1, -1):
        deadline = time.monotonic()
        for i in range(73):
            left = sign * (12000 * part if i < 2 else 4000 * part)
            phone.packet(1, struct.pack('<hh', left, -left // 2) * (rate // 100))
            deadline += .010
            time.sleep(max(0, deadline - time.monotonic()))
        time.sleep(.38)


def isolated_clips(phone, rate, sign, tracks):
    # One connection, different samples per clip. Score each clip before
    # sending the next one so a late replay cannot look like a pass.
    boundaries = [[0] for _ in tracks]
    for ms, level in CLIPS:
        left = sign * level
        deadline = time.monotonic()
        for offset in range(0, ms, 10):
            count = rate * min(10, ms - offset) // 1000
            phone.packet(1, struct.pack('<hh', left, -left // 2) * count)
            deadline += count / rate
            time.sleep(max(0, deadline - time.monotonic()))
        time.sleep(.58)
        for cuts, packets in zip(boundaries, tracks):
            cuts.append(len(packets))
    return boundaries


CLIPS = [(20, 12000), (60, -12000), (120, 4000), (520, -4000), (5, 8000)]


def check_clips(packets, cuts, gain, sign):
    counts = []
    stale = 0
    for (ms, value), start, end in zip(CLIPS, cuts, cuts[1:]):
        expected = sign * value * gain // 100
        count = 0
        for _, _, data in packets[start:end]:
            for left, right in struct.iter_unpack('<hh', data):
                if abs(left - expected) < 5 and abs(right + expected // 2) < 5:
                    count += 1
                elif abs(left) > 40 and (left * expected < 0 or
                                         abs(left) > 2 * abs(expected)):
                    stale += 1
        counts.append(count)
    return counts, stale


def capture(peer, packets, errors):
    try:
        while True:
            msg = peer.line(5)
            assert msg and not msg.get('bye')
            if msg.get('flush'):
                break
            if 'pcm' in msg:
                packets.append((msg['stream'], msg['frame'],
                                base64.b64decode(msg['pcm'], validate=True)))
        peer.until('phase', lambda p: p == 'off', reject_audio=True)
    except Exception as exc:
        errors.append((type(exc).__name__, str(exc)))


def measure(packets, gain, sign):
    assert packets
    stream, frame, _ = packets[0]
    missed = 0
    counts = [0] * 4
    values = (12000, 4000, -12000, -4000)
    for current, index, data in packets:
        assert current == stream and len(data) == 352 * 4
        assert index >= frame and (index - frame) % 352 == 0
        missed += (index - frame) // 352
        frame = index + 352
        for left, right in struct.iter_unpack('<hh', data):
            if abs(left) < 40:
                continue
            for i, value in enumerate(values):
                expected = sign * value * gain // 100
                if abs(left - expected) < 5 and abs(right + expected // 2) < 5:
                    counts[i] += 1
                    break
    return counts, missed


def exercise_edges(room):
    failed = []
    with contextlib.ExitStack() as scope:
        def peer(*args):
            return scope.enter_context(contextlib.closing(EdgePeer(room, *args)))

        observer = peer()
        initial = observer.until('receivers', reject_audio=True)
        assert not any(initial['targets'].values()) and not initial['receivers']
        if isinstance(room, MacRoom):
            assert initial['host']['id'] == 'homesound-test-room'
        levels = [40, 24, 60]
        speakers = [peer() for _ in levels]
        keys = [p.register() for p in speakers]
        assert len(set(keys)) == 3
        observer.until('receivers', lambda rows: len(rows) == 3, reject_audio=True)
        for p in speakers:
            p.probe()
            p.probe()
        for rate, sign, short in [(44100, 1, True), (48000, -1, True),
                                  (44100, 1, False), (48000, -1, False)]:
            owner = uuid.uuid4().hex
            panel = peer(0, owner)
            base = panel.until('receivers', reject_audio=True)
            assert not any(base['targets'].values())
            capture_lists = [[] for _ in speakers]
            errors = []
            threads = [threading.Thread(target=capture, args=(p, logs, errors), daemon=True)
                       for p, logs in zip(speakers, capture_lists)]
            for thread in threads:
                thread.start()
            try:
                phone = peer(rate, owner)
                start = phone.until('phase', lambda p: p == 'on', reject_audio=True)
                assert start['canRoute'] and not any(r['on'] for r in start['receivers'])
                commands = ['rvol %s %d' % pair for pair in zip(keys, levels)]
                commands += ['receiver ' + k + ' 1' for k in keys]
                state, faults, took = burst(panel, commands)
                assert not faults and {r['id']: r['volume'] for r in state['receivers']
                                       if r['on']} == dict(zip(keys, levels))
                if short:
                    boundaries = isolated_clips(phone, rate, sign, capture_lists)
                else:
                    boundaries = [None] * len(speakers)
                    send_parts(phone, rate, sign)
            finally:
                panel.command('off')
            for thread in threads:
                thread.join(6)
            assert not any(t.is_alive() for t in threads) and not errors, errors
            for gain, packets, cuts in zip(levels, capture_lists, boundaries):
                counts, missed = measure(packets, gain, sign)
                if short:
                    counts, stale = check_clips(packets, cuts, gain, sign)
                    print('metric rate=%d gain=%d packets=%d misses=%d clips=%s stale=%d' %
                          (rate, gain, len(packets), missed, counts, stale), flush=True)
                    if missed or stale > 12 or any(abs(count - round(ms * 44.1)) > 64
                                                   for count, (ms, _) in zip(counts, CLIPS)):
                        failed.append(('clips', rate, gain))
                    continue
                print('metric rate=%d gain=%d setMs=%d packets=%d misses=%d samples=%s' %
                      (rate, gain, took, len(packets), missed, counts), flush=True)
                if missed or min(counts[0::2]) < 820 or min(counts[1::2]) < 30000:
                    failed.append((rate, gain))
            phone.finish()
            panel.finish()
        for p in speakers:
            p.finish()
        observer.until('receivers', lambda r: not r, reject_audio=True)
        observer.finish()
    assert not failed, 'incomplete input at stream boundary: %s' % failed
    print('PASS three active listeners, both sample rates, handoff, flush and empty roster')


if __name__ == '__main__':
    program = os.environ.get('OSCSYNC_FAKES')
    port = os.environ.get('HOMESOUND_DRAG_PORT')
    if port and not program:
        exercise_edges(MacRoom(int(port)))
    elif program and not port:
        cmd = [program] if os.name == 'nt' else shlex.split(program)
        host = Host(program=cmd + ['panel-room'])
        try:
            exercise_edges(host)
        finally:
            host.stop()
    else:
        print('Skipped source edges (set one isolated test room)')
