// 开关、重连、换默认声卡。
// 规矩：开、停、换音箱这些都在 Work 队里做，一件做完再做下一件。每次打开另起一条线跑 Run，带着自己那一轮的号 g；
// 它只在拿着 gate、而且 g 还等于 gen 时才改状态，所以停了又开的时候，上一轮的收尾动不了这一轮的东西。
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Threading;

static class Sync {
    public static volatile string Phase = "off", Message = "", Trouble = ""; // off / connecting / on；给人看的话；放不下去的短码
    public static volatile string Ended = ""; // 放不下去、不再试了的时候，跟着停掉的是哪台设备的声音。电脑自己的不会停，空着
    public static volatile bool Played;       // 打开以后两边一起响过没有：没响过的，不能说「断了」
    /// 接不上时试多少秒才算了。测试会改短
    public static int Patience = 300;
    public static volatile List<Finder.Found> Pods = new List<Finder.Found>();
    static readonly object gate = new object(); static int gen, calibrating; public static volatile string Calibration = ""; // 校准：running / done / failed，没做过是空的

    static volatile bool want, quiet; static volatile Engine eng; static volatile NetSource net; static volatile string podNow = "";

    // 本机只放到外部输出时，自动放弃重连也要把默认设备留在虚拟声卡上。
    // 此时会话已 off，托盘仍应允许用户按停，主动交还默认设备。
    static volatile bool holdDefault;
    public static bool Wanted { get { return want || holdDefault; } }
    public static bool Quiet { get { return want && quiet; } }
    public static bool Calibrating { get { return calibrating != 0; } }
    public static Engine Current { get { return eng; } }
    public static string Source { get { NetSource n = net; return n == null ? "" : n.Name; } }
    // Only the primary pair survives a restart. Never restore listeners or start an engine here.
    const string TargetKey = "primaryTargets";
    static volatile int targets;
    static Sync() {
        string saved = Store.Get(TargetKey, null);
        targets = saved == null ? 3 :
            saved.Length == 1 && saved[0] >= '0' && saved[0] <= '3' ? saved[0] - '0' : 0;
    }
    public static int Targets { get { return targets; } }
    static Engine preparing;
    public static Fault SetTargets(bool useSpeaker, bool usePod) {
        int pair = (useSpeaker ? 1 : 0) | (usePod ? 2 : 0);
        Fault fault = Restart(pair);
        // Work serializes changes. Keep disk I/O outside the engine lock and before the reply.
        if (fault == null && Store.Get(TargetKey, "") != pair.ToString(CultureInfo.InvariantCulture))
            Store.Set(TargetKey, pair);
        return fault;
    }

    public static bool Rear { get { return Store.Get("rear", "0") == "1"; } set { Store.Set("rear", value ? 1 : 0); Engine e = eng; if (e != null) e.Rear = value; } }
    /// 几个音量一起调。没动过就是开着的
    public static bool Linked { get { return Store.Get("linked", "1") != "0"; } set { Store.Set("linked", value ? 1 : 0); } }
    public static double Offset { get { return Store.Num("offset", 250); } set { double v = Math.Max(-200, Math.Min(1500, value)); Store.Set("offset", v.ToString("0.0", CultureInfo.InvariantCulture)); Engine e = eng; if (e != null) e.OffsetMs = v; } }
    /// 上次用麦克风量出来的位置；没量过是默认的 250。手动微调从这里往两边算
    public static double OffsetAuto { get { return Store.Num("offsetauto", 250); } }
    public static double PodVolume { get { return Store.Num("podvol", 30); } set { double v = Math.Max(0, Math.Min(100, value)); Store.Set("podvol", v.ToString("0", CultureInfo.InvariantCulture)); Engine e = eng; if (e != null) e.SetPodVolume(v); } }
    public static int Latency { get { return (int)Store.Num("latency", 22050); } set { if (value == Latency) return; Store.Set("latency", value); Restart(); } }
    public static string PodName { get { return Store.Get("pod", ""); } set { if (value == PodName) return; Store.Set("pod", value); lock (gate) ClearOutputError(2); if (podNow == value) return; podNow = value; if ((targets & 2) != 0) { Played = false; Restart(); } Receivers.Discover(Pods, Find(value)); } } // 正用着的就是它：记住就行，不用重接
    /// 该用哪个 HomePod。它这会儿不在，也还是这个名字；空的是随便哪个
    public static string PodWanted { get { return want ? podNow : PodName; } }
    // 只清改选或取消的那一路。没有改动的输出仍可能在等待原设备。
    static void ClearOutputError(int changed) {
        if ((Box.FailedOutput(Trouble) & changed) != 0) Message = Trouble = Ended = "";
    }
    /// 停着的时候音箱插上了、HomePod 找到了：再说「没有」就不对了
    public static void Cured(string trouble) { lock (gate) if (!want && Trouble == trouble) Message = Trouble = Ended = ""; }
    /// 第几轮：开、停、重接都会变。拿来认「这份状态是按之前的还是按之后的」
    public static int Round { get { return gen; } }

