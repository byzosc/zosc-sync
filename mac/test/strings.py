#!/usr/bin/env python3
"""Is every text of the app translated? Run on a Mac: python3 test/strings.py [scratch folder]
The compiler lists the texts (they are the keys, in English); this compares them with Resources/*.lproj/Localizable.strings.
STRINGSDATA=<folder>: the lists are there already, from a build with -emit-localized-strings"""
import glob, json, os, plistlib, re, subprocess, sys, tempfile
os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')); out = sys.argv[1] if len(sys.argv) > 1 else tempfile.mkdtemp(); lists = os.environ.get('STRINGSDATA'); bad = 0; keys = {}
if not lists:
    lists = os.path.join(out, 'texts'); os.makedirs(lists, exist_ok=True)
    for name, files in [('OscSyncShared', glob.glob('Sources/OscSyncShared/*.swift')), ('OscSyncHost', glob.glob('Sources/OscSyncHost/*.swift')), ('OscSyncPanel', glob.glob('Sources/OscSyncPanel/*.swift') + glob.glob('Sources/OscSyncPanel/gen/*.swift') + glob.glob('Sources/OscSyncPanel/kit/*.swift'))]:
        r = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-target', 'arm64-apple-macos14.4', '-I', out, '-parse-as-library', '-module-name', name, '-emit-module', '-emit-module-path', os.path.join(out, name + '.swiftmodule'), '-emit-localized-strings', '-emit-localized-strings-path', lists, *files], capture_output=True, text=True)
        if r.returncode: print(r.stderr[-3000:]); sys.exit(1)
for f in glob.glob(lists + '/**/*.stringsdata', recursive=True):
    for l in json.load(open(f)).get('tables', {}).values():
        for e in l: keys.setdefault(e['key'], os.path.basename(f)[:-12])
for f in sorted(glob.glob('Resources/*.lproj/*.strings')):
    t = plistlib.loads(subprocess.run(['plutil', '-convert', 'xml1', '-o', '-', f], capture_output=True, check=True).stdout)
    if 'en.lproj' in f or 'InfoPlist' in f: continue
    formats = lambda s: sorted(re.findall(r'%(?:\d+\$)?(@|lld|d)', s))
    for k in sorted(set(keys) - set(t)): print(f'missing: {k!r} ({keys[k]})'); bad = 1
    for k in sorted(set(t) - set(keys)): print(f'not used any more: {k!r}'); bad = 1
    for k in set(t) & set(keys):
        if formats(k) != formats(t[k]): print(f'placeholders differ: {k!r}'); bad = 1
print('OK' if not bad else 'FAIL', len(keys), 'texts'); sys.exit(bad)
