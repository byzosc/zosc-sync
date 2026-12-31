"""网络音箱的授权、时钟、慢连接、静音和换源。两种测试主机都只在内存里放。"""
import base64
import contextlib
import json
import os
import shlex
import socket
import struct
import threading
import time
import uuid

from host import Client, Host


class Peer(Client):
    def __init__(self, host, rate=0, identity=None, name='Test'):
        super().__init__(host, rate, id=identity or uuid.uuid4().hex, name=name)
        self.lock = threading.Lock()

    def packet(self, kind, payload):
        with self.lock:
            super().packet(kind, payload)

    def wait(self, field, valid=bool, quiet=False):
        end = time.monotonic() + 5
        while time.monotonic() < end:
            item = self.line(max(.1, end - time.monotonic()))
            assert item is not None, 'closed waiting for ' + field
            if quiet:
                assert 'pcm' not in item, 'audio after flush'
            if field in item and valid(item[field]):
                return item
        raise AssertionError('timeout waiting for ' + field)

    def command(self, text, error=None):
        self.packet(2, text.encode('ascii'))
        self.sent += 1
        state = self.wait('acks', lambda a: a >= self.sent)
        assert state['acks'] == self.sent
        assert state.get('errorCode') == error, (text.split()[0], state.get('errorCode'))
        return state

    def sample(self, left, right):
        end = time.monotonic() + 4
        while time.monotonic() < end:
            item = self.wait('pcm')
            data = base64.b64decode(item['pcm'], validate=True)
            assert len(data) == 1408 and item['frame'] % 352 == 0
            l, r = struct.unpack_from('<hh', data, 176 * 4)
            if abs(l - left) <= 2 and abs(r - right) <= 2:
                return item
        raise AssertionError('wrong stereo data')

    def feed(self, stop):
        block = struct.pack('<hh', 8000, -4000) * 480
        due = time.monotonic()
        try:
            while not stop.is_set():
                self.packet(1, block)
                due += .01
                stop.wait(max(0, due - time.monotonic()))
        except OSError:
            return


@contextlib.contextmanager
def session(*args, **kwargs):
    with contextlib.ExitStack() as stack:
        h = Host(*args, **kwargs)
        stack.callback(h.stop)

        def connect(*a, **kw):
            p = Peer(h, *a, **kw)
            stack.callback(p.close)
            return p

        def start(p):
            stop = threading.Event()
            th = threading.Thread(target=p.feed, args=(stop,), daemon=True)
            th.start()
            stack.callback(th.join, 1)
            stack.callback(stop.set)
            return stop

        yield h, connect, start


def permissions():
    with session() as (h, connect, start):
        identity = uuid.uuid4().hex
        ctrl = connect(0, identity)
        assert ctrl.wait('phase')['receivers'] == []
        ctrl.command('receiver deadbeef 1', 'not_allowed')
        listener = connect(0, identity)
        key = listener.command('listen')['listener']
        src = connect(48000, identity)
        assert src.wait('canRoute')['phase'] == 'on'
        src.command('listen', 'not_allowed')
        other = connect()
        other.command('rvol ' + key + ' 50', 'not_allowed')
        assert not listener.command('receiver ' + key + ' 1', 'not_allowed')['canRoute']
        for text in ['listen', 'receiver ' + key + ' 1', 'rvol ' + key + ' 70']:
            code, _, data = h.http('POST', '/api/do', text, {'X-OscSync-Id': identity})
            assert code == 200 and json.loads(data)['errorCode'] == 'not_allowed'
        for text in ['receiver', 'receiver ' + key + ' 2', 'rvol ' + key, 'listen extra'] + [
                'rvol ' + key + ' ' + x for x in ['-1', '101', '0.5', '2e1', '50 extra']]:
            ctrl.command(text, 'bad_value')
        ctrl.command('rvol deadbeef 50', 'not_found')
        src.packet(2, b'clock 42')
        reply = src.line()
        assert 'clock' not in reply and reply['acks'] == src.sent
        listener.packet(2, b'clock -1')
        listener.packet(2, b'clock 0')
        assert listener.wait('clock', lambda t: True)['clock'] == 0
        assert listener.command('listen')['listener'] == key
        second = connect()
        key2 = second.command('listen')['listener']
        for i in range(18):
            for k, v in [(key, i), (key2, 100 - i)]:
                ctrl.packet(2, f'rvol {k} {v}'.encode())
                ctrl.sent += 1
        state = ctrl.wait('acks', lambda n: n == ctrl.sent)
        assert {x['id']: x['volume'] for x in state['receivers']} == {key: 17, key2: 83}
        assert all(not x['on'] for x in state['receivers'])
        ctrl.command('receiver ' + key + ' 1')
        listener.wait('pcm')
        src.close()
        listener.wait('flush')
        ctrl.wait('canRoute', lambda v: not v)
        state = ctrl.command('receiver ' + key + ' 1', 'not_allowed')
        assert not any(x['on'] for x in state['receivers'])