    // ---- 开、停 ----

    // 音箱还在连接或等待重试时也要能停。由 Work 串行取消准备，不让收包线程等设备。
    // 同一手机可以马上再播，旧连接退出时不能按设备名或身份停掉新连接。
    static void SourceLeft(NetSource departed) {
        Work.Post(delegate { if (net == departed) Halt(""); });
    }

    /// 手机或 Mac 接进来了：顶掉现在的，放它的
    public static void Play(NetSource n) {
        if (!n.WatchDeparture(SourceLeft)) return;
        NetSource old = net; Halt("", "", n);
        if (old != null) old.Close(Words.Format("被{0}顶掉了", "{0} took over", Words.Q(n.Name)), "replaced");
        Store.Log("网络声源接入，" + n.Rate + "Hz"); Begin(n);
    }

    /// 放电脑自己的声音
    public static void TurnOn(Dictionary<string, int> selected = null) { if (!want) { Begin(null, selected); return; } NetSource n = net; if (n != null) throw new Exception(Words.Format("正在放{0}的声音，先停掉它", "It is playing the sound of {0}, stop that first", Words.Q(n.Name))); }

    /// 再试一次：声源不变，马上重新接，手机正放着的就还是它。已经停了的，放电脑自己的声音
    public static void Again() { if (want) Restart(); else Begin(null); }

    /// why = "" 是有人按了停；不然是放不下去了
    public static void TurnOff(string why, string trouble = "") { NetSource n = net; Halt(why, trouble); if (n != null) n.Close(why == "" ? Words.W("电脑上关掉了", "Turned off on the computer") : why, why == "" ? "turned_off" : "failed"); }

    public static Action BeforeStart = delegate { };
    static Dictionary<string, int> prepared;
    static void Begin(NetSource n, Dictionary<string, int> selected = null) {
        BeforeStart();
        int g;
        lock (gate) {
            if (n == null && (targets & 1) == 0) RouteCapture(CaptureDevice());
            prepared = n == null ? selected : null;
            want = true; holdDefault = false; net = n; podNow = PodName; g = ++gen;
            Phase = "connecting"; Message = Words.W("正在连接…", "Connecting…"); Trouble = Ended = ""; Played = false;
        }
        Spawn(g);
    }

    static void CancelPreparing() {
        Engine e = preparing; preparing = null;
        if (e != null) e.CancelStart();
    }

    static void Spawn(int g) { Thread t = new Thread(delegate() { Run(g); }) { IsBackground = true }; t.SetApartmentState(ApartmentState.MTA); t.Start(); }

