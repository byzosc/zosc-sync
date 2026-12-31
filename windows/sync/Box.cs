// 主机能做的事，收成一份：手机、网页、命令行、托盘窗口都从这里走。
// Box 是接口；RealBox 碰真声卡和播放器，FakeBox 是测试用的假主机，不出声、什么都不碰。
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Globalization;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

/// 能选的一个音箱
class Item { public string Id, Name, Raw; public bool On; }

/// 正在放什么
class Now { public string App = "", Title = "", Artist = ""; public bool Playing; }

/// 某一刻的全部状态
class Snap {
    public long InputGaps = -1, InputPadFrames;
    public InputGap LastInputGap;
    public void ReadInput(Engine e) {
        InputGap gap = e.LastInputGap;
        InputGaps = Interlocked.Read(ref e.InputGaps);
        InputPadFrames = Interlocked.Read(ref e.InputPadFrames);
        LastInputGap = gap != null && gap.Index == InputGaps ? gap : null;
    }
    public bool UseSpeaker = true, UsePod = true;
    public string Phase = "off", Message = "", Trouble = "", Calibration = "", Source = "", Speaker = "", Pod = "", Ended = ""; /* Pod：选的是哪个 HomePod，不在也写着。Ended、Played、Round 见 Sync */ public bool Played; public int Round; public double PodVolume, Offset, OffsetAuto = 250, Level, Err = double.NaN, Lag; public bool Rear, Mute, Linked = true; public int Latency = 22050, Volume = -1, Lost; public long Jumps;
    public List<Item> Outputs = new List<Item>(), Pods = new List<Item>(); public Now Media;
}

abstract class Box {
    // 位序与 Sync.Targets 一致。声源、截音等故障不属于任何一个主输出。
    public static int FailedOutput(string code) {
        if (code.StartsWith("speaker_", StringComparison.Ordinal)) return 1;
        if (code.StartsWith("homepod_", StringComparison.Ordinal)) return 2;
        return 0;
    }
    public abstract Snap Read();
    public abstract Fault Targets(bool speaker, bool pod);
    public abstract void On(Dictionary<string, int> selected = null);
    public abstract void Off();
    public abstract void Again();
    public abstract void Calibrate();
    public abstract void PodVolume(double v);
    public abstract void Offset(double v);
    public abstract void Rear(bool v);
    public abstract void Latency(int v);
    public abstract void Volume(int v);
    public abstract void Mute(bool v);
    public abstract void Link(bool v); // 几个音量一起调。这里只记着，挪的是拿着滑条的那一边
    public abstract void Press(string what); // play / pause / toggle / next / prev
    public abstract void Output(string raw);
    public abstract void Pod(string raw);
    public abstract void Scan();

    /// 音箱的短号：设备自己的编号太长，还带花括号。同一个设备每次都一样
    public static string Short(string raw) { using (SHA1 h = SHA1.Create()) return BitConverter.ToString(h.ComputeHash(Encoding.UTF8.GetBytes(raw)), 0, 4).Replace("-", "").ToLowerInvariant(); }
    public static Item Make(string raw, string name, bool on) { return new Item { Id = Short(raw), Name = name, Raw = raw, On = on }; }
}

/// 要动声卡、动开关的活排成一队，一件一件做：两台设备同时按，也不会撞在一起。里面不许等网络
static class Work {
    static readonly BlockingCollection<Action> q = new BlockingCollection<Action>();
    static readonly Thread t = Begin();
    static Thread Begin() { Thread w = new Thread(delegate() { foreach (Action a in q.GetConsumingEnumerable()) try { a(); } catch (Exception e) { Store.Log("没做成：" + e.Message); } }) { IsBackground = true, Name = "work" }; w.SetApartmentState(ApartmentState.MTA); w.Start(); return w; }
    public static void Post(Action a) { q.Add(a); }
    /// 排进去并等它做完；等不到返回 false（活还在队里，照样会做）
    public static bool Do(Action a, int ms) { if (Thread.CurrentThread == t) { a(); return true; } ManualResetEvent done = new ManualResetEvent(false); Post(delegate { try { a(); } finally { done.Set(); } }); return done.WaitOne(ms); }
}

