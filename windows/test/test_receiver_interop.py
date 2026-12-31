"""Run the v2 source, controller and listener roles against an isolated C# hub.

Only the sound devices are simulated. No DNS-SD, default ports or user settings.
"""
import base64
import contextlib
import json
import os
import re
import shlex
import struct
import subprocess
import threading
import time
import uuid

from host import Client, Host


class Peer(Client):
    def __init__(self, host, rate=0, identity=None):
        super().__init__(host, rate, id=identity or uuid.uuid4().hex, name='Test')
        self.write_lock = threading.Lock()

    def packet(self, kind, payload):
        with self.write_lock:
            super().packet(kind, payload)

    def until(self, field, predicate=lambda value: True, reject_audio=False):
        end = time.monotonic() + 6
        while time.monotonic() < end:
            line = self.line(max(.05, end - time.monotonic()))
            assert line is not None and not line.get('bye'), 'connection ended before ' + field
            if reject_audio:
                assert 'pcm' not in line, 'audio on an unselected connection'
            if field in line and predicate(line[field]):
                return line
        raise AssertionError('timed out waiting for ' + field)

    def command(self, text, error=None):
        self.sent += 1
        self.packet(2, text.encode('ascii'))
        line = self.until('acks', lambda n: n >= self.sent, reject_audio=True)
        assert line['acks'] == self.sent, 'clock probes must not count as commands'
        assert line.get('errorCode') == error, (text.split()[0], line.get('errorCode'))
        return line

    def register(self):
        assert 'receivers' in self.until('phase', reject_audio=True)
        state = self.command('listen')
        key = state['listener']
        assert re.fullmatch('[a-f0-9]{8,32}', key) and not state['canRoute']
        assert self.command('listen')['listener'] == key
        return key

    def probe(self):
        start = time.monotonic_ns() // 1000
        self.packet(2, ('clock %d' % start).encode('ascii'))
        reply = self.until('clock', reject_audio=True)
        end = time.monotonic_ns() // 1000
        assert reply['clock'] == start and 0 < reply['t2'] <= reply['t3']
        assert reply['t3'] - reply['t2'] <= end - start + 100

    def marker(self, percent):
        # The packet can start with silence while the host primes its input.
        end = time.monotonic() + 5
        while time.monotonic() < end:
            line = self.until('pcm')
            assert type(line['stream']) is int and line['stream'] > 0
            assert type(line['at']) is int and line['at'] > 0
            assert type(line['frame']) is int and line['frame'] >= 0
            data = base64.b64decode(line['pcm'], validate=True)
            assert len(data) == 352 * 4
            left, right = struct.unpack_from('<hh', data, 4 * 176)
            if abs(left - 120 * percent) < 5 and abs(right + 60 * percent) < 5:
                return line
        raise AssertionError('no stereo marker at expected software gain')

    def flushed(self):
        self.until('flush', lambda value: value is True)
        self.until('phase', reject_audio=True)


def stream(phone, stop):
    # 10 ms blocks with distinct channel values. No microphone or output device.
    block = struct.pack('<hh', 12000, -6000) * 441
    due = time.monotonic()
    while not stop.is_set():
        try:
            phone.packet(1, block)
        except OSError:
            return
        due += .01
        stop.wait(max(0, due - time.monotonic()))


def exercise(pc):
    with contextlib.ExitStack() as scope:
        def peer(*args):
            return scope.enter_context(contextlib.closing(Peer(pc, *args)))

        first, second = peer(), peer()
        a, b = first.register(), second.register()
        assert a != b, 'same display name must not alias two speakers'
        first.probe()
        assert first.command('listen')['listener'] == a

        identity = uuid.uuid4().hex
        phone = peer(44100, identity)
        stop = threading.Event()
        writer = threading.Thread(target=stream, args=(phone, stop), daemon=True)
        writer.start()
        scope.callback(writer.join, 1)
        scope.callback(stop.set)
        state = phone.until('phase', lambda phase: phase == 'on', reject_audio=True)
        assert state['canRoute'] and {x['id'] for x in state['receivers']} == {a, b}
        assert all(not item['on'] and item['volume'] == 30 for item in state['receivers'])
        assert identity not in str(state['receivers'])
        first.until('phase', reject_audio=True)

        # Model the app and the broadcast extension sharing a device identity.
        remote = peer()
        assert not remote.command('receiver ' + a + ' 1', 'not_allowed')['canRoute']
        first.command('receiver ' + a + ' 1', 'not_allowed')
        controller = peer(0, identity)
        assert controller.command('rvol ' + a + ' 75')['canRoute']
        phone.command('rvol ' + b + ' 25')
        phone.command('receiver ' + a + ' 1')
        state = phone.command('receiver ' + b + ' 1')
        assert all(item['on'] for item in state['receivers'])

        # Compare the clocks on the wire, not the times when Python reads them.
        x, y = first.marker(75), second.marker(25)
        assert x['stream'] == y['stream']
        for _ in range(4):
            for packet in (y, first.marker(75), second.marker(25)):
                delta = packet['frame'] - x['frame']
                assert packet['stream'] == x['stream']
                assert abs(packet['at'] - x['at'] - delta * 1e6 / 44100) < 3
        pc.wait('Test的歌从USB、Test的歌从HomePod')
        remote.until('phase', reject_audio=True)
        controller.until('phase', reject_audio=True)

        phone.command('mute 1')
        first.flushed()
        second.flushed()
        phone.command('mute 0')
        first.marker(75)
        second.marker(25)
        phone.command('receiver ' + b + ' 0')
        second.flushed()
        first.marker(75)
        second.close()
        phone.until('receivers', lambda items: len(items) == 1)
        again = peer()
        new = again.register()
        assert new not in (a, b)
        phone.command('receiver ' + b + ' 1', 'not_found')
        again.until('phase', reject_audio=True)
        first.marker(75)

        # Same name, new source. Neither the selection nor control may transfer.
        stop.set()
        next_phone = peer(44100)
        next_phone.packet(1, b'')
        new_state = next_phone.until('canRoute', bool, reject_audio=True)
        assert not any(item['on'] for item in new_state['receivers'])
        first.flushed()
        controller.command('receiver ' + a + ' 1', 'not_allowed')
        next_phone.command('off')