    static void Halt(string why, string trouble = "", NetSource next = null) {
        Engine e; bool announceStop;
        lock (gate) {
            // A handoff passes through off internally. Never offer that
            // transient state as a stopped group to a separate controller.
            announceStop = next == null && want;
            prepared = null;
            Receivers.Source(next, announceStop && net == null && why == "" && trouble == "");
            holdDefault = trouble != "" && (targets & 1) == 0 && Store.Get("restore", "") != "";
            want = false; gen++; CancelPreparing(); e = eng; eng = null;
            // 本机让给网络声源时，如果没有勾电脑音箱，继续截住原来的本机声音。
            if (!holdDefault && (next == null || (targets & 1) != 0)) GiveBack();
            quiet = false; Ended = trouble != "" ? Source : ""; net = null; Phase = "off"; Message = why; Trouble = trouble;
        }
        // The retiring source has its own final ack/bye sequence.
        if (announceStop) NetSource.RefreshPanels(includeSources: false);
        if (e != null) e.Stop();
    }

    // 同一声源重接时不交还默认声卡。先使上一轮失效，再停掉输出，最后才回命令。
    static Fault Restart(int selection = -1) {
        Engine e; int g;
        lock (gate) {
            if (selection >= 0) {
                if (Calibrating) return Remote.Calibrating();
                if (selection == targets) return null;
                if (want && net == null && (selection & 1) == 0) RouteCapture(CaptureDevice());
                ClearOutputError(targets & ~selection);
                targets = selection;
            }
            if (!want) {
                // 自动停止后勾回电脑，才可交还默认声卡。改选本身不启动播放。
                if (holdDefault && (targets & 1) != 0) { holdDefault = false; GiveBack(); }
                return null;
            }
            g = ++gen; CancelPreparing(); e = eng; Receivers.Stop(e); eng = null;
            Phase = "connecting";
            if (selection < 0 || Trouble == "") { Message = Words.W("正在连接…", "Connecting…"); Trouble = ""; }
        }
        if (e != null) e.Stop();
        Spawn(g);
        return null;
    }

    static bool Same(int g) { lock (gate) return g == gen; }