/// 一台设备发来、还没做的命令。每台设备在 Work 队里最多排一件，轮着做：谁拖滑条也挡不住别人按停止；滑条一路发来的一串，只做最后一个
class Todo {
    class One { public string Cmd, Slider; public Action Start; public int Count = 1; public bool Lost; }
    readonly LinkedList<One> l = new LinkedList<One>(); bool queued; readonly Action<string, int, bool> run;
    /// run（命令，抵几条，后面有没有丢掉的）
    public Todo(Action<string, int, bool> run) { this.run = run; }
    static readonly Regex ReceiverVolume = new Regex(@"\Arvol [0-9a-f]{8,32} (?:[0-9]|[1-9][0-9]|100)\z");
    static string SliderKey(string command) {
        int i = command.IndexOf(' ');
        string word = i < 0 ? command : command.Substring(0, i);
        if (word == "speaker" || word == "podvol" || word == "offset") return word;
        // Keep each live registration separate. Malformed commands still need
        // their own validation and must never replace an earlier valid level.
        if (word == "rvol" && ReceiverVolume.IsMatch(command))
            return command.Substring(0, command.LastIndexOf(' '));
        return null;
    }

    public void Add(string cmd) { Enqueue(new One { Cmd = cmd, Slider = SliderKey(cmd) }); }
    // 本机预选与停止共用一个队列，不能把它拼成可从网络调用的命令。
    public void AddStart(Action start) { Enqueue(new One { Start = start }); }
    void Enqueue(One o) {
        lock (l) {
            // Never move a drag across a toggle or a stop. Carry the superseded
            // command count to the next item so acknowledgements stay in order.
            if (o.Slider != null) {
                for (var n = l.Last; n != null && !n.Value.Lost && n.Value.Slider != null; n = n.Previous) {
                    if (n.Value.Slider != o.Slider) continue;
                    (n.Next == null ? o : n.Next.Value).Count += n.Value.Count;
                    l.Remove(n);
                    break;
                }
            }
            if (l.Count >= 64) { One last = l.Last.Value; last.Count++; last.Lost = true; return; }
            l.AddLast(o); if (queued) return; queued = true;
        }
        Work.Post(Step);
    }
    void Step() {
        One o; lock (l) { o = l.First.Value; l.RemoveFirst(); }
        try {
            if (o.Start != null) o.Start();
            else run(o.Cmd, o.Count, o.Lost);
        } finally { bool more; lock (l) more = queued = l.Count > 0; if (more) Work.Post(Step); }
    }
}

/// 命令没做成：给程序看的短码，给人看的话
class Fault { public readonly string Code, Text; public Fault(string code, string text) { Code = code; Text = text; } public string Json { get { return "\"error\":" + Remote.Q(Text) + ",\"errorCode\":\"" + Code + "\""; } } }

/// 命令和状态的文字格式，见 docs/protocol.md
static class Remote {
    public static Box Box;

    public static string Q(string s) {
        StringBuilder b = new StringBuilder("\""); foreach (char c in s ?? "") { if (c == '"' || c == '\\') b.Append('\\').Append(c); else if (c < 32 || c == 127) b.Append(' '); else b.Append(c); }
        return b.Append('"').ToString();
    }
    static string N(double v) { return double.IsNaN(v) || double.IsInfinity(v) ? "null" : v.ToString("0.##", CultureInfo.InvariantCulture); }
    static string B(bool v) { return v ? "true" : "false"; }
    static string List(List<Item> l) { StringBuilder b = new StringBuilder("["); foreach (Item i in l) { if (b.Length > 1) b.Append(','); b.Append("{\"id\":" + Q(i.Id) + ",\"name\":" + Q(i.Name) + ",\"on\":" + B(i.On) + "}"); } return b.Append(']').ToString(); }

    public static string Media(Now m) { return m == null ? "null" : "{\"app\":" + Q(m.App) + ",\"title\":" + Q(m.Title) + ",\"artist\":" + Q(m.Artist) + ",\"playing\":" + B(m.Playing) + "}"; }

    /// 等着点允许时说的话：号码另放一格，好让对方显示大一点。没号码就是还没问到它，why 是为什么
    public static string Waiting(string say, string why) { System.Text.RegularExpressions.Match m = System.Text.RegularExpressions.Regex.Match(say, "[0-9]{4}"); return "{\"phase\":\"waiting\",\"message\":" + Q(say) + (m.Success ? ",\"code\":\"" + m.Value + "\"" : "") + (why == "" ? "" : ",\"reason\":\"" + why + "\"") + "}"; }

