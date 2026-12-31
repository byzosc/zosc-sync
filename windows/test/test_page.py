"""网页遥控自己的脚本：从假主机拿到拼好的网页，在 node 里的假浏览器跑（page/page.js）。没有 node 就跳过。
有 OSCSYNC_FAKES 的话，还拿窗口照 Face.cs、Words.cs 算出来的几千种样子去对，两边差一个字都算错。"""
import os, shlex, shutil, subprocess, sys, tempfile
from host import *

node = shutil.which('node')
if not node: print('跳过：没有 node'); sys.exit(0)
h = Host()
try: html = h.http('GET', '/')[2]
finally: h.stop()
f = tempfile.NamedTemporaryFile('w', suffix='.html', delete=False, encoding='utf8'); f.write(html); f.close()
faces = tempfile.NamedTemporaryFile('wb', suffix='.jsonl', delete=False); own = os.environ.get('OSCSYNC_FAKES')
if own: subprocess.run(([own] if os.path.exists(own) else shlex.split(own)) + ['faces'], stdout=faces, timeout=60, check=True)
faces.close()
try: r = subprocess.run([node, os.path.join(os.path.dirname(os.path.abspath(__file__)), 'page', 'page.js'), f.name], timeout=110, env=dict(os.environ, FACES=faces.name if own else ''))
finally: os.unlink(f.name); os.unlink(faces.name)
sys.exit(r.returncode)