    static void Run(int g) {
        string stick = podNow, moan = ""; long down = 0; // 这一轮用哪个 HomePod。放上过以后就只认它：掉线了等它回来，不自己改放别的屋
        for (int fail = 0; ; ) {
            NetSource src; int selection;
            lock (gate) { if (g != gen) return; src = net; selection = targets; }
            bool useSpeaker = (selection & 1) != 0, usePod = (selection & 2) != 0;
            if (src != null && !src.Alive) { Work.Post(delegate { if (Same(g)) Halt(""); }); return; }
            Engine e = null; ManualResetEvent done = new ManualResetEvent(false); string why = "", code = "other";
            try {
                Endpoint real = useSpeaker ? Best() : null;
                if ((src == null || (useSpeaker && (real == null || !real.Background))) && !Desk.Ready())
                    throw new Snag("signed_out", Words.W("远程桌面断开后没接回来，在电脑前登录一下", "Nobody is signed in at the computer. Sign in there"));
                Endpoint fake = src == null ? CaptureDevice() : null;
                if (useSpeaker && real == null) real = Best();
                if (useSpeaker && real == null) throw new Snag("speaker_missing", Words.W("没找到选中的电脑音箱", "The selected speaker is missing"));
                Finder.Found pod = null;
                if (usePod) {
                    if (fail > 0 || Find(stick) == null) Scan();
                    if (!Same(g)) return;
                    pod = Find(stick);
                    if (pod == null) throw new Snag("homepod_missing", Words.W("没找到选中的 HomePod", "The selected HomePod is missing"));
                }
                e = new Engine(src) { Rear = Rear, OffsetMs = Offset, Latency = Latency, PodVolume = PodVolume, Quiet = quiet, Log = Store.Log };
                e.Stopped = delegate(string c, string w) { code = c; why = w; done.Set(); };
                lock (gate) {
                    if (g != gen) return;
                    preparing = e;
                }
                e.Start(fake, real, pod == null ? null : pod.Host, pod == null ? 0 : pod.Port);
                lock (gate) {
                    if (preparing == e) preparing = null;
                    if (g == gen && (src == null || src.Alive)) {
                        if (src == null) { RouteCapture(fake); quiet = IsMuted(fake); }
                        if (real != null) { Store.Set("speaker", real.Id); }
                        if (pod != null) stick = podNow = pod.Name;
                        e.Rear = Rear; e.OffsetMs = Offset; e.PodVolume = PodVolume; e.Quiet = quiet;
                        e.Activate();
                        eng = e; Phase = "on"; Message = ""; Trouble = ""; Played = true;
                        Receivers.Start(src, e, quiet || Calibrating, prepared);
                        prepared = null;
                    }
                }
                if (eng != e) { e.Stop(); if (Same(g) && src != null && !src.Alive) continue; return; }
                NetSource.RefreshPanels(includeSources: true);
                if (pod != null) Finder.Remember(pod);
                Store.Log("开始同步：" + (src == null ? "电脑" : "网络声源") + " 偏移 " + Offset + "ms"); long since = Clock.Nanos();
                while (!done.WaitOne(120)) {
                    if (!Same(g)) return; if (src != null && !src.Alive) break; if (fail > 0 && Clock.Nanos() - since > 30000000000L) fail = 0;
                    if (src == null) lock (gate) {
                        if (g != gen || eng != e) return;
                        // 键盘和远程命令都能改虚拟声卡。读数、比较和应用必须与 Mute 串行。
                        bool on = IsMuted(fake);
                        if (on != quiet) {
                            quiet = on;
                            if (on) Receivers.Pause(e, true);
                            e.SetQuiet(on);
                            if (!on) { if (useSpeaker) Silence(real, false); Receivers.Pause(e, Calibrating); }
                        }
                    }
                }
                if (src != null && !src.Alive) continue;
            } catch (Exception x) { code = Snag.Of(x); why = x.Message.Trim(); if (e != null) e.Stop(); }
            // 掉线了多半会自己回来（重启、更新、网断一下），所以多等几分钟；没装虚拟声卡、家庭 App 里没开放这种，再试也一样，当场说
            fail++; if (fail == 1) down = Clock.Nanos(); int f = fail; bool give = !Played && Hopeless(code) || Clock.Nanos() - down > Patience * 1000000000L;
            lock (gate) { if (g != gen) return; if (preparing == e) preparing = null; Receivers.Stop(e); eng = null; if (!give) { Phase = "connecting"; Message = why + Words.Format("，重连第 {0} 次", ", try {0}", f); Trouble = code; } }
            if (why != moan || give) Store.Log("停了：" + why); moan = why; if (give) { Work.Post(delegate { if (Same(g)) TurnOff(Words.W("连不上：", "Could not connect: ") + why, code); }); return; }
            for (int i = 0; i < Math.Min(10, fail) * 10 && Same(g); i++) Thread.Sleep(100);
        }
    }
    static bool Hopeless(string code) { return code == "no_capture" || code == "speaker_missing" || code == "homepod_refused"; }

    // ---- 音箱 ----

    static bool Steam(Endpoint e) { return e.Name.IndexOf("Steam Streaming", StringComparison.OrdinalIgnoreCase) >= 0; }
    static bool IsVirtual(Endpoint e) { return e != null && e.Name.IndexOf("Steam Streaming Speakers", StringComparison.OrdinalIgnoreCase) >= 0; }

    static Endpoint CaptureDevice() {
        foreach (Endpoint x in Endpoint.All(0)) if (IsVirtual(x)) return x;
        throw new Snag("no_capture", Words.W("没找到虚拟声卡 Steam Streaming Speakers", "The virtual sound device Steam Streaming Speakers is missing"));
    }

    // 在 gate 内调用。记住接管前的默认设备，整个会话（含改选和重连）只切入一次。
    static void RouteCapture(Endpoint fake) {
        Endpoint d = Endpoint.Default(0);
        if (IsVirtual(d)) return;
        if (d != null && !Steam(d)) Store.Set("restore", d.Id);
        fake.WriteVolume(1, quiet ? 1 : 0);
        fake.MakeDefault();
    }

