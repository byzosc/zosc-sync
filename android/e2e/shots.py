#!/usr/bin/env python3
"""Screenshots of every screen, from the gallery in the debug build. Needs a running emulator, see emulator.sh.

  ./shots.py [scene ...]      files go to e2e/shots/

Other variants: SHOTS="en-light zh-dark", FONT=1.5, STILL=1 (no animations), SIZE=1968x2184/420 (pixels and density,
here those of an unfolded phone; 2280x1080/440 is a phone on its side).
"""
import os, re, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
ADB = [os.environ['ANDROID_HOME'] + '/platform-tools/adb', '-s', 'emulator-' + os.environ.get('EMULATOR_PORT', '5580')]
APP = 'com.zosc.oscsync'
SCENES = re.findall(r'^            "(\w+)" to ', open(HERE + '/../app/src/debug/java/com/zosc/oscsync/GalleryActivity.kt').read(), re.M)


def shell(c): return subprocess.run(ADB + ['shell', c], capture_output=True, text=True, timeout=60).stdout


def main():
    os.makedirs(HERE + '/shots', exist_ok=True)
    font = os.environ.get('FONT', '1.0')
    size, _, density = os.environ.get('SIZE', '').partition('/')
    if size: shell(f'wm size {size}; wm density {density}; wm user-rotation lock 0')
    extra = ('' if font == '1.0' else '-font' + font) + ('-still' if os.environ.get('STILL') else '') + ('-' + size if size else '')
    # STILL=1: for people who have switched animations off, everything jumps to where it would come to rest
    speed = 0 if os.environ.get('STILL') else 1
    shell('; '.join(f'settings put global {s}_scale {speed}' for s in ('window_animation', 'transition_animation', 'animator_duration')))
    # a full battery, full reception and always the same time in the status bar
    shell('settings put global sysui_demo_allowed 1; am broadcast -a com.android.systemui.demo -e command enter; am broadcast -a com.android.systemui.demo -e command clock -e hhmm 0941;'
          'am broadcast -a com.android.systemui.demo -e command battery -e level 100 -e plugged false; am broadcast -a com.android.systemui.demo -e command notifications -e visible false;'
          f'settings put system font_scale {font}')
    for variant in os.environ.get('SHOTS', 'zh-dark zh-light').split():
        lang, theme = variant.split('-')
        shell(f"cmd uimode night {'yes' if theme == 'dark' else 'no'}; cmd locale set-app-locales {APP} --locales {'zh-CN' if lang == 'zh' else 'en-US'}; am force-stop {APP}")
        for scene in sys.argv[1:] or SCENES:
            shell(f'am start -W -n {APP}/.GalleryActivity -e scene {scene} --ez alone true')
            time.sleep(2.5 if speed else 1)  # until the disc has come together
            name = f"{HERE}/shots/{scene}-{variant}{extra}.png"
            with open(name, 'wb') as f: subprocess.run(ADB + ['exec-out', 'screencap', '-p'], stdout=f, timeout=30)
        print(variant, 'done', flush=True)
    if size: shell('wm size reset; wm density reset')
    shell('settings put system font_scale 1.0; am broadcast -a com.android.systemui.demo -e command exit')


if __name__ == '__main__': main()
