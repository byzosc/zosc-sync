"""A host that speaks docs/protocol.md, for tests. It plays nothing. It measures how much of a 440 Hz tone arrives."""
import array, json, math, socket, struct, threading, time


class Session:
    def __init__(self, host, sock):
        self.host, self.sock = host, sock
        self.allowed, self.gone = threading.Event(), False
        self.commands, self.chunks, self.bytes = [], [], 0
        self.lock = threading.Lock()
        self.output = threading.RLock()
        self.error_code = ''
        self.first_targets = None
        self.listener = ''
        threading.Thread(target=self.serve, daemon=True).start()

    def exactly(self, n):
        d = b''
        while len(d) < n:
            x = self.sock.recv(n - len(d))
            if not x: raise EOFError
            d += x
        return d

    def say(self, **state):
        with self.output:
            self.sock.sendall((json.dumps(state, ensure_ascii=False) + '\n').encode())

    def state(self):
        h = self.host
        source = h.source()
        phase = h.phase or ('on' if source else 'off')
        state = dict(phase=phase, message=h.message, host=dict(id='e2e-host', name='Studio'), err=.31, podVolume=h.volume['podvol'], speakerVolume=h.volume['speaker'], rear=False, offset=250, latency=22050,
                     source=source.name if source else '', mute=h.mute, linked=h.linked, media=h.media, outputs=[dict(id='a', name='USB speakers', on=True), dict(id='b', name='Headphones', on=False)],
                     pods=[dict(id='p', name='Living room', on=True)], acks=len(self.commands), errorCode=self.error_code)
        if h.receivers is not None:
            state.update(receivers=[dict(item) for item in h.receivers], canRoute=h.can_route(self))
        if self.listener: state['listener'] = self.listener
        if h.targets is not None:
            state.update(targets=dict(h.targets), calibration=h.calibration)
            if not h.pair(): state['err'] = None
        return state

    def reply(self):
        # A slow reader may delay its own connection only.
        with self.output:
            with self.host.routes:
                if self.gone or self.host.frozen: return
                state = self.state()
            self.say(**state)

    def report(self):
        try:
            while not self.allowed.is_set():
                self.say(phase='waiting', message='click Allow', code='4071')
                self.allowed.wait(.5)
            self.host.known.add(self.id)
            self.host.admit(self)
            threading.Thread(target=self.read, daemon=True).start()
            while not self.gone:
                self.reply()
                time.sleep(.5)
        except (OSError, EOFError): self.close()

    def serve(self):
        try:
            self.sock.settimeout(10)
            line = b''
            while not line.endswith(b'\n') and len(line) <= 201: line += self.exactly(1)
            self.hello = line.decode().rstrip('\n')
            word, version, rate, self.id, self.name = self.hello.split(' ', 4)
            assert (word, version) == ('OSCSYNC', '2') and 16 <= len(self.id) <= 64 and len(line) <= 201, 'invalid hello'
            self.rate = int(rate)
            if not self.host.ask or self.id in self.host.known: self.allowed.set()
            self.sock.settimeout(None)
            self.host.sessions.append(self)
            self.report()
        except (OSError, EOFError): self.close()

    def read(self):
        try:
            while True:
                while self.host.frozen: time.sleep(.05)
                kind, size = struct.unpack('<BI', self.exactly(5))
                assert kind in (1, 2) and size <= 65536, (kind, size)
                data = self.exactly(size)
                if kind == 2: self.command(data.decode('ascii'))
                else:
                    if size and self.first_targets is None:
                        with self.host.routes:
                            self.first_targets = dict(self.host.targets or {})
                    with self.lock:
                        self.bytes += size
                        self.chunks.append((time.time(), data))
                        while len(self.chunks) > 400: self.chunks.pop(0)
        except (OSError, EOFError): self.close()

    def command(self, text):
        with self.host.routes:
            stopped = self.apply(text)
        if stopped: stopped.bye('', 'turned_off')
        self.reply()

    def apply(self, text):
        self.commands.append(text)
        verb, _, value = text.partition(' ')
        h = self.host
        self.error_code = ''
        if verb == 'targets':
            if h.targets is None: self.error_code = 'unknown_command'
            elif value not in ('0 0', '0 1', '1 0', '1 1'): self.error_code = 'bad_value'
            elif self.listener or h.calibration == 'running': self.error_code = 'not_allowed'
            else:
                choices = dict(speaker=value[0] == '1', pod=value[2] == '1')
                if h.targets != choices: h.targets = choices
        elif verb == 'calibrate':
            if not h.pair(): self.error_code = 'not_allowed'
            else: h.calibration = 'running'
        elif verb in ('receiver', 'rvol'):
            self.error_code = h.route(self, verb, value)
        elif verb in h.volume: h.volume[verb] = int(value)
        elif verb == 'mute': h.mute = value == '1'
        elif verb == 'link': h.linked = value == '1'
        elif verb in ('play', 'pause'): h.media['playing'] = verb == 'play'
        elif verb == 'on': h.phase = 'on'
        elif verb == 'off':
            h.phase = ''
            stopped = h.source()
            h.set_source(None)
            return stopped

    def bye(self, message, reason):
        self.say(phase='off', bye=True, message=message, reason=reason)
        self.close()

    def close(self):
        with self.host.routes:
            if self.gone: return
            self.gone = True
            if self.host.source() is self: self.host.set_source(None)
        try: self.sock.shutdown(socket.SHUT_RDWR)
        except OSError: pass
        self.sock.close()

    def tone(self, seconds=.5):
        """Share of full scale of the 440 Hz tone in the newest sound; 0 when nothing arrived lately."""
        with self.lock: data = b''.join(d for t, d in self.chunks if t > time.time() - seconds)
        if len(data) < self.rate * 4 * seconds * .5: return 0
        left = array.array('h', data[:len(data) // 4 * 4])[::2]
        w = 2 * math.pi * 440 / self.rate
        c = sum(v * math.cos(w * i) for i, v in enumerate(left)); s = sum(v * math.sin(w * i) for i, v in enumerate(left))
        return 2 * math.hypot(c, s) / len(left) / 32768


class FakeHost:
    def __init__(self, port=8791, ask=False, receivers=None, targets=None):
        self.port, self.ask, self.frozen, self.known = port, ask, False, set()
        self.phase, self.message, self.mute, self.linked = '', '', False, True  # phase: empty for "on while a source plays"
        self.volume = dict(podvol=30, speaker=20)
        self.media = dict(app='Music', title='A song', artist='Somebody', playing=True)
        self.sessions = []
        self.routes = threading.RLock()
        self.receivers = receivers  # None for an old host, [] for a host waiting for a computer to register
        self.targets = dict(speaker=True, pod=True) if targets is True else targets
        self.calibration = ''
        self.active = None
        self.start()

    def start(self):
        self.server = socket.create_server(('127.0.0.1', self.port), reuse_port=False)
        threading.Thread(target=self.accept, args=(self.server,), daemon=True).start()

    def accept(self, server):
        while True:
            try: Session(self, server.accept()[0])
            except OSError: return

    def stop(self):
        """Like a computer that shuts down: the port closes and so does every connection."""
        self.server.close()
        for s in self.sessions: s.close()

    def source(self):
        return self.active

    def pair(self):
        return self.targets is None or (self.targets.get('speaker') is True and self.targets.get('pod') is True)

    def admit(self, session):
        with self.routes:
            if not session.rate or session.gone: return
            old = self.active
            self.set_source(session)
        if old:
            try: old.bye(session.name, 'replaced')
            except OSError: old.close()

    def set_source(self, session):
        self.active = session
        for item in self.receivers or []: item['on'] = False

    def can_route(self, session):
        return bool(self.active and session.id and self.active.id == session.id and not session.gone and not session.listener)

    def route(self, session, verb, value):
        if self.receivers is None: return 'unknown_command'
        if not self.can_route(session): return 'not_allowed'
        registration, _, level = value.partition(' ')
        if not 8 <= len(registration) <= 32 or any(c not in '0123456789abcdef' for c in registration): return 'bad_value'
        if not level.isascii() or not level.isdecimal() or len(level) > 3 or int(level) > (1 if verb == 'receiver' else 100): return 'bad_value'
        item = next((r for r in self.receivers if r['id'] == registration), None)
        if item is None: return 'not_found'
        if verb == 'receiver': item['on'] = bool(int(level))
        else: item['volume'] = int(level)
        return ''

    def tone(self):
        s = self.source()
        return s.tone() if s else 0