def outputs(pc):
    """Set the pair before source arrival. Observe the actual simulated sinks."""
    browser = {'X-OscSync-Id': uuid.uuid4().hex}

    def web(command=None):
        code, _, body = (pc.http('POST', '/api/do', command, browser) if command
                         else pc.http('GET', '/api/state', head=browser))
        state = json.loads(body)
        assert code == 200 and 'error' not in state
        assert 'receivers' not in state and 'listener' not in state
        return state

    def check_pair(s, speaker, pod):
        assert s['targets'] == dict(speaker=speaker, pod=pod)
        if not speaker or not pod:
            assert s['err'] is None

    def heard(index, speaker, pod):
        events = [line for line in pc.lines if line.startswith('听见 ')]
        for suffix, selected in [('USB', speaker), ('HDMI', False), ('HomePod', pod)]:
            marker = 'Test的歌从' + suffix
            assert (marker in events[-1]) == selected, (suffix, events[-3:])
            if not selected:
                assert not any(marker in line for line in pc.lines[index:]), suffix + ' leaked'

    with contextlib.ExitStack() as scope:
        def peer(*args):
            return scope.enter_context(contextlib.closing(Peer(pc, *args)))

        control = peer()
        check_pair(control.until('phase'), True, True)
        state = web('targets 0 1')
        check_pair(state, False, True)
        assert state['phase'] == 'off' and not state['mute']
        for cmd in ('targets', 'targets 0', 'targets 0 2', 'targets -1 1', 'targets 1 0 1'):
            check_pair(control.command(cmd, 'bad_value'), False, True)

        mac = peer()
        key = mac.register()
        check_pair(mac.command('targets 1 0', 'not_allowed'), False, True)
        first = len(pc.lines)
        phone = peer(44100)
        stop = threading.Event()
        writer = threading.Thread(target=stream, args=(phone, stop), daemon=True)
        writer.start()
        scope.callback(writer.join, 1)
        scope.callback(stop.set)
        state = phone.until('phase', lambda phase: phase == 'on')
        check_pair(state, False, True)
        # The observer also has idle reports queued from before the source
        # arrived. Require active playback before accepting any stop report.
        live = control.until('phase', lambda phase: phase == 'on', reject_audio=True)
        check_pair(live, False, True)
        assert live['source'] == 'Test'
        pc.wait('Test的歌从HomePod')
        heard(first, False, True)
        check_pair(phone.command('calibrate', 'not_allowed'), False, True)
        phone.command('receiver ' + key + ' 1')
        packet = mac.marker(30)
        assert web()['activeReceivers'] == 1
        gain = state['podVolume']
        for speaker, pod in [(False, False), (True, False), (True, True), (False, True)]:
            cmd = 'targets %d %d' % (speaker, pod)
            state = phone.command(cmd)
            check_pair(state, speaker, pod)
            after = len(pc.lines)
            if state['phase'] != 'on':
                state = phone.until('phase', lambda phase: phase == 'on')
            assert state['source'] == 'Test' and state['canRoute']
            assert state['podVolume'] == gain and state['receivers'][0]['on']
            assert not state['mute'] and state['receivers'][0]['id'] == key
            # Drain data queued by the preceding selection. An old packet must
            # not be mistaken for proof that the receiver kept playing.
            mac.until('targets', lambda pair: pair == dict(speaker=speaker, pod=pod))
            current = mac.marker(30)
            assert current['at'] > packet['at']
            packet = current
            heard(after, speaker, pod)
            check_pair(web(), speaker, pod)
        phone.command('receiver ' + key + ' 0')
        mac.flushed()
        check_pair(web('targets 0 0'), False, False)
        phone.until('phase', lambda phase: phase == 'on')
        mac.until('phase', lambda phase: phase == 'on', reject_audio=True)
        assert web()['activeReceivers'] == 0
        heard(len(pc.lines), False, False)
        phone.command('off')
        stopped = control.until('phase', lambda phase: phase == 'off', reject_audio=True)
        check_pair(stopped, False, False)
        assert not stopped.get('source')


