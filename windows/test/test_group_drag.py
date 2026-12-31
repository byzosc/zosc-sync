"""A linked three-speaker drag must not swallow a tap or a stop behind it.

Only use the private panel-room fixture or an isolated loopback MacHost.
The three active registrations have identical labels and different levels.
"""
import contextlib
import os
import shlex
import struct
import threading
import time
import uuid

from host import Host
from test_receiver_interop import Peer, stream


def burst(panel, commands):
    # Several slider events can arrive in one TCP read after a scheduling gap.
    wire = bytearray()
    for command in commands:
        payload = command.encode('ascii')
        wire.extend(struct.pack('<BI', 2, len(payload)))
        wire.extend(payload)
    start = time.monotonic()
    panel.c.sendall(wire)
    expected = panel.sent + len(commands)
    errors = set()
    while True:
        state = panel.until('acks', reject_audio=True)
        assert panel.sent <= state['acks'] <= expected
        panel.sent = state['acks']
        if state.get('errorCode'):
            errors.add(state['errorCode'])
        if panel.sent == expected:
            return state, sorted(errors), round((time.monotonic() - start) * 1000)
        assert time.monotonic() - start < 5, 'missing command acknowledgement'


def exercise_drag(pc):
    identity = uuid.uuid4().hex
    with contextlib.ExitStack() as scope:
        def peer(*args):
            return scope.enter_context(contextlib.closing(Peer(pc, *args)))

        panel = peer(0, identity)
        speakers = [peer() for _ in range(3)]
        keys = [p.register() for p in speakers]
        assert len(set(keys)) == len(keys)
        source = peer(44100, identity)
        stop = threading.Event()
        writer = threading.Thread(target=stream, args=(source, stop), daemon=True)
        writer.start()
        scope.callback(writer.join, 1)
        scope.callback(stop.set)
        panel.until('phase', lambda phase: phase == 'on', reject_audio=True)
        assert panel.command('link 1')['canRoute']
        panel.command('rvol ' + keys[0] + ' 101', 'bad_value')
        panel.command('rvol deadbeef 20', 'not_found')
        peer().command('rvol ' + keys[0] + ' 40', 'not_allowed')
        for key, level in zip(keys, (10, 20, 30)):
            panel.command('rvol %s %d' % (key, level))
            panel.command('receiver %s 1' % key)
        for p, gain in zip(speakers, (10, 20, 30)):
            p.marker(gain)

        def levels(state):
            rows = {row['id']: row for row in state['receivers']}
            assert set(rows) == set(keys)
            return [rows[k]['volume'] for k in keys], [rows[k]['on'] for k in keys]

        def drag(name, start, tail, expected_on, phase):
            path = range(start, start + 40)
            commands = ['rvol %s %d' % (k, v + 10 * i)
                        for v in path for i, k in enumerate(keys)] + tail
            state, errors, ms = burst(panel, commands)
            gains, active = levels(state)
            print('drag', name, 'acks=%d' % len(commands), 'ms=%d' % ms,
                  'levels=' + ','.join(map(str, gains)), 'active=%d' % sum(active),
                  'phase=' + state['phase'], 'errors=' + (','.join(errors) or 'none'), flush=True)
            return (not errors and gains == [start + 39, start + 49, start + 59]
                    and active == expected_on and state['phase'] == phase)

        moved = drag('three', 20, [], [True] * 3, 'on')
        if moved:
            for p, gain in zip(speakers, (59, 69, 79)):
                p.marker(gain)
        tapped = drag('tap', 5, ['receiver ' + keys[1] + ' 0'], [True, False, True], 'on')
        if tapped:
            speakers[1].flushed()
            speakers[0].marker(44)
            speakers[2].marker(64)
        panel.command('receiver ' + keys[1] + ' 1')
        assert panel.command('link 0')['linked'] is False
        separate = panel.command('rvol ' + keys[1] + ' 17')
        if tapped:
            assert levels(separate) == ([44, 17, 64], [True] * 3)
        speakers[1].marker(17)
        panel.command('link 1')
        stopped = drag('stop', 15, ['off'], [False] * 3, 'off')
        if not stopped:
            panel.command('off')
        stop.set()
        writer.join(1)
        assert not writer.is_alive()
        if stopped:
            for p in speakers:
                p.flushed()
        for p in speakers:
            p.close()
        panel.until('receivers', lambda rows: not rows, reject_audio=True)
        assert moved and tapped and stopped, 'drag lost final values, toggle or stop'
        print('PASS three levels, independent tap, unlinked level, stop, flush and empty roster')


class MacRoom(Host):
    """Only an ephemeral loopback port from SpeakerGroupTests.testGroupDragRoom."""
    def __init__(self, port):
        if not 49152 <= port <= 65535:
            raise ValueError('expected a temporary test port')
        self.hub = port


if __name__ == '__main__':
    executable = os.environ.get('OSCSYNC_FAKES')
    port = os.environ.get('HOMESOUND_DRAG_PORT')
    if port and not executable:
        exercise_drag(MacRoom(int(port)))
    elif executable:
        command = [executable] if os.name == 'nt' else shlex.split(executable)
        host = Host(program=command + ['panel-room'])
        try:
            exercise_drag(host)
        finally:
            host.stop()
    else:
        print('Skipped linked drag (no simulated audio executable)')
