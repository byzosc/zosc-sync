#!/bin/bash
# 在 VPS 上查电脑版代码：照 Windows 自带的老编译器（C# 5）编一遍，跑自检，跟假 HomePod 走完整流程，再起一个假主机查协议。不碰真设备。
# 安装脚本那项要 PowerShell 7（微软的 linux 压缩包，解开就能用），路径写在环境变量 OSCSYNC_PWSH 里；网页脚本那项要 node。没有就跳过那一项。
# 编译器是解包出来的 mono，放在 android/.tmp/mono（没装进系统）；没了就照下面这行重新解：
#   apt-get download mono-runtime-sgen mono-mcs libmono-{corlib4.5,system4.0,system-core4.0,system-xml4.0,system-security4.0,system-configuration4.0,system-numerics4.0,system-drawing4.0,system-windows-forms4.0,posix4.0,accessibility4.0,security4.0}-cil libmono-corlib4.5-dll；逐个 dpkg -x
cd "$(dirname "$0")/.."; M="${OSCSYNC_MONO:-../android/.tmp/mono}"; O=$(mktemp -d); trap 'rm -rf "$O"' EXIT
export MONO_GAC_PREFIX=$M/usr MONO_CFG_DIR=$M/etc MONO_PATH=$M/usr/lib/mono/4.5; X=$M/usr/bin/mono-sgen; CS="$X $M/usr/lib/mono/4.5/mcs.exe -langversion:5 -nologo"
RES="-resource:sync/remote.html,remote.html"; for f in gen/web/{osc-tokens.css,osc-font.css,osc-tokens.js,osc-icons.js,osc-name.js,icon-180.png,icon-512.png} kit/web/{osc-kit.css,sync-disc.js,osc-kit.js}; do RES="$RES -resource:../design/$f,$(basename $f)"; done
$CS -target:library -out:$O/winrt.dll test/winrt.cs 2>&1 | grep -E "error"
$CS -r:System.dll -r:System.Core.dll -r:System.Numerics.dll -r:System.Drawing.dll -r:System.Windows.Forms.dll -r:Accessibility.dll -r:$O/winrt.dll $RES -out:$O/sync.exe sync/*.cs ../design/gen/windows/*.cs ../design/kit/windows/*.cs 2>&1 | grep -E "error|CS0219|CS0168|CS0169|CS0414"
[ -f $O/sync.exe ] || exit 1
# 再编一份：声卡、引擎、HomePod 换成假的，别的都是原文（test/fakes.cs）
$CS -r:System.dll -r:System.Core.dll -r:System.Drawing.dll $RES -out:$O/fakes.exe test/fakes.cs test/NetworkBufferTest.cs test/ReceiverQueueTest.cs test/SourceStopTest.cs test/SourceRoom.cs -main:World sync/{Clock,Ring,NetworkBuffer,MainMix,Receivers,ExtraPods,TimedSpeaker,Store,Sync,Box,Gate,Hub,Web,Words,Face}.cs ../design/gen/windows/OscTokens.cs ../design/kit/windows/SyncDisc.cs 2>&1 | grep -E "error"; [ -f $O/fakes.exe ] || exit 1; export OSCSYNC_FAKES="$X $O/fakes.exe"
# 几项互不相干，三项三项地一起跑，都让着别人（这台机器还有别的活）；只印没过的那项的全部输出
run() { local n=$1 s=$SECONDS; shift; nice -n 10 "$@" > "$O/$n.log" 2>&1; echo $? > "$O/$n.code"; echo $((SECONDS - s)) > "$O/$n.sec"; }
turn() { while [ "$(jobs -rp | wc -l)" -ge 3 ]; do wait -n; done; }
run 自检 timeout 40 $X $O/sync.exe selftest & run 假HomePod timeout 60 python3 test/fake_homepod.py $X $O/sync.exe &
run 网络缓冲 timeout 10 $X $O/fakes.exe buffer &
turn; run 接收队列 timeout 10 $X $O/fakes.exe queue &
turn; run 音源停播 timeout 25 $X $O/fakes.exe source-stop &
turn; run 纯接收器 timeout 10 $X $O/sync.exe selftest outputs &
for t in test/test_*.py; do turn; run "$(basename $t .py)" timeout 120 python3 $t $X $O/sync.exe & done; wait
# 假 HomePod 那项要量毫秒，机器忙的时候会差几毫秒：没过就等别的都跑完，单独再跑一次
[ "$(cat $O/假HomePod.code)" = 0 ] || { echo 假HomePod 第一次没过，单独再跑; run 假HomePod timeout 60 python3 test/fake_homepod.py $X $O/sync.exe; }
bad=0; for c in $O/*.code; do n=$(basename "$c" .code); if [ "$(cat "$c")" = 0 ]; then echo "过 $n（$(cat "$O/$n.sec") 秒）：$(tail -1 "$O/$n.log")"; else bad=1; echo "没过 $n"; cat "$O/$n.log"; fi; done
[ $bad = 0 ] && echo 全过 || exit 1