    public static string State() { return State(Box.Read()); }
    static string GapState(InputGap g) {
        if (g == null) return "";
        return ",\"inputLastGap\":{\"index\":" + g.Index + ",\"sinceAudioMs\":" + N(g.SinceAudioMs)
            + ",\"lateMs\":" + N(g.LateMs) + ",\"readyMs\":" + N(g.ReadyMs) + ",\"targetMs\":" + N(g.TargetMs)
            + (g.PaddedFrames < 0 ? "" : ",\"paddedFrames\":" + g.PaddedFrames + ",\"resumeMs\":" + N(g.ResumeMs)) + "}";
    }
    public static string State(Snap s) {
        return "{\"phase\":" + Q(s.Phase) + ",\"message\":" + Q(s.Message) + ",\"podVolume\":" + N(s.PodVolume) + ",\"offset\":" + N(s.Offset) + ",\"offsetAuto\":" + N(s.OffsetAuto) + ",\"rear\":" + B(s.Rear) + ",\"latency\":" + s.Latency
            + ",\"targets\":{\"speaker\":" + B(s.UseSpeaker) + ",\"pod\":" + B(s.UsePod) + "}"
            + (s.InputGaps < 0 ? "" : ",\"inputGaps\":" + s.InputGaps + ",\"inputPadFrames\":" + s.InputPadFrames + GapState(s.LastInputGap))
            + ",\"played\":" + B(s.Played) + (s.Trouble == "" ? "" : ",\"trouble\":" + Q(s.Trouble)) + (s.Ended == "" ? "" : ",\"ended\":" + Q(s.Ended)) + (s.Calibration == "" ? "" : ",\"calibration\":" + Q(s.Calibration)) + ",\"source\":" + Q(s.Source) + ",\"speakerVolume\":" + s.Volume + ",\"mute\":" + B(s.Mute) + ",\"linked\":" + B(s.Linked) + ",\"speaker\":" + Q(s.Speaker) + ",\"level\":" + N(s.Level) + ",\"err\":" + N(s.UseSpeaker && s.UsePod ? s.Err : double.NaN) + ",\"lag\":" + N(s.Lag) + ",\"jumps\":" + s.Jumps + ",\"lost\":" + s.Lost
            + ",\"media\":" + Media(s.Media) + ",\"outputs\":" + List(s.Outputs) + ",\"pods\":" + List(s.Pods) + ",\"pod\":" + Q(s.Pod) + ",\"lang\":\"" + Words.Tongue + "\"" + ",\"host\":{\"id\":" + Q(Gate.HostId) + ",\"name\":" + Q(Environment.MachineName) + "}}";
    }

    static Fault Bad(string why) { return new Fault("bad_value", why); }
    public static Fault Calibrating() { return new Fault("not_allowed", Words.W("校准中，等校准完再选音箱", "Wait until alignment finishes before choosing speakers")); }
    static Fault What { get { return new Fault("unknown_command", Words.W("不认识的命令", "Unknown command")); } }

    /// 做一条命令。做了返回 null；没做返回为什么。要在 Work 队里调
    public static Fault Do(string c, NetSource caller = null) { try { return Carry(c, caller); } catch (Exception e) { Store.Log("命令没做成：" + e.GetType().Name); return new Fault("failed", e.Message.Trim()); } }

