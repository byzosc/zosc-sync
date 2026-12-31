"""Exercise a desktop host, an independent panel and two listeners on loopback.

No sound devices. The panel must see membership changes before its next
periodic report, even when the source and the web remote use the same port.
"""
import contextlib
import json
import os
import shlex
import socket
import struct
import threading
import time
import uuid

from host import Host
from test_group_drag import MacRoom
from test_receiver_interop import Peer, stream


def exercise(pc):
    identity = uuid.uuid4().hex
    listener_id = uuid.uuid4().hex
    browser = {'X-OscSync-Id': uuid.uuid4().hex}
    delays = {}

    mac = isinstance(pc, MacRoom)

    def web(phase):
        if mac:
            return
        status, _, body = pc.http('GET', '/api/state', head=browser)
        assert status == 200 and json.loads(body)['phase'] == phase
        assert 'receivers' not in json.loads(body)

    with contextlib.ExitStack() as scope:
        def peer(*args):
            return scope.enter_context(contextlib.closing(Peer(pc, *args)))

        panel = peer(0, identity)

        def observe(label, action, matches):
            # An ack gives a fresh baseline just after a report. No polling
            # commands are sent while waiting for the next independent state.
            baseline = panel.command('link 0')
            assert not matches(baseline), label
            start = time.monotonic()
            action()
            while time.monotonic() - start < 3:
                state = panel.until('receivers', reject_audio=True)
                assert state['acks'] == baseline['acks'], 'foreign ack on panel'
                if matches(state):
                    delays[label] = round((time.monotonic() - start) * 1000)
                    return state
            raise AssertionError('no state after ' + label)

        web('off')
        if mac:
            initial = panel.until('host', reject_audio=True)
            assert initial['host']['id'] == 'homesound-test-room'
            assert not any(initial['targets'].values())
        else:
            added = observe('wireless', lambda: pc.tell('wireless'), lambda s: len(s['receivers']) == 1)
            assert not added['receivers'][0]['on']
            observe('wirelessGone', lambda: pc.tell('empty'), lambda s: not s['receivers'])
        first, second = peer(0, listener_id), peer()
        first.until('receivers', reject_audio=True)
        second.until('receivers', reject_audio=True)
        joined = observe('join', lambda: first.command('listen'), lambda s: len(s['receivers']) == 1)
        a = first.command('listen')['listener']
        assert joined['receivers'][0]['id'] == a and not joined['receivers'][0]['on']
        b = second.register()
        panel.until('receivers', lambda rows: len(rows) == 2, reject_audio=True)
        assert a != b

        phone = None

        def play():
            nonlocal phone
            phone = peer(44100, identity)

        observe('start', play, lambda s: s['phase'] == 'on' and s['canRoute'])
        stop = threading.Event()
        writer = threading.Thread(target=stream, args=(phone, stop), daemon=True)
        writer.start()
        scope.callback(writer.join, 1)
        scope.callback(stop.set)
        phone.until('phase', lambda phase: phase == 'on', reject_audio=True)
        for key, level in ((a, 40), (b, 24)):
            phone.command('rvol %s %d' % (key, level))
            phone.command('receiver %s 1' % key)
        first.marker(40)
        old = second.marker(24)
        web('on')

        def reset():
            # Simulate a selected device losing its connection without a goodbye.
            layout = 'HH' if os.name == 'nt' else 'ii'
            first.c.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack(layout, 1, 0))
            first.close()

        remaining = observe('drop', reset, lambda s: len(s['receivers']) == 1)
        live, = remaining['receivers']
        assert remaining['phase'] == 'on' and remaining['canRoute']
        assert live['id'] == b and live['on'] and live['volume'] == 24
        panel.command('receiver ' + a + ' 1', 'not_found')
        panel.command('rvol ' + b + ' 55')
        new = second.marker(55)
        assert new['stream'] == old['stream'] and new['frame'] > old['frame']
        again = peer(0, listener_id)
        again.until('receivers', reject_audio=True)
        restored = observe('rejoin', lambda: again.command('listen'), lambda s: len(s['receivers']) == 2)
        c = again.command('listen')['listener']
        assert c not in (a, b)
        assert {row['id']: row['on'] for row in restored['receivers']} == {b: True, c: False}
        again.until('phase', reject_audio=True)
        second.marker(55)
        web('on')
        stop.set()
        writer.join(1)
        assert not writer.is_alive()
        idle = observe('stop', lambda: phone.c.shutdown(socket.SHUT_WR),
                       lambda s: s['phase'] == 'off' and not s['canRoute'])
        assert len(idle['receivers']) == 2 and not any(r['on'] for r in idle['receivers'])
        second.flushed()
        web('off')
        observe('empty', lambda: (second.close(), again.close()), lambda s: not s['receivers'])
        assert not panel.command('link 0')['receivers']
        print('panel ms', ' '.join('%s=%d' % pair for pair in delays.items()),
              'surviving-stream=1 rejoined-off=1 remaining=0', 'web=0' if mac else 'web=4', flush=True)
        # A periodic state takes 500 ms. Allow substantial scheduler jitter.
        assert max(delays.values()) < 350, 'panel waited for a periodic state'


if __name__ == '__main__':
    executable = os.environ.get('OSCSYNC_FAKES')
    port = os.environ.get('HOMESOUND_DRAG_PORT')
    if port and not executable:
        exercise(MacRoom(int(port)))
    elif executable:
        command = [executable] if os.name == 'nt' else shlex.split(executable)
        host = Host(program=command + ['panel-room'])
        try:
            exercise(host)
        finally:
            host.stop()
    else:
        print('Skipped panel roster (no simulated audio executable)')
