"""安装脚本走一遍：命令全是假的（install_test.ps1），不碰真的计划任务、服务、防火墙、注册表。要 PowerShell 7：环境变量 OSCSYNC_PWSH 或者 PATH 里的 pwsh；没有就跳过。Windows 上不跑。"""
import os, re, shutil, subprocess, sys, tempfile, threading
from host import check, finish

pwsh = os.environ.get('OSCSYNC_PWSH') or shutil.which('pwsh')
if os.name == 'nt' or not pwsh: print('跳过：没有 PowerShell 7'); sys.exit(0)
HERE = os.path.dirname(os.path.abspath(__file__)); room = threading.Semaphore(2); out = {}
def go(case):
    with room, tempfile.TemporaryDirectory() as w:
        r = subprocess.run([pwsh, '-NoProfile', '-File', os.path.join(HERE, 'install_test.ps1'), '-Case', case, '-Work', w], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding='utf8', timeout=100, env=dict(os.environ, DOTNET_SYSTEM_GLOBALIZATION_INVARIANT='1', POWERSHELL_TELEMETRY_OPTOUT='1', NO_COLOR='1', TERM='dumb'))
        out[case] = r.stdout.replace(w, 'W')
CASES = 'fresh upgrade blocked nocompile notask nosid plain nouac two nofirewall nolink nolist stranger junction remove'.split()
t = [threading.Thread(target=go, args=(c,)) for c in CASES]; [x.start() for x in t]; [x.join() for x in t]
if '-v' in sys.argv: [print('===', c, '\n' + out[c]) for c in CASES]
def has(case, name, *want, no=()):
    o = out.get(case, ''); at = [o.find(w) for w in want]; check(f'{name}（{case}）', all(a >= 0 for a in at) and at == sorted(at) and not any(n in o for n in no), o)

ME = 'S-1-5-21-1-2-3-1001'
has('fresh', '新装：任务归桌面前的人，防火墙只放家里和 Tailscale，最后才启动', f'task OscSyncApp for {ME} runs "W/Program Files/OscSync/OscSync.exe"', 'rule on OscSyncHub TCP 8791 from LocalSubnet 100.64.0.0/10', 'rule on OscSyncWeb TCP 8788 from LocalSubnet 100.64.0.0/10', 'shortcut to W/Program Files/OscSync/OscSync.exe show', 'listed ', 'start task OscSyncApp with echo new', 'ZoscSync is installed', 'left: OscSync.exe', 'exe: echo new', no=('WARNING', 'not installed', 'sc delete', 'OscSync.exe.old'))
has('fresh', '能从系统设置里卸', 'listed UninstallString=powershell.exe -NoProfile -ExecutionPolicy Bypass -File "W/Program Files/OscSync/uninstall.ps1"'); has('fresh', '卸载要的两个脚本留在装的地方', 'stop.ps1 uninstall.ps1')
has('upgrade', '老版本升级：先换好再拆旧的服务和任务', 'task OscSyncApp', 'stop service OscSyncVolume', 'sc delete OscSyncVolume', 'remove task OscSyncMedia', 'start task OscSyncApp with echo new', 'left: OscSync.exe', no=('WARNING', 'PcVolume.exe\n', 'OscSync.exe.old')); check('升级后旧目录清掉了', out['upgrade'].count('PcVolume.exe') == 0, out['upgrade'])
has('blocked', '这台电脑不让跑新程序：什么都没动，旧的没停', 'not installed: this PC does not run', 'exit 2', 'left: OscSync.exe\n', 'exe: echo old', no=('stop task', 'rule', '@ task'))
has('nocompile', '编不过：什么都没动', 'not installed: compiling failed', 'exit 2', 'exe: echo old', no=('stop task', 'rule'))
has('notask', '任务登记不上：退回旧的，两个旧任务都再开起来，防火墙没动', 'stop task OscSyncApp', 'start task OscSyncApp with echo old', 'start task OscSyncMedia', 'not installed: could not register the sign-in task', 'exit 2', 'left: OscSync.exe\n', 'exe: echo old', no=('rule on', 'listed'))
has('nosid', '编号登记不上就用名字', 'task OscSyncApp for PC\\Somebody', 'ZoscSync is installed')
has('plain', '不是管理员：再开一个有权限的窗，带上原来的参数，自己什么都不做', 'elevate: powershell.exe', '-Elevated -User "Zhang San"', no=('stop task', 'chatter')); has('nouac', 'UAC 关掉了：说清楚，不无限弹窗', 'not installed: this PC does not ask for admin rights', 'waits for Enter', 'exit 2', no=('elevate:',))
has('two', '两个人都登录着：问是谁，什么都没动', 'several people are signed in', 'exit 2', no=('stop task',)); has('nofirewall', '防火墙服务关着：照样装好，提醒一声', 'WARNING: firewall rule OscSyncApp', 'ZoscSync is installed'); has('nolink', '开始菜单写不进：照样装好', 'WARNING: start menu', 'start task OscSyncApp with echo new', 'ZoscSync is installed'); has('nolist', '应用列表写不进：照样装好', 'WARNING: list of installed apps', 'ZoscSync is installed')
has('stranger', '旧目录是别人建的：不碰', 'ZoscSync is installed', 'PcVolume.exe'); has('junction', '旧目录是指到别处的链接：不顺着删', 'ZoscSync is installed', 'elsewhere: precious'); has('remove', '卸载：东西都拿走', 'stop task OscSyncApp', 'remove task OscSyncApp', 'rule off OscSyncWeb', 'ZoscSync is removed.', 'left: \n', no=('not removed', 'exe: '))
finish()