    /// 看不懂的、超范围的，什么都不改
    static Fault Carry(string c, NetSource caller) {
        string[] a = (c ?? "").Trim().Split(' '); string k = a[0], arg = a.Length == 2 ? a[1] : null; Box x = Box;
        if (k == "listen" || k == "receiver" || k == "rvol") return Receivers.Command(caller, a);
        if (k == "targets") {
            if (caller != null && (caller.Listening || !caller.Alive)) return new Fault("not_allowed", Words.W("监听端不能选择输出", "A listener cannot choose outputs"));
            if (a.Length != 3 || (a[1] != "0" && a[1] != "1") || (a[2] != "0" && a[2] != "1"))
                return Bad(Words.W("两个音箱都要选 0 或 1", "Choose 0 or 1 for each output"));
            return x.Targets(a[1] == "1", a[2] == "1");
        }
        if (a.Length > 2) return What;
        if (arg == null) switch (k) {
            case "on": x.On(); return null;
            case "off": x.Off(); return null;
            case "again": x.Again(); return null;
            case "calibrate":
                Snap pair = x.Read();
                if (!pair.UseSpeaker || !pair.UsePod) return new Fault("not_allowed", Words.W("先选中电脑音箱和 HomePod", "Select both the computer speaker and HomePod first"));
                x.Calibrate(); return null;
            case "scan": x.Scan(); return null;
            case "play": case "pause": case "toggle": case "next": case "prev": x.Press(k); return null;
            default: return Array.IndexOf(new[] { "podvol", "speaker", "rear", "offset", "latency", "mute", "link", "output", "pod" }, k) >= 0 ? Bad(k + Words.W(" 后面要跟一个值", " needs a value")) : What;
        }
        if (k == "output" || k == "pod") {
            Snap s = x.Read(); foreach (Item i in k == "pod" ? s.Pods : s.Outputs) if (i.Id == arg) { if (k == "pod") x.Pod(i.Raw); else if (!i.On || s.Trouble != "") x.Output(i.Raw); return null; }
            return new Fault("not_found", Words.W("没有这个音箱", "No such speaker"));
        }
        if (Array.IndexOf(new[] { "podvol", "speaker", "rear", "offset", "latency", "mute", "link" }, k) < 0) return What;
        double v; if (!double.TryParse(arg, NumberStyles.AllowLeadingSign | NumberStyles.AllowDecimalPoint, CultureInfo.InvariantCulture, out v)) return Bad(k + Words.W(" 后面要跟数字", " needs a number"));
        bool pct = v >= 0 && v <= 100, bit = v == 0 || v == 1;
        switch (k) {
            case "podvol": if (!pct) return Bad(Words.W("音量是 0 到 100", "Volume goes from 0 to 100")); x.PodVolume(v); return null;
            case "speaker": if (!pct) return Bad(Words.W("音量是 0 到 100", "Volume goes from 0 to 100")); x.Volume((int)Math.Round(v)); return null;
            case "rear": if (!bit) return Bad(Words.W("rear 是 0 或 1", "rear is 0 or 1")); x.Rear(v == 1); return null;
            case "mute": if (!bit) return Bad(Words.W("mute 是 0 或 1", "mute is 0 or 1")); x.Mute(v == 1); return null;
            case "link": if (!bit) return Bad(Words.W("link 是 0 或 1", "link is 0 or 1")); x.Link(v == 1); return null;
            case "offset": if (v < -200 || v > 1500) return Bad(Words.W("偏移是 -200 到 1500 毫秒", "offset goes from -200 to 1500 ms")); x.Offset(v); return null;
            default: if (v != 11025 && v != 22050 && v != 66150) return Bad(Words.W("延迟只能是 11025、22050、66150", "latency is 11025, 22050 or 66150")); x.Latency((int)v); return null;
        }
    }
}

/// 真主机。声卡和播放器问一次要几十毫秒，有人在看时才在后台问，平时不问
class RealBox : Box {
    volatile string note = ""; readonly object lk = new object(), slow = new object(); long seen, soundAt = long.MinValue / 2, listAt = long.MinValue / 2, mediaAt = long.MinValue / 2;
    int volume = -1; bool mute; string speaker = ""; List<Item> outputs = new List<Item>(); Now media;

    public RealBox() {
        Spin(delegate { Sound(false); }); Spin(delegate { Song(false); });
    }
    void Spin(Action f) { Thread t = new Thread(delegate() { while (true) { Thread.Sleep(500); if (Ago(Interlocked.Read(ref seen)) < 5) Try(f); } }) { IsBackground = true }; t.SetApartmentState(ApartmentState.MTA); t.Start(); }
    static double Ago(long t) { return (Clock.Nanos() - t) / 1e9; }

