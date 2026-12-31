"""Loopback only. Exercise the fake host without Android, audio or device discovery."""
import json
import socket
import struct
import unittest
import uuid

from fake_host import FakeHost


class Outputs(unittest.TestCase):
    def setUp(self):
        self.host = FakeHost(port=0, targets=True, receivers=[dict(id='aa000001', name='Room', on=False, volume=30)])
        self.addCleanup(self.host.stop)
        self.tag = uuid.uuid4().hex

    def connect(self, rate=0):
        sock = socket.create_connection(self.host.server.getsockname(), timeout=4)
        self.addCleanup(sock.close)
        sock.sendall(f'OSCSYNC 2 {rate} {self.tag} Test\n'.encode())
        reader = sock.makefile('rb')
        self.addCleanup(reader.close)
        return sock, reader, json.loads(reader.readline())

    def command(self, peer, text, error=''):
        sock, reader, old = peer
        packet = text.encode('ascii')
        sock.sendall(struct.pack('<BI', 2, len(packet)) + packet)
        for _ in range(8):
            state = json.loads(reader.readline())
            if state['acks'] > old['acks']:
                self.assertEqual(old['acks'] + 1, state['acks'])
                self.assertEqual(error, state['errorCode'])
                old['acks'] = state['acks']
                return state
        self.fail('no acknowledgement')

    def test_primary_choice_before_playing_and_through_stop(self):
        remote = self.connect()
        self.assertEqual(dict(speaker=True, pod=True), remote[2]['targets'])
        before = self.command(remote, 'targets 0 1')
        self.assertEqual('off', before['phase'])
        self.assertIsNone(self.host.source())
        self.assertIsNone(before['err'])
        pod = dict(speaker=False, pod=True)
        self.assertEqual(pod, before['targets'])
        source = self.connect(48000)
        self.assertEqual(pod, source[2]['targets'])
        self.command(source, 'receiver aa000001 1')
        selected = self.command(source, 'rvol aa000001 14')
        with self.host.routes:
            self.host.phase = 'connecting'
        silent = self.command(source, 'targets 0 0')
        self.assertEqual('connecting', silent['phase'])
        self.assertEqual(dict(speaker=False, pod=False), silent['targets'])
        for key in ('source', 'mute', 'linked', 'outputs', 'pods', 'speakerVolume', 'podVolume', 'receivers'):
            self.assertEqual(selected[key], silent[key])
        self.command(source, 'receiver aa000001 0')
        self.assertIsNone(self.command(source, 'targets 0 0')['err'])
        self.command(source, 'targets 1 0')
        stopped = self.command(remote, 'off')
        self.assertEqual('off', stopped['phase'])
        self.assertEqual(dict(speaker=True, pod=False), self.connect()[2]['targets'])

    def test_bad_arguments_calibration_listener_and_legacy(self):
        remote = self.connect()
        for invalid in ('targets', 'targets 1', 'targets 0 2', 'targets true 1', 'targets 1  1', 'targets 1 0 extra'):
            self.assertEqual(remote[2]['targets'], self.command(remote, invalid, 'bad_value')['targets'])
        self.command(remote, 'targets 0 1')
        self.command(remote, 'calibrate', 'not_allowed')
        self.command(remote, 'targets 1 1')
        self.command(remote, 'calibrate')
        self.command(remote, 'targets 0 1', 'not_allowed')
        with self.host.routes:
            self.host.calibration = ''
            self.host.sessions[0].listener = 'aa000001'
        self.command(remote, 'targets 0 1', 'not_allowed')
        with self.host.routes:
            self.host.targets = None
        old = self.connect()
        self.assertNotIn('targets', old[2])
        self.command(old, 'targets 0 1', 'unknown_command')


if __name__ == '__main__':
    unittest.main()