    // 一旦选过就按编号找。被拔掉时不把声音送往另一台设备。
    static Endpoint Available(string id, bool playback = false) {
        Endpoint d = id == "" ? null : playback ? Endpoint.Speaker(id) : Endpoint.ById(id);
        return d != null && !Steam(d) && d.Active ? d : null;
    }
    internal static Endpoint Best() {
        string id = Store.Get("speaker", "");
        if (id == "") id = Store.Get("restore", "");
        if (id != "") return Available(id, true);
        Endpoint d = Endpoint.Speaker("");
        return d != null && !Steam(d) && d.Active ? d : null;
    }
    static Endpoint RealSpeaker() { return Best(); }

    /// 把默认声卡换回真音箱（只有放电脑自己的声音时才换走过）。静着音的先把真音箱静掉，别突然响起来。要拿着 gate
    static void GiveBack() {
        if (Store.Get("restore", "") == "") return;
        try { if (quiet && net == null) { Endpoint s = Available(Store.Get("restore", "")); if (s != null) Silence(s, true); } Settle(); } catch (Exception e) { Store.Log("还原默认声卡失败：" + e.Message); }
    }
    /// 远程桌面里看不到这台电脑自己的声卡，换不了，也不能当成已经换好了：账留着，回到本机再换
    static void Settle() {
        Endpoint d = Endpoint.Default(0);
        if (IsVirtual(d)) { Endpoint s = Available(Store.Get("restore", "")); if (s == null) return; s.MakeDefault(); if (IsVirtual(Endpoint.Default(0))) return; Store.Log("已还原默认声卡"); }
        else { bool here = false; foreach (Endpoint e in Endpoint.All(0)) here |= IsVirtual(e); if (!here) return; }
        Store.Set("restore", "");
    }
    /// 上次没来得及换回（断电、崩溃、正在远程桌面里）的，补上。打开程序时做一次，之后没还清就隔几秒看一次
    public static void Repair() { lock (gate) if (!Wanted && eng == null && Store.Get("restore", "") != "") try { Settle(); } catch (Exception e) { Store.Log("还原默认声卡失败：" + e.Message); } }
    public static void Watch() { Thread t = new Thread(delegate() { while (true) { Thread.Sleep(3000); if (!Wanted && eng == null && Store.Get("restore", "") != "") Work.Post(Repair); } }) { IsBackground = true }; t.Start(); }

    static bool IsMuted(Endpoint d) { float v; int m; d.ReadVolume(out v, out m); return m != 0; }
    static void Silence(Endpoint d, bool on) { if (d == null) return; float v; int m; d.ReadVolume(out v, out m); if ((m != 0) != on) d.WriteVolume(v, on ? 1 : 0); }

    /// 调真音箱的音量。往上调顺便解开静音；往下调的人是嫌吵，静着的就让它静着
    public static void SpeakerVolume(double pct) {
        Endpoint d = RealSpeaker(); if (d == null) throw new Exception(Words.W("电脑没有音箱", "The computer has no speaker")); float v; int m; d.ReadVolume(out v, out m); bool up = Math.Round(pct) > Math.Round(v * 100); if (up) { Mute(false); m = 0; } d.WriteVolume((float)(Math.Max(0, Math.Min(100, pct)) / 100), m);
    }

    /// 静音管「这台电脑正在放的一切」：同步开着时两边一起静，关着时就是音箱
    public static void Mute(bool on) {
        lock (gate) {
            Engine e = eng; if (want) { quiet = on; if (on) Receivers.Pause(e, true); if (e != null) e.SetQuiet(on); }
            if (!want || net == null) {
                Endpoint selected = !want ? RealSpeaker() : null;
                Silence(selected != null && selected.Background ? selected : Endpoint.Default(0), on);
            }
            if (!on) { if (!want || (targets & 1) != 0) Silence(RealSpeaker(), false); Receivers.Pause(e, Calibrating); }
        }
    }