    void Sound(bool now) { Sound(now, now); }
    void Sound(bool now, bool list) {
        lock (lk) {
            if (!now && Ago(soundAt) < 0.4) return;
            string name; Sync.ReadSpeaker(out volume, out mute, out name); speaker = name; soundAt = Clock.Nanos();
            if (list || Ago(listAt) > (Sync.Trouble.StartsWith("speaker", StringComparison.Ordinal) ? 1 : 5)) { // 正说着没有音箱的时候看勤一点：插上了马上就知道
                outputs = Sync.Outputs(); listAt = Clock.Nanos();
                if (outputs.Exists(delegate(Item i) { return i.On; })) Sync.Cured("speaker_missing");
            }
        }
    }
    void Song(bool now) { lock (slow) { if (!now && Ago(mediaAt) < 0.9) return; Now m = Media.Read(); media = m; mediaAt = Clock.Nanos(); } }

    public override Snap Read() {
        bool cold = Ago(Interlocked.Exchange(ref seen, Clock.Nanos())) > 5; if (cold || Ago(soundAt) > 5) { Try(delegate { Sound(true); }); Try(delegate { Song(true); }); }
        Engine e = Sync.Current; Snap s = new Snap { Round = Sync.Round, Phase = Sync.Phase, Trouble = Sync.Trouble, Ended = Sync.Ended, Played = Sync.Played, Calibration = Sync.Calibration, Message = Sync.Message != "" ? Sync.Message : Sync.Calibrating ? Words.W("正在校准，会响几声…", "Aligning, there will be a few sounds\u2026") : note, Source = Sync.Source, PodVolume = Sync.PodVolume, Offset = Sync.Offset, OffsetAuto = Sync.OffsetAuto, Rear = Sync.Rear, Linked = Sync.Linked, Latency = Sync.Latency };
        // 播放中按会话的实际静音放行首包。未启用的实体音箱和后台缓存都不能拦住接收器。
        lock (lk) { s.Volume = volume; s.Mute = s.Phase == "off" ? mute : Sync.Quiet; s.Speaker = speaker; s.Outputs = outputs; } s.Media = media; s.Pods = Sync.PodList(); s.Pod = Sync.PodWanted;
        int targets = Sync.Targets;
        s.UseSpeaker = (targets & 1) != 0; s.UsePod = (targets & 2) != 0;
        if (e != null) { s.Level = e.Level; s.Err = s.Phase == "on" && targets == 3 ? e.Error : double.NaN; s.Lag = e.CaptureLagMs; s.Jumps = e.Jumps; s.Lost = e.LostAsked; }
        if (e != null && !string.IsNullOrEmpty(s.Source)) s.ReadInput(e);
        return s;
    }
    static volatile string moan = ""; // 同一句错只记一次，不然每秒一行
    static void Try(Action a) { try { a(); } catch (Exception e) { string m = e.Message.Trim(); if (m != moan) { moan = m; Store.Log("查状态失败：" + m); } } }

    public override void On(Dictionary<string, int> selected = null) { Fresh(); Sync.TurnOn(selected); }
    public override Fault Targets(bool speaker, bool pod) { return Sync.SetTargets(speaker, pod); }
    void Fresh() { note = ""; if (!Sync.Calibrating) Sync.Calibration = ""; } // 上次校准的结果说过就算，不一直挂着
    public override void Again() { Fresh(); Sync.Again(); }
    public override void Off() { Fresh(); Sync.TurnOff(""); Try(delegate { Sound(true); }); }
    public override void PodVolume(double v) { Sync.PodVolume = v; }
    public override void Offset(double v) { Sync.Offset = v; }
    public override void Rear(bool v) { Sync.Rear = v; }
    public override void Link(bool v) { Sync.Linked = v; }
    public override void Latency(int v) { Sync.Latency = v; }
    public override void Volume(int v) { Sync.SpeakerVolume(v); Try(delegate { Sound(true, false); }); } // 滑条一路拖着：音箱名单不用跟着重列
    public override void Mute(bool v) { Sync.Mute(v); Try(delegate { Sound(true); }); }
    public override void Press(string what) { Media.Press(what); Thread.Sleep(350); Try(delegate { Song(true); }); }
    public override void Output(string raw) { Sync.PickSpeaker(raw); Try(delegate { Sound(true); }); }
    public override void Pod(string raw) { Sync.PodName = raw; }
    public override void Scan() { Thread t = new Thread(delegate() { Try(Sync.Scan); }) { IsBackground = true }; t.Start(); }
    public override void Calibrate() { note = ""; Sync.Calibrate(delegate(string say) { note = say; }); }
}