def capture(pc, command, path):
    """Optional cross-build test. The command speaks v2 on stdin/stdout.

    Record only generated stereo test packets and timing, never host state
    or greetings. Reuse the packet timestamps with a simulated listener clock.
    """
    selector = os.environ.get('OSCSYNC_INTEROP_SELECT')
    if selector:
        with pc.dial(b'') as link:
            link.setblocking(True)
            subprocess.run(json.loads(selector), stdin=link, stdout=link, timeout=22, check=True)
        with contextlib.closing(Peer(pc)) as remote:
            initial = remote.until('phase')
            assert initial['targets'] == dict(speaker=False, pod=True)
            assert initial['phase'] == 'off'
    packets = []
    marked = 0
    with contextlib.closing(Peer(pc)) as receiver:
        key = receiver.register()
        receiver.probe()
        with pc.dial(b'') as link:
            link.setblocking(True)
            with subprocess.Popen(command, stdin=link, stdout=link) as sender:
                link.close()  # Only the child should hold the source connection open.
                try:
                    start = receiver.until('phase', lambda value: value == 'on', reject_audio=True)
                    assert start['targets'] == dict(speaker=not selector, pod=True)
                    assert not any(r['on'] for r in start['receivers'])
                    state = receiver.until('receivers', lambda items: any(
                        r['id'] == key and r['on'] and r['volume'] == 75 for r in items))
                    assert state['phase'] == 'on' and state['listener'] == key
                    end = time.monotonic() + 12
                    while time.monotonic() < end:
                        line = receiver.line()
                        assert line is not None, 'registered listener lost'
                        if line.get('flush'):
                            break
                        if 'pcm' not in line:
                            continue
                        raw = base64.b64decode(line['pcm'], validate=True)
                        assert len(raw) == 1408
                        left, right = struct.unpack_from('<hh', raw, 704)
                        if abs(left - 9000) < 5 and abs(right + 4500) < 5:
                            marked += 1
                        packets.append({k: line[k] for k in ('stream', 'frame', 'at', 'pcm')})
                    else:
                        raise AssertionError('no flush on source departure')
                    assert sender.wait(timeout=6) == 0, 'source peer failed'
                finally:
                    if sender.poll() is None:
                        sender.terminate()
        assert marked >= 250, 'too few non-silent stereo markers'
        if selector:
            pc.wait('Test的歌从HomePod')
            assert not any('Test的歌从USB' in row or 'Test的歌从HDMI' in row for row in pc.lines)
        else:
            pc.wait('Test的歌从USB、Test的歌从HomePod')
        with open(path, 'x', encoding='ascii') as trace:
            for packet in packets:
                trace.write(json.dumps(packet, separators=(',', ':')) + '\n')
        for previous, current in zip(packets, packets[1:]):
            assert previous['stream'] == current['stream'], 'unexpected restart'
            assert current['frame'] - previous['frame'] == 352, 'gap in captured source audio'
            assert 7981 <= current['at'] - previous['at'] <= 7982, 'unexpected playback interval'
        print(f'External source: {marked} marked packets of {len(packets)}')


if __name__ == '__main__':
    executable = os.environ.get('OSCSYNC_FAKES')
    if not executable:
        print('Skipped receiver interop (no simulated audio executable)')
    else:
        host = Host(program=[executable] if os.name == 'nt' else shlex.split(executable))
        try:
            exercise(host)
        finally:
            host.stop()
        host = Host(program=[executable] if os.name == 'nt' else shlex.split(executable))
        try:
            outputs(host)
        finally:
            host.stop()
        if os.environ.get('OSCSYNC_INTEROP_SOURCE'):
            host = Host(program=[executable] if os.name == 'nt' else shlex.split(executable))
            try:
                capture(host, json.loads(os.environ['OSCSYNC_INTEROP_SOURCE']),
                        os.environ['OSCSYNC_INTEROP_TRACE'])
            finally:
                host.stop()
        print('Optional outputs, two listeners, stereo timing, explicit routing, mute, rejoin and takeover passed')