    /// 真音箱的音量和名字，和声卡上按着的静音（引擎自己的静音另看 Quiet）；没有音箱时音量 -1
    public static void ReadSpeaker(out int volume, out bool mute, out string name) {
        volume = -1; mute = false; name = ""; Endpoint d = RealSpeaker(); if (d == null) return; float v; int m; d.ReadVolume(out v, out m); volume = (int)Math.Round(v * 100); mute = m != 0; name = d.Name;
    }

    public static List<Item> Outputs() { List<Item> l = new List<Item>(); Endpoint now = RealSpeaker(); foreach (Endpoint e in Endpoint.Speakers()) if (!Steam(e)) l.Add(Box.Make(e.Id, e.Name, now != null && e.Id == now.Id)); return l; }

    // 本机正在截声音时只换渲染设备，不能把默认声卡临时切出虚拟声卡。
    public static void PickSpeaker(string id) {
        Endpoint s = Available(id, true);
        if (s == null) throw new Exception(Words.W("这个音箱现在用不了", "That speaker can’t be used right now"));
        bool restart;
        lock (gate) {
            bool selected = (targets & 1) != 0;
            if (!s.Background && selected && want && net == null && IsVirtual(Endpoint.Default(0))) Store.Set("restore", id);
            else if (!s.Background && selected && (!want || net != null)) { s.MakeDefault(); Store.Set("restore", ""); }
            Store.Set("speaker", id);
            restart = want && selected;
            ClearOutputError(1);
        }
        if (restart) Restart();
    }

    // ---- HomePod ----

    static Finder.Found Find(string name) { List<Finder.Found> l = Pods; foreach (Finder.Found f in l) if (f.Name == name) return f; return name == "" && l.Count > 0 ? l[0] : null; }
    public static void Scan() {
        List<Finder.Found> found = Finder.Scan(1800);
        if (found.Count > 0) Pods = found;
        Finder.Found primary = Find(PodWanted);
        Receivers.Discover(found, primary);
        if (primary != null) Cured("homepod_missing");
    }
    public static List<Item> PodList() { List<Item> l = new List<Item>(); Finder.Found now = Find(PodWanted); foreach (Finder.Found f in Pods) l.Add(Box.Make(f.Name, f.Name, f == now)); return l; }

    /// 用麦克风对齐，会响几声，要十来秒。现在做不了就当场抛出原因；能做就在后台做，做完把结果（给人看的话）交给 done。同时只做一个
    public static void Calibrate(Action<string> done) {
        if (targets != 3) throw new Exception(Words.W("先选中电脑音箱和 HomePod", "Select both primary outputs first"));
        Engine e = eng; if (e == null) throw new Exception(Words.W("先打开再校准", "Start playing together first")); if (quiet) throw new Exception(Words.W("先取消静音再校准", "Unmute it first")); if (Interlocked.Exchange(ref calibrating, 1) != 0) throw new Exception(Words.W("正在校准，等它做完", "It is aligning already, wait until that is done")); Calibration = "running";
        Receivers.Pause(e, true);
        Thread t = new Thread(delegate() {
            string say, how = "done";
            try {
                Endpoint mic = Endpoint.Default(1); if (mic == null) throw new Exception(Words.W("没有麦克风", "The computer has no microphone")); double d = e.Calibrate(mic); if (eng != e) throw new Exception(Words.W("校准到一半停了", "It stopped halfway"));
                Offset = e.OffsetMs; Store.Set("offsetauto", Offset); Store.Log("校准完：差 " + d.ToString("0.0") + "ms，偏移改成 " + Offset); string ms = Math.Abs(d).ToString("0"); say = Words.Format("校准好了：刚才差 {0} 毫秒，已经对齐", "Aligned. It was {0} ms off", ms);
            } catch (Exception x) { Store.Log("校准失败：" + x.Message); say = Words.W("没校准成：", "Could not align: ") + x.Message; how = "failed"; }
            try { done(say); } finally {
                lock (gate) { Calibration = how; calibrating = 0; Receivers.Pause(eng, quiet); }
            }
        }) { IsBackground = true }; t.SetApartmentState(ApartmentState.MTA); t.Start();
    }
}
