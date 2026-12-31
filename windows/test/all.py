"""在 Windows 上把 test_*.py 一起跑：python all.py <编好的 OscSync.exe>。VPS 上用 run.sh。"""
import glob, os, subprocess, sys
d = os.path.dirname(os.path.abspath(__file__)); p = {f: subprocess.Popen([sys.executable, f] + sys.argv[1:], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding='utf8') for f in sorted(glob.glob(os.path.join(glob.escape(d), 'test_*.py')))}
bad = 0
for f, q in p.items(): o = q.communicate(timeout=120)[0].strip(); bad |= q.returncode; print(os.path.basename(f), o)
sys.exit(1 if bad else 0)
