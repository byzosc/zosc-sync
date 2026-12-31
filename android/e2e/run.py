#!/usr/bin/env python3
"""End-to-end test: the real app in an emulator, another app that plays a tone, and a fake host on this computer.

  ./emulator.sh start
  ./run.py [scenario ...]      all scenarios when none is given; screenshots go to e2e/shots/
  ./emulator.sh stop

Needs ANDROID_HOME, and the APKs from ../gradlew :app:assembleDebug :tone:assembleDebug.
"""
import glob, os, re, subprocess, sys, time, xml.etree.ElementTree as ET
from fake_host import FakeHost

HERE = os.path.dirname(os.path.abspath(__file__))
SERIAL = 'emulator-' + os.environ.get('EMULATOR_PORT', '5580')
APP, TONE = 'com.zosc.oscsync', 'com.zosc.oscsync.tone'
PLAY = 'Play this phone.s sound'
LOUD = .05  # the tone plays at 0.18 of full scale
HOST = '10.0.2.2'  # this computer, seen from the emulator
CALLER = '5550100'


def adb(*args, timeout=60, check=False):
    r = subprocess.run([os.environ['ANDROID_HOME'] + '/platform-tools/adb', '-s', SERIAL, *args], capture_output=True, timeout=timeout)
    if check and r.returncode: raise RuntimeError(f'adb {args}: {r.stderr.decode()[:400]}')
    return r.stdout.decode(errors='replace')


def shell(command, **kw): return adb('shell', command, **kw)


def shot(name):
    os.makedirs(HERE + '/shots', exist_ok=True)
    with open(f'{HERE}/shots/{name}.png', 'wb') as f:
        subprocess.run([os.environ['ANDROID_HOME'] + '/platform-tools/adb', '-s', SERIAL, 'exec-out', 'screencap', '-p'], stdout=f, timeout=30)