def group_preview(**kwargs):
    with session(**kwargs) as (h, connect, start):
        owner = uuid.uuid4().hex
        ctrl = connect(0, owner)
        listener = connect(0, owner)
        key = listener.command('listen')['listener']
        src = connect(48000, owner)
        start(src)
        initial = src.wait('canRoute')
        epoch = initial.get('layoutEpoch')
        assert epoch and len(epoch) == 32 and epoch != owner
        assert 'layoutEpoch' not in connect().wait('phase')
        assert 'layoutEpoch' not in listener.command('listen')
        src.command('rvol ' + key + ' 45')
        src.command('receiver ' + key + ' 1')
        first = listener.sample(3600, -1800)
        src.command('off')
        listener.wait('flush')
        listener.wait('phase', lambda p: p == 'off', quiet=True)
        idle = ctrl.command('receiver ' + key + ' 1', 'not_allowed')
        assert idle['layoutEpoch'] == epoch and not idle['receivers'][0]['on']
        again = connect(48000, owner)
        start(again)
        state = again.wait('canRoute')
        assert state['layoutEpoch'] == epoch and not state['receivers'][0]['on']
        assert state['receivers'][0]['volume'] == 45
        listener.wait('phase', lambda p: p == 'on', quiet=True)
        again.command('receiver ' + key + ' 1')
        assert listener.sample(3600, -1800)['stream'] != first['stream']
        other = connect(48000)
        switched = other.wait('canRoute')
        assert switched['layoutEpoch'] != epoch and not switched['receivers'][0]['on']
        assert 'layoutEpoch' not in ctrl.command('receiver ' + key + ' 1', 'not_allowed')
        back = connect(48000, owner)
        assert back.wait('canRoute')['layoutEpoch'] != epoch


def revoke():
    with session('lan') as (h, connect, start):
        key = uuid.uuid4().hex
        speaker = connect(0, key, 'yes')
        pending = speaker.wait('phase', lambda p: p == 'waiting')
        assert 'receivers' not in pending and 'canRoute' not in pending
        speaker.wait('receivers', lambda items: not items)
        selected = speaker.command('listen')['listener']
        h.tell('skip 5')
        src = connect(48000, name='yes')
        src.wait('canRoute')
        src.command('receiver ' + selected + ' 1')
        speaker.wait('pcm')
        h.tell('forget ' + key)
        speaker.wait('flush')
        assert speaker.wait('bye', quiet=True)['reason'] == 'not_allowed'
        assert src.command('receiver ' + selected + ' 1', 'not_found')['receivers'] == []


def playback(**kwargs):
    with session(**kwargs) as (h, connect, start):
        fast, slow = connect(), connect()
        a, b = fast.command('listen')['listener'], slow.command('listen')['listener']
        slow.c.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 1024)
        src = connect(48000)
        start(src)
        src.wait('phase', lambda phase: phase == 'on')
        src.command('rear 1')
        src.command('offset 125')
        src.command('receiver ' + b + ' 1')  # 此后故意不读这一条连接
        src.command('receiver ' + a + ' 1')
        first = fast.sample(2400, -1200)
        fast.packet(2, b'clock 13')
        c = fast.wait('clock')
        assert c['clock'] == 13 and c['t2'] <= c['t3']
        current = fast.sample(2400, -1200)
        # 500 ms 提前量 + 125 ms 对齐 - 12 ms 后环绕，允许调度误差。
        assert 480000 < current['at'] - c['t3'] < 720000
        for _ in range(130):
            current = fast.sample(2400, -1200)
        assert current['frame'] >= first['frame'] + 130 * 352
        src.command('rvol ' + a + ' 0')
        fast.sample(0, 0)
        src.command('rvol ' + a + ' 100')
        fast.sample(8000, -4000)
        src.command('calibrate')
        fast.wait('flush')
        assert src.command('targets 0 0', 'not_allowed')['targets'] == dict(speaker=True, pod=True)
        src.command('mute 1')
        src.wait('calibration', lambda c: c == 'done')
        fast.wait('phase', quiet=True)
        src.command('mute 0')
        resumed = fast.sample(8000, -4000)
        assert first['stream'] != resumed['stream']
        src.command('latency 11025')
        fast.wait('flush')
        again = fast.sample(8000, -4000)
        assert again['stream'] != resumed['stream']
        state = src.command('targets 0 0')
        assert state['canRoute'] and all(x['on'] for x in state['receivers'])
        fast.wait('flush')
        alone = fast.sample(8000, -4000)
        assert alone['stream'] != again['stream']
        assert src.command('calibrate', 'not_allowed')['err'] is None
        src.command('targets 0 0')
        assert fast.sample(8000, -4000)['stream'] == alone['stream']
        assert not src.command('off')['canRoute']
        fast.wait('flush')
        state = fast.wait('phase', lambda p: p == 'off', quiet=True)
        assert all(not x['on'] for x in state['receivers'])