/// 假主机：两个音箱、两个 HomePod、三首歌，全在内存里
class FakeBox : Box {
    static readonly string[,] Songs = { { "Night \"Drive\"", "Nobody" }, { "海边\\的风", "没有人" }, { "Third <b>Song</b>", "Someone & Co" } };
    readonly Snap s = new Snap { PodVolume = 30, Offset = 250, Volume = 40, Media = new Now { App = "fake" } }; int song; public Action<string> Log = delegate { };
    public volatile NetSource Input;
    volatile MainMix mix;
    string Source() { NetSource n = Input; return n != null && n.Alive ? n.Name : ""; }

    public void Play(NetSource n) {
        lock (s) {
            if (!n.Alive) return;
            NetSource old = Input;
            Receivers.Source(n);
            Input = n;
            if (old != null) old.Close(Words.Format("被{0}顶掉了", "{0} took over", Words.Q(n.Name)), "replaced");
            s.Mute = false; Start(); BeginMix();
        }
    }

    void BeginMix(Dictionary<string, int> selected = null) {
        NetSource n = Input;
        if (s.Phase != "on" || (n != null && !n.Alive)) return;
        MainMix current = mix = MainMix.Simulated(n);
        Receivers.Start(n, current, s.Mute || s.Calibration == "running", selected);
        current.Simulate(n, delegate { return mix == current; }, delegate(MainMix m, long origin, long frame) {
            int latency; double offset;
            lock (s) { latency = s.Latency; offset = MainMix.Alignment(s.Offset, s.Rear); }
            m.Read(m, origin, frame, latency, offset);
        });
    }

    void PauseMix() { Receivers.Pause(mix, s.Mute || s.Calibration == "running"); }

    public FakeBox() { s.Outputs.Add(Make("out-1", "Desk Speakers", true)); s.Outputs.Add(Make("out-2", "电视 (HDMI)", false)); s.Pods.Add(Make("pod-1", "Living Room", true)); s.Pods.Add(Make("pod-2", "卧室", false)); }