def nodes():
    """What is on the screen, as (text, center, left edge)."""
    shell('rm -f /sdcard/ui.xml')
    shell('uiautomator dump /sdcard/ui.xml')
    xml = shell('cat /sdcard/ui.xml')
    if '<hierarchy' not in xml: return []
    out = []
    for n in ET.fromstring(xml[xml.index('<?xml'):] if '<?xml' in xml else xml).iter('node'):
        x0, y0, x1, y1 = map(int, re.findall(r'-?\d+', n.get('bounds')))
        for text in {n.get('text'), n.get('content-desc')} - {'', None}: out.append((text, ((x0 + x1) // 2, (y0 + y1) // 2), x0))
    return out


def find(pattern, timeout=15, left=0):
    """The middle of what says this. With [left], a point so many pixels from its left edge."""
    end = time.time() + timeout
    seen = []
    while time.time() < end:
        seen = nodes()
        for text, (x, y), x0 in seen:
            if re.fullmatch(pattern, text, re.S | re.I): return (x0 + left if left else x), y  # some of Android's buttons shout
        time.sleep(.3)
    shot('not-found')
    raise AssertionError(f'"{pattern}" is not on the screen ({len(seen)} labels)')


def tap(pattern, timeout=15, left=0):
    x, y = find(pattern, timeout, left)
    shell(f'input tap {x} {y}')


def wait(what, check, timeout):
    start = time.time()
    while time.time() - start < timeout:
        if check(): return time.time() - start
        time.sleep(.2)
    shot('failed')
    raise AssertionError(f'{what}: not within {timeout} s')


def stays(what, check, seconds):
    end = time.time() + seconds
    while time.time() < end:
        assert check(), f'{what}: broke after {seconds - (end - time.time()):.1f} s'
        time.sleep(.5)


def notifications(): return shell('dumpsys notification --noredact')
def music_volume(): return int(re.search(r'STREAM_MUSIC.*?streamVolume:(\d+)', shell('dumpsys audio'), re.S).group(1))  # 0 while muted
def open_app(): shell(f'am start -W -n {APP}/.MainActivity')
def home(): shell('input keyevent KEYCODE_HOME')
def reachable(): return ' 0% packet loss' in shell(f'ping -c 1 -W 1 {HOST}')
def on_wifi(): return 'Wifi is connected' in shell('cmd wifi status')


def network():
    """Whatever the last scenario did to it."""
    if reachable(): return
    shell('svc wifi enable; svc data enable')
    wait('the phone is back on a network', reachable, 60)


def require_isolation():
    """Fail closed before opening the app, including when rerunning just one scenario."""
    flag = """'name="alone" value="true"'"""
    if shell(f'run-as {APP} grep -q {flag} shared_prefs/oscsync.xml && echo isolated').strip() != 'isolated':
        raise RuntimeError('Cast.alone is not confirmed in the debug app')


class Test:
    def __init__(self):
        self.host = FakeHost()
        self.phone_volume = 9

    def loud(self): return self.host.tone() > LOUD
    def silent(self): return self.host.source() is not None and self.host.tone() < LOUD / 10

    def introduce(self, picture=None):
        """Tells the app where the fake host is."""
        tap('Type an address')
        find('Add')
        shell(f'input text {HOST}')
        if picture: shot(picture)
        tap('Add')

    def begin(self):
        """From the list of devices to sound. Returns the number of taps."""
        taps = 0
        tap(PLAY + '|Play again')
        taps += 1
        end = time.time() + 40
        while time.time() < end and not self.loud():
            for text, (x, y), _ in nodes():
                if re.fullmatch(r'While using the app|Share screen|Start now|Start|Next', text, re.I):
                    shell(f'input tap {x} {y}')
                    taps += 1
                    break
        wait('sound at the host', self.loud, 10)
        return taps

    def ensure_playing(self):
        if self.loud(): return
        network()
        if not self.host.server or self.host.server.fileno() < 0: self.host.start()
        self.host.frozen, self.host.ask = False, False
        shell(f'am start-foreground-service -n {TONE}/.ToneService')
        open_app()
        if any(t == 'Type an address' for t, _, _ in nodes()): self.introduce()  # an earlier scenario broke off before that
        self.begin()

    # ---- scenarios ----

    def first_run(self):
        for a in (APP, TONE): adb('uninstall', a)
        for apk in (glob.glob(HERE + '/../app/build/outputs/apk/debug/*.apk') + glob.glob(HERE + '/../tone/build/outputs/apk/debug/*.apk')): adb('install', '-r', apk, timeout=180, check=True)
        shell('settings put global window_animation_scale 0; settings put global transition_animation_scale 0; settings put global animator_duration_scale 0; svc power stayon true')
        shell(f'am start-foreground-service -n {TONE}/.ToneService')
        shell('cmd media_session volume --stream 3 --set 9')
        shell(f'am start -W -n {APP}/.GalleryActivity --ez alone true')  # the emulator hears the real speakers around here: never touch them
        shell(f'am force-stop {APP}')
        require_isolation()
        open_app()
        shot('1-first-open')
        self.introduce('2-address')
        find(PLAY)
        shot('3-found')
        before = music_volume()
        start = time.time()
        taps = self.begin()
        shot('4-playing')
        assert re.fullmatch(r'OSCSYNC 2 (44100|48000) [0-9a-f]{32} .+', self.host.source().hello), 'invalid source hello'
        assert music_volume() == 0 and before > 0, 'the phone is not muted'
        self.phone_volume = before
        tap('Allow notifications to stop it from there')
        tap('Allow')
        return f'{taps} taps and {time.time() - start:.0f} s from the list to sound (a script taps slowly)'

    def background(self):
        self.ensure_playing()
        home()
        stays('sound in the background', self.loud, 8)

    def locked(self):
        self.ensure_playing()
        shell('locksettings set-pin 1234; svc power stayon false')
        try:
            shell('input keyevent KEYCODE_SLEEP')
            time.sleep(3)
            assert re.search(r'mWakefulness=(Asleep|Dozing)', shell('dumpsys power')), 'the screen is still on'
            assert 'KeyguardShowing=true' in re.sub(r'(?i)(is|m)?keyguardshowing=', 'KeyguardShowing=', shell('dumpsys activity activities')), 'not locked'
            stays('sound while locked', self.loud, 25)
            shell('dumpsys battery unplug; dumpsys deviceidle force-idle')
            stays('sound in deep doze', self.loud, 25)
            state = shell('dumpsys deviceidle get deep').strip()
        finally:
            shell('dumpsys deviceidle unforce; dumpsys battery reset; input keyevent KEYCODE_WAKEUP; wm dismiss-keyguard; input text 1234; input keyevent KEYCODE_ENTER')
            time.sleep(1)
            shell('locksettings clear --old 1234; svc power stayon true')
        return f'deviceidle: {state}'

    def talk(self):
        adb('emu', 'gsm', 'call', CALLER)
        wait('ringing', lambda: 'mCallState=1' in shell('dumpsys telephony.registry'), 10)
        adb('emu', 'gsm', 'accept', CALLER)
        wait('the call is on', lambda: 'mCallState=2' in shell('dumpsys telephony.registry'), 10)

    def call(self):
        self.ensure_playing()
        session = self.host.source()
        self.talk()
        try:
            wait('the music pauses', self.silent, 10)
            time.sleep(5)
        finally: adb('emu', 'gsm', 'cancel', CALLER)
        t = wait('the music comes back', self.loud, 15)
        assert self.host.source() is session, 'it had to connect again'
        return f'back {t:.1f} s after the call'

    def stopped_during_a_call(self):
        """The phone's own volume cannot be put right before the call is over, and then the app is in the background."""
        self.ensure_playing()
        home()
        self.talk()
        try:
            time.sleep(2)
            self.host.source().bye('', 'turned_off')
            wait('it says what it waits for', lambda: 'comes back after the call' in notifications(), 5)
            time.sleep(3)
        finally: adb('emu', 'gsm', 'cancel', CALLER)
        t = wait('the phone has its volume back', lambda: music_volume() == self.phone_volume, 10)
        wait('the service is gone', lambda: 'CastService' not in shell(f'dumpsys activity services {APP}'), 5)
        return f'{t:.1f} s after the call'

    def unmuted_by_android(self):
        """That is what connecting headphones does, without a change of the volume."""
        self.ensure_playing()
        home()
        for _ in range(3):
            shell('cmd audio adj-unmute 3')
            wait('the phone is quiet again', lambda: music_volume() == 0, 2)
            time.sleep(.5)

    def volume_keys(self):
        """With another app in front, the keys change the speakers; play and pause still go to the music app."""
        self.ensure_playing()
        home()
        v = self.host.volume
        for key, sign in (('UP', 1), ('DOWN', -1), ('DOWN', -1)):
            before = dict(v)
            shell(f'input keyevent KEYCODE_VOLUME_{key}')
            wait(f'volume {key}', lambda: (v['podvol'] - before['podvol']) * sign > 0 and (v['speaker'] - before['speaker']) * sign > 0, 5)
        assert music_volume() == 0, 'the phone itself got louder'
        shell('input keyevent KEYCODE_MEDIA_PAUSE')
        wait('the music app pauses', self.silent, 5)
        shell('input keyevent KEYCODE_MEDIA_PLAY')
        wait('and plays again', self.loud, 10)
        time.sleep(1.5)
        before = dict(v)
        shell('input keyevent KEYCODE_VOLUME_DOWN')
        wait('the keys still work after the music app has started again', lambda: v['podvol'] < before['podvol'], 5)
        assert music_volume() == 0, 'the phone itself got louder'

    def volume_keys_in_the_music_app(self):
        """Android gives the keys to the app in front when it plays. Its own volume must not change, the speakers' must."""
        self.ensure_playing()
        shell(f'am start -W -n {TONE}/.ToneActivity')
        time.sleep(1)
        v = self.host.volume
        for key, sign in (('UP', 1), ('UP', 1), ('DOWN', -1), ('DOWN', -1), ('DOWN', -1)):
            before = dict(v)
            shell(f'input keyevent KEYCODE_VOLUME_{key}')
            wait(f'volume {key}', lambda: (v['podvol'] - before['podvol']) * sign > 0 and (v['speaker'] - before['speaker']) * sign > 0, 5)
            wait('the phone stays silent', lambda: music_volume() == 0, 2)
        shot('a-music-app')
        home()
        shell('cmd statusbar expand-notifications')
        tap('Stop')
        shell('cmd statusbar collapse')
        wait('it stops', lambda: self.host.source() is None, 10)
        wait('the phone has its volume back', lambda: music_volume() == self.phone_volume, 5)

    def host_restarts(self):
        self.ensure_playing()
        home()
        self.host.stop()
        wait('the notification says so', lambda: 'getting it back' in notifications(), 15)
        time.sleep(25)
        self.host.start()
        t = wait('sound after the restart', self.loud, 25)
        assert 'Playing on “Studio”' in notifications()
        return f'sound {t:.1f} s after the host was back'

    def host_loses_power(self):
        self.ensure_playing()
        old = self.host.source()
        self.host.frozen = True
        wait('the phone notices', lambda: 'getting it back' in notifications(), 15)
        time.sleep(5)
        self.host.frozen = False
        t = wait('sound afterwards', lambda: self.loud() and self.host.source() is not old, 25)
        return f'sound {t:.1f} s after the host was back'

    def wifi_goes_and_returns(self):
        self.ensure_playing()
        shell('svc data disable; svc wifi disable')
        try:
            wait('the phone notices', lambda: 'getting it back' in notifications(), 20)
            time.sleep(15)
            shell('svc wifi enable')
            joined = wait('the phone joins the Wi-Fi', lambda: on_wifi() and reachable(), 90)
            t = wait('sound afterwards', self.loud, 25)
        finally: shell('svc wifi enable; svc data enable')
        return f'Wi-Fi after {joined:.1f} s, sound {t:.1f} s later'

    def wifi_changes_to_another_network(self):
        self.ensure_playing()
        old = self.host.source()
        shell('svc data enable; svc wifi disable')  # goes on over the emulator's mobile network, with another address
        try: t = wait('sound over the other network', lambda: self.loud() and self.host.source() is not old, 30)
        finally: shell('svc wifi enable')
        return f'sound after {t:.1f} s'

    def audio_service_restarts(self):
        self.ensure_playing()
        adb('root')
        time.sleep(2)
        adb('wait-for-device')
        shell('pkill audioserver')
        time.sleep(1)
        t = wait('sound afterwards', self.loud, 25)
        return f'sound {t:.1f} s after the restart'

    def goodbye(self):
        self.ensure_playing()
        home()
        n = len(self.host.sessions)
        self.host.source().bye('Ann', 'replaced')
        wait('the reason in a notification', lambda: '“Ann” is playing now' in notifications(), 10)
        time.sleep(6)
        assert len(self.host.sessions) == n, 'it connected again'
        wait('the phone has its volume back', lambda: music_volume() == self.phone_volume, 5)
        open_app()
        find('“Ann” is playing now')
        shot('5-goodbye')
        tap('Play this phone instead')
        tap('Share screen|Start now')
        wait('sound again', self.loud, 15)

    def second_time(self):
        """One tap in the app and one in Android's dialog."""
        shell(f'am force-stop {APP}')
        self.host.ask = False
        shell(f'am start-foreground-service -n {TONE}/.ToneService')
        open_app()
        taps = self.begin()
        assert taps == 2, f'{taps} taps'
        return f'{taps} taps'

    def allow_on_host(self):
        shell(f'am force-stop {APP}')
        self.host.known.clear()
        self.host.ask = True
        try:
            open_app()
            find('Click Allow on the computer')
            find('4071')
            shot('6-allow')
            time.sleep(12)  # longer than any timeout between status lines
            self.host.sessions[-1].allowed.set()
            self.begin()
        finally: self.host.ask = False

    def host_not_running(self):
        shell(f'am force-stop {APP}')
        self.host.stop()
        open_app()
        find('ZoscSync isn.t open on “Studio”', 15)
        shot('7-not-running')
        self.host.start()
        find(PLAY, 20)  # it notices by itself
        self.begin()

    def refused_dialogs(self):
        shell(f'am force-stop {APP}; pm revoke {APP} android.permission.RECORD_AUDIO; pm clear-permission-flags {APP} android.permission.RECORD_AUDIO user-set user-fixed')
        open_app()
        tap(PLAY)
        tap('Don.t allow')
        find('Microphone permission needed')
        shot('8-no-microphone')
        tap('Try again')
        tap('Don.t allow')
        tap('Try again')
        find('In the settings, tap Permissions.*')
        tap('Open settings')
        find('Permissions')
        shell(f'pm grant {APP} android.permission.RECORD_AUDIO; am force-stop {APP}')
        open_app()
        tap(PLAY)
        tap('Cancel')
        find('No sound without sharing the screen')
        shot('9-no-sharing')

    def remote_control(self):
        shell(f'am force-stop {APP}')
        self.host.phase = 'on'  # it plays its own music
        try:
            open_app()
            find('A song')
            shot('10-remote')
            s = self.host.sessions[-1]
            assert s.rate == 0, 'the remote sent a source hello'
            tap('Pause')
            wait('pause', lambda: 'pause' in s.commands, 5)
            find('Play')
            tap('Next song')
            tap('Next song')
            wait('next twice', lambda: s.commands.count('next') == 2, 5)
            x, y = find('Computer')
            v = self.host.volume
            apart = v['podvol'] - v['speaker']
            shell(f'input swipe {x} {y} {x + 500} {y} 600')
            wait('the volume stops at 40', lambda: v['speaker'] == 40, 5)
            assert v['podvol'] - v['speaker'] == apart, f'they do not move together: {v}'
            shell(f'input swipe {x} {y} {x + 200} {y} 600')
            wait('and goes on with a second pull', lambda: v['speaker'] > 45, 5)
            shot('11-linked')
            tap('Link volumes')
            wait('the link opens', lambda: 'link 0' in s.commands, 5)
            find('Each on its own')
            shot('12-unlinked')
            time.sleep(.5)
            loud, x, y = v['speaker'], *find('Living room')
            shell(f'input swipe {x} {y} {x - 200} {y} 600')
            wait('the other one moves alone', lambda: v['podvol'] - v['speaker'] < apart - 5, 5)
            assert v['speaker'] == loud, f'both moved: {v}'
            tap('Computer')  # only pulling changes the volume
            tap('Computer', left=100)  # and a tap on the name opens the details
            tap('Headphones')
            assert self.host.volume['speaker'] == loud, 'a tap changed the volume'
            wait('output', lambda: 'output b' in s.commands, 5)
            home()
            wait('the remote hangs up when nobody looks', lambda: s.gone, 5)
        finally: self.host.phase = ''

    def additional_speakers(self):
        """Two live registrations can have the same name. All changes go through the existing source."""
        self.ensure_playing()
        open_app()
        session = self.host.source()
        items = [dict(id=f'abc0{i:04d}', name='Room', on=False, volume=30) for i in (1, 2)]
        with self.host.routes: self.host.receivers = items
        try:
            tap('More speakers')
            for i, item in enumerate(items, 1):
                tap(f'Room · {i:04d}')
                wait('speaker joined', lambda: item['on'], 5)
            find('2 of 2 selected')
            tap('Turn up Room · 0001')
            tap('Turn down Room · 0002')
            wait('separate volumes', lambda: [r['volume'] for r in items] == [31, 29], 5)
            for i, item in enumerate(items, 1):
                tap(f'Room · {i:04d}')
                wait('speaker removed', lambda: not item['on'], 5)
            find('0 of 2 selected')
            assert self.host.source() is session and self.loud(), 'the original stream was interrupted'
        finally:
            # When the extension disappears, both the sheet and the entry must close.
            with self.host.routes: self.host.receivers = None
        find('Stop')
        assert not any(t == 'More speakers' for t, _, _ in nodes()), 'legacy host still offers routing'

    def quick_settings(self):
        """One tap on the button there, one in Android's dialog. The app is not running before that."""
        shell(f'cmd statusbar add-tile {APP}/{APP}.CastTile')
        home()
        time.sleep(1)
        shell(f'am force-stop {APP}')
        shell('cmd statusbar expand-settings')
        tap('ZoscSync.*')
        tap('Share screen|Start now')
        wait('sound', self.loud, 15)
        shell('cmd statusbar expand-settings')
        tap('ZoscSync.*')
        wait('it stops', lambda: self.host.source() is None, 10)
        shell('cmd statusbar collapse')

    def android_closes_the_app(self):
        """The app cannot go on without the permission, but it must not leave the phone silent without a word."""
        self.ensure_playing()
        home()
        adb('root')
        time.sleep(2)
        adb('wait-for-device')
        shell(f'kill -9 $(pidof {APP})')
        wait('it says so', lambda: 'Android ended the sharing' in notifications(), 30)
        open_app()
        wait('the phone has its volume back', lambda: music_volume() == self.phone_volume, 5)

    ORDER = ['first_run', 'additional_speakers', 'background', 'locked', 'volume_keys', 'volume_keys_in_the_music_app', 'unmuted_by_android', 'android_closes_the_app', 'call', 'stopped_during_a_call', 'host_restarts', 'host_loses_power', 'wifi_goes_and_returns', 'wifi_changes_to_another_network',
             'audio_service_restarts', 'goodbye', 'second_time', 'quick_settings', 'allow_on_host', 'host_not_running', 'refused_dialogs', 'remote_control']


def main():
    test, failed = Test(), 0
    for name in sys.argv[1:] or Test.ORDER:
        if name != 'first_run': require_isolation()
        start = time.time()
        try: result, note = 'ok  ', getattr(test, name)() or ''
        except Exception as e:
            result, note, failed = 'FAIL', f'{type(e).__name__}: {e}', failed + 1
            # A full device dump may include addresses, identifiers and notification contents.
            note += f' (sessions={len(test.host.sessions)}, source={test.host.source() is not None})'
        print(f'{result} {name:32} {time.time() - start:5.0f} s  {note}', flush=True)
    sys.exit(1 if failed else 0)


if __name__ == '__main__': main()