def local_playback(program):
    with session(program=program) as (h, connect, start):
        seq = 0
        def local(command, expect='ok'):
            nonlocal seq
            seq += 1
            h.tell(f'local {seq} {command}')
            assert h.wait(f'local {seq} ').split()[-1] == expect

        receiver = connect()
        key = receiver.command('listen')['listener']
        select = 'receiver ' + key + ' 1'
        remote = connect()
        remote.wait('phase', lambda phase: phase == 'off')
        local(select, 'not_allowed')
        remote.command('on')
        state = remote.wait('phase', lambda phase: phase == 'on')
        assert not state['canRoute'] and not state['source']
        remote.command(select, 'not_allowed')
        receiver.command(select, 'not_allowed')
        code, _, body = h.http('POST', '/api/do', select, {'X-OscSync-Id': uuid.uuid4().hex})
        assert code == 200 and json.loads(body)['errorCode'] == 'not_allowed'
        local('listen', 'bad_value')
        local('rvol ' + key + ' 120', 'bad_value')
        local('receiver deadbeef 1', 'not_found')
        local('rvol ' + key + ' 50')

        def running():
            # 不允许首包抢在解除静音或启用的状态行前面。
            until = time.monotonic() + .4
            while time.monotonic() < until:
                row = receiver.line(.4)
                assert 'pcm' not in row
                if row.get('phase') == 'on' and not row['mute'] and row['receivers'][0]['on']:
                    assert time.monotonic() < until
                    return receiver.sample(4096, -2048)
            raise AssertionError('missed immediate listener update')

        local(select)
        first = running()
        h.tell('snapshot')
        h.wait('snapshot 1 True 50 True')
        remote.command('mute 1')
        receiver.wait('flush')
        receiver.wait('mute', quiet=True)
        remote.command('mute 0')
        second = running()
        assert second['stream'] != first['stream']
        h.tell('key mute')
        receiver.wait('flush')
        receiver.wait('mute', quiet=True)
        h.tell('key unmute')
        third = running()
        assert third['stream'] != second['stream']
        # 让轮询看到一次静音，再在两次轮询之间远程解除、立即用键盘静音。
        # 每轮都必须有两次 flush，且后一次解除后首包仍紧跟状态。
        for _ in range(3):
            remote.command('mute 1')
            receiver.wait('flush')
            receiver.wait('mute', quiet=True)
            time.sleep(.18)
            remote.command('mute 0')
            second = running()
            h.tell('key mute')
            receiver.wait('flush')
            receiver.wait('mute', quiet=True)
            h.tell('key unmute')
            third = running()
            assert third['stream'] != second['stream']
        state = remote.command('targets 0 0')
        assert state['receivers'][0]['on'] and state['err'] is None
        receiver.wait('flush')
        alone = receiver.sample(4096, -2048)
        assert alone['stream'] != third['stream']
        h.tell('hold')
        h.wait('held True')

        # 网络源顶掉本机。窗口要重新勾选，旧引擎随后发包和停止都不影响新输出。
        phone = connect(48000)
        start(phone)
        receiver.wait('flush')
        state = phone.wait('phase', lambda p: p == 'on')
        assert state['canRoute'] and not state['receivers'][0]['on']
        assert state['targets'] == dict(speaker=False, pod=False)
        receiver.wait('phase', quiet=True)
        local(select)
        new = receiver.sample(4000, -2000)
        assert new['stream'] != alone['stream']
        h.tell('late')
        h.wait('late True')
        for _ in range(15):
            packet = receiver.wait('pcm')
            assert packet['stream'] == new['stream'] and packet['frame'] > new['frame']
        local('receiver ' + key + ' 0')
        receiver.wait('flush')
        receiver.wait('phase', quiet=True)
        local(select)
        receiver.sample(4000, -2000)
        remote.command('off')
        receiver.wait('flush')
        remote.command('on')
        state = remote.wait('phase', lambda p: p == 'on')
        assert not state['source'] and not state['receivers'][0]['on']
        receiver.wait('phase', quiet=True)
        local(select)
        receiver.sample(4096, -2048)
        remote.command('off')
        receiver.wait('flush')
        local(select, 'not_allowed')
        # 未勾电脑时，保留实体音箱自己的系统静音，不能阻塞独立接收器。
        assert remote.command('mute 1')['mute']
        remote.command('on')
        remote.wait('phase', lambda phase: phase == 'on')
        assert not remote.command('mute 0')['mute']
        local(select)
        receiver.sample(4096, -2048)
        assert remote.command('off')['mute']
        receiver.wait('flush')


permissions()
group_preview()
revoke()
playback()
exe = os.environ.get('OSCSYNC_FAKES')
if exe:
    program = [exe] if os.name == 'nt' else shlex.split(exe)
    group_preview(program=program)
    playback(program=program)
    local_playback(program)
print('授权、吊销、慢连接、对时、校准、换档、本机与网络换源、首包顺序和旧引擎隔离通过')