    public override Snap Read() {
        lock (s) {
            if (Input != null && !Input.Alive) { Input = null; mix = null; s.Phase = "off"; s.Mute = false; s.Calibration = ""; }
            s.Media.Title = Songs[song, 0]; s.Media.Artist = Songs[song, 1]; Snap c = new Snap { Err = Err(), Level = s.Media.Playing && !s.Mute ? 0.4 + 0.2 * Math.Sin(Clock.Nanos() / 2e8) : 0, Round = s.Round, Phase = s.Phase, Message = s.Message, Trouble = s.Trouble, Ended = s.Ended, Played = s.Played, Calibration = s.Calibration, Source = Source(), PodVolume = s.PodVolume, Offset = s.Offset, OffsetAuto = s.OffsetAuto, Rear = s.Rear, Mute = s.Mute, Linked = s.Linked, Latency = s.Latency, Volume = s.Volume, Media = new Now { App = s.Media.App, Title = s.Media.Title, Artist = s.Media.Artist, Playing = s.Media.Playing } };
            c.UseSpeaker = s.UseSpeaker; c.UsePod = s.UsePod;
            if (!c.UseSpeaker || !c.UsePod) c.Err = double.NaN;
            foreach (Item i in s.Outputs) { c.Outputs.Add(Make(i.Raw, i.Name, i.On)); if (i.On) c.Speaker = i.Name; } foreach (Item i in s.Pods) { c.Pods.Add(Make(i.Raw, i.Name, i.On)); if (i.On) c.Pod = i.Name; } return c;
        }
    }
    void Set(string what, Action a) { Log("命令 " + what); lock (s) a(); }
    public override Fault Targets(bool speaker, bool pod) {
        lock (s) {
            if (s.Calibration == "running") return Remote.Calibrating();
            if (s.UseSpeaker == speaker && s.UsePod == pod) return null;
            s.UseSpeaker = speaker; s.UsePod = pod;
            if ((FailedOutput(s.Trouble) & ((speaker ? 0 : 1) | (pod ? 0 : 2))) != 0)
                s.Message = s.Trouble = s.Ended = "";
            if (s.Phase == "on") { onAt = Clock.Nanos(); BeginMix(); }
            return null;
        }
    }
    static void Choose(List<Item> l, string raw) { foreach (Item i in l) i.On = i.Raw == raw; }
    static double Ago(long t) { return (Clock.Nanos() - t) / 1e9; } long onAt; // 假的误差：开了 1.5 秒才有数，从 8 毫秒收到 0.2
    double Err() { double t = Ago(onAt) - 1.5; return s.Phase != "on" || t < 0 ? double.NaN : 0.2 + 8 * Math.Exp(-3 * t); }
    public override void On(Dictionary<string, int> selected = null) { if (Source() != "") throw new Exception(Words.Format("正在放{0}的声音，先停掉它", "It is playing the sound of {0}, stop that first", Words.Q(Source()))); Set("on", delegate {
            if (s.Phase == "connecting") return;
            if (Input != null && !Input.Alive) { Input = null; mix = null; }
            Start();
            if (mix == null) { Receivers.Source(null); BeginMix(selected); }
        }); }
    void Start() { if (s.Phase != "on") onAt = Clock.Nanos(); s.Phase = "on"; s.Message = s.Trouble = s.Ended = s.Calibration = ""; s.Played = true; s.Round++; }
    public override void Again() { Set("again", delegate { Start(); BeginMix(); }); }
    public override void Off() {
        Set("off", delegate {
            NetSource old = Input;
            Input = null; mix = null;
            s.Phase = "off"; s.Message = s.Trouble = s.Ended = s.Calibration = ""; s.Round++;
            Receivers.Source(null, old == null);
            if (old != null) old.Close(Words.W("电脑上关掉了", "Turned off on the computer"));
        });
    }
    public override void Calibrate() { NetSource src = Input; if (s.Phase != "on") throw new Exception(Words.W("先打开再校准", "Start playing together first")); Set("calibrate", delegate { s.Message = Words.W("正在校准，会响几声…", "Aligning, there will be a few sounds\u2026"); s.Calibration = "running"; PauseMix(); }); new Thread(delegate() { Thread.Sleep(1500); lock (s) { if (src != Input || s.Calibration != "running") return; s.Message = Words.W("校准好了：刚才差 3 毫秒，已经对齐", "Aligned. It was 3 ms off"); s.Calibration = "done"; s.OffsetAuto = s.Offset = 253; PauseMix(); } }) { IsBackground = true }.Start(); }
    public override void PodVolume(double v) { Set("podvol " + v, delegate { s.PodVolume = v; }); }
    public override void Offset(double v) { Set("offset " + v, delegate { s.Offset = v; }); }
    public override void Rear(bool v) { Set("rear " + (v ? 1 : 0), delegate { s.Rear = v; }); }
    public override void Link(bool v) { Set("link " + (v ? 1 : 0), delegate { s.Linked = v; }); }
    public override void Latency(int v) { Set("latency " + v, delegate { if (s.Latency != v) { s.Latency = v; BeginMix(); } }); }
    public override void Volume(int v) { Set("speaker " + v, delegate { if (v > s.Volume) s.Mute = false; s.Volume = v; PauseMix(); }); }
    public override void Mute(bool v) { Set("mute " + (v ? 1 : 0), delegate { s.Mute = v; PauseMix(); }); }
    public override void Press(string w) { Set(w, delegate { if (w == "next") song = (song + 1) % 3; else if (w == "prev") song = (song + 2) % 3; else s.Media.Playing = w == "play" || (w == "toggle" && !s.Media.Playing); }); }
    public override void Output(string raw) { Set("output " + raw, delegate { Choose(s.Outputs, raw); }); }
    public override void Pod(string raw) { Set("pod " + raw, delegate { Choose(s.Pods, raw); }); }
    public override void Scan() { Set("scan", delegate { }); }
    /// 测试用：摆成某个样子。played：两边一起响过没有；ended：跟着停掉的是谁的声音
    public void Pose(string phase, string trouble, string message, bool played = true, string ended = "") { lock (s) { if (phase == "on" && s.Phase != "on") onAt = Clock.Nanos(); s.Phase = phase; s.Trouble = trouble; s.Message = message; s.Played = played; s.Ended = ended; s.Round++; } }
}
