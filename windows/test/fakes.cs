// 测开关、重连、换声卡用：声卡、引擎、HomePod、播放器是假的，Sync / Box / Hub / Web / Gate / Store 全是原文。从标准输入收指令，见 test_sync.py。
// 每动一下都算一遍「这时候听得见什么」，变了就印一行「听见 …」，好查静着音有没有突然响、关了以后有没有没声。
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Threading;

// 多音箱测试只观察发出的帧和起点，不创建网络或声卡。
sealed class AirPlaySender {
    public static int Opened, Closed, Sent, Volume;
    public static long First;
    public static volatile bool Fail;
    public Action<string> Dead;
    public AirPlaySender(string host, int port, int latency) { }
    public void Connect() { Interlocked.Increment(ref Opened); if (Fail) throw new Exception("offline"); }
    public void CancelConnect() { }
    public void Begin(long origin, double volume) { Interlocked.Exchange(ref First, origin); SetVolume(volume); }
    public void SetVolume(double volume) { Interlocked.Exchange(ref Volume, (int)volume); }
    public void SendFrames(short[] pcm) { Interlocked.Increment(ref Sent); }
    public void Close() { Interlocked.Increment(ref Closed); }
}

static class Finder {
    public class Found { public string Name, Host, Model; public int Port; }
    public static readonly List<Found> Air = new List<Found>();
    public static List<Found> Scan(int ms) { Thread.Sleep(100); lock (Air) return new List<Found>(Air); } public static void Remember(Found f) { }
}
static class Desk { public static bool Detached() { return false; } public static bool Ready() { return true; } }
static class Media { public static Now Read() { return new Now { App = "x", Title = "t", Playing = true }; } public static void Press(string w) { Console.WriteLine("按了 " + w); } }
class AudioException : Exception { public AudioException(string s) : base(s) { } }
class Snag : Exception { public readonly string Code; public Snag(string code, string why) : base(why) { Code = code; } public static string Of(Exception e) { Snag s = e as Snag; return s != null ? s.Code : e is AudioException ? "speaker_lost" : "other"; } }

class Endpoint {
    public bool Background { get { return false; } }
    public static Endpoint Speaker(string id) { return id == "" ? Default(0) : ById(id); }
    public static List<Endpoint> Speakers() { return All(0); }
    public string Id, Name; public bool Plugged = true; public float Vol = 0.3f; public int Muted; public static int Ms = 1;
    public static readonly List<Endpoint> Devs = new List<Endpoint>(); static Endpoint def; public static volatile bool Rdp; static readonly Endpoint far = new Endpoint { Id = "rdp", Name = "远程音频" };
    public bool Active { get { Touch(); return Plugged; } }
    static void Touch() { if (Ms > 0) Thread.Sleep(Ms); }
    public static List<Endpoint> All(int flow) { Touch(); if (Rdp) return new List<Endpoint> { far }; lock (Devs) return Devs.FindAll(delegate(Endpoint e) { return e.Plugged; }); }
    public static Endpoint Default(int flow) { Touch(); return flow == 1 ? new Endpoint { Id = "mic", Name = "麦克风" } : Rdp ? far : def; }
    // 拔掉的设备按编号也找得到，只是不能用：跟真 Windows 一样。远程桌面里看不见这台电脑自己的
    public static Endpoint ById(string id) { Touch(); if (Rdp) return id == "rdp" ? far : null; lock (Devs) return Devs.Find(delegate(Endpoint e) { return e.Id == id; }); }
    public void MakeDefault() { Touch(); if (!Plugged || (Rdp && this != far)) throw new AudioException("换默认声卡 0x80070490"); def = this; Console.WriteLine("默认声卡 = " + Name); World.Hear(); }
    public void ReadVolume(out float v, out int m) { Touch(); if (!Plugged) throw new AudioException("读音量 0x88890004"); v = Vol; m = Muted; }
    public void WriteVolume(float v, int m) { Touch(); if (!Plugged) throw new AudioException("写音量 0x88890004"); Vol = v; Muted = m; World.Hear(); }
    public static Endpoint Def { get { return def; } }
    /// 拔掉一个。拔的是默认的，Windows 自己换到下一个，可能正好换到虚拟的上
    public static void Unplug(string id, string next) { lock (Devs) { Endpoint e = Devs.Find(delegate(Endpoint x) { return x.Id == id; }); e.Plugged = false; if (def == e) def = Devs.Find(delegate(Endpoint x) { return x.Id == next; }); } World.Hear(); }
    public static void Force(Endpoint e) { def = e; }
}

class Engine {
    public long InputGaps, InputPadFrames;
    public volatile InputGap LastInputGap;
    public volatile bool Rear, Quiet; public double OffsetMs, PodVolume, CaptureLagMs; public double Error { get { return Run && Spk != null && HasPod ? 0.2 : double.NaN; } } public int Latency, LostAsked; public long Jumps; public volatile float Level; public string SpeakerName = ""; public Action<string> Log; public Action<string, string> Stopped;
    public static int StartMs = 150, StopMs = 20; public static volatile bool PodDown; public static volatile Engine Last; public static int Alive, Starts; public volatile bool Run; public Endpoint Spk, Virt; public readonly NetSource Src; int once;
    public Engine(NetSource s) { Src = s; }
    public bool HasPod { get { return pod != null; } }
    string pod;
    volatile bool cancelled;
    public void CancelStart() { cancelled = true; }
    public void Start(Endpoint v, Endpoint s, string host, int port) {
        Spk = s; Virt = v; SpeakerName = s == null ? "" : s.Name; pod = host;
        Console.WriteLine("准备输出 speaker=" + (Spk == null ? 0 : 1) + " pod=" + (HasPod ? 1 : 0));
        int delay = StartMs;
        Interlocked.Increment(ref Starts);
        for (int i = 0; i < delay && !cancelled; i += 10) Thread.Sleep(Math.Min(delay - i, 10));
        if (cancelled) return;
        if (HasPod && PodDown) throw new Snag("homepod_lost", "连不上 HomePod");
        if (s != null && !s.Plugged) throw new AudioException("音箱不可用");
    }
    public void Activate() {
        if (cancelled) throw new OperationCanceledException();
        Run = true; Last = this; Interlocked.Increment(ref Alive);
        Console.WriteLine("引擎开 来源=" + (Src == null ? "电脑" : Src.Name) + " 音箱=" + (Spk == null ? "-" : Spk.Name) + " HomePod=" + (pod ?? "-"));
        World.Hear();
        MainMix.Simulated(Src).Simulate(Src, delegate { return Run; }, delegate(MainMix mix, long origin, long frame) {
            mix.Read(Quiet ? null : this, origin, frame, Latency, MainMix.Alignment(OffsetMs, Rear));
            CaptureLagMs = mix.LagMs;
            Interlocked.Exchange(ref InputGaps, mix.InputGaps);
            Interlocked.Exchange(ref InputPadFrames, mix.InputPadFrames);
            LastInputGap = mix.LastInputGap;
            if (Src != null) Level = Src.Level;
        });
    }
    public void Stop() { bool was = Run; Run = false; Receivers.Stop(this); World.Hear(); Thread.Sleep(StopMs); if (was) { Interlocked.Decrement(ref Alive); Console.WriteLine("引擎停"); } }
    public void Die(string code, string why) { if (!Run || Interlocked.Exchange(ref once, 1) != 0) return; Stop(); Stopped(code, why); }
    public void SetPodVolume(double v) { PodVolume = v; World.Hear(); }
    public void SetQuiet(bool v) { Quiet = v; World.Hear(); }
    public double Calibrate(Endpoint mic) { for (int i = 0; i < 60; i++) { Thread.Sleep(10); if (!Run) throw new Exception("校准到一半停了"); } OffsetMs += 7; return 7; }
}

static class World {
    static string last = ""; static readonly object lk = new object();
    /// 电脑自己的歌一直在放；手机的歌连着就在放。算出现在从哪儿出声
    public static void Hear() {
        lock (lk) {
            Endpoint d = Endpoint.Def; Engine e = Engine.Last; bool on = e != null && e.Run; List<string> o = new List<string>();
            if (d != null && d.Id != "steam" && d.Muted == 0 && d.Plugged) o.Add("电脑的歌从" + d.Name); // 直接出
            if (on && !e.Quiet) { bool own = e.Src == null; if (!own || (d != null && d.Id == "steam" && d.Muted == 0)) { string w = own ? "电脑的歌" : e.Src.Name + "的歌"; if (e.Spk != null && e.Spk.Plugged && e.Spk.Muted == 0) o.Add(w + "从" + e.Spk.Name); if (e.HasPod && e.PodVolume > 0) o.Add(w + "从HomePod"); } }
            string s = o.Count == 0 ? "没声" : string.Join("、", o.ToArray()); if (s != last) { last = s; Console.WriteLine("听见 " + s); }
        }
    }

    /// faces：把主机可能的样子摆出几千种，每种照 Face.cs 算一遍，连状态一起印出来，网页拿自己算的去对（page/page.js 的 same）。头两行是两种话里不带参数的词
    static void Faces() {
        Func<IEnumerable<string>, string> list = delegate(IEnumerable<string> l) { List<string> q = new List<string>(); foreach (string s in l) q.Add(Remote.Q(s)); return "[" + string.Join(",", q.ToArray()) + "]"; }; Func<double, string> num = delegate(double v) { return double.IsNaN(v) ? "null" : v.ToString("0.###", System.Globalization.CultureInfo.InvariantCulture); }; Func<bool, string> yes = delegate(bool b) { return b ? "true" : "false"; };
        foreach (bool zh in new[] { true, false }) { Words.Zh = zh; List<string> o = new List<string>(); foreach (System.Reflection.PropertyInfo p in typeof(Words).GetProperties()) { object v = p.GetValue(null, null); if (v is string || v is string[]) o.Add(Remote.Q(p.Name) + ":" + (v is string ? Remote.Q((string)v) : list((string[])v))); } Console.WriteLine("{\"lang\":\"" + Words.Tongue + "\",\"words\":{" + string.Join(",", o.ToArray()) + "}}"); }
        string[] codes = { "homepod_missing", "homepod_lost", "homepod_refused", "speaker_missing", "speaker_lost", "no_capture", "signed_out", "late", "other", "没听过的" }; double[] errs = { double.NaN, 0.2, -0.3, 0.49, 0.7, 12.34 }; Random r = new Random(7);
        for (int i = 0; i < 6000; i++) {
            Words.Zh = i % 2 == 0; bool bad = i % 3 != 0; Func<int, bool> one = delegate(int of) { return r.Next(of) == 0; };
            Snap s = new Snap { Phase = bad ? one(2) ? "off" : "connecting" : new[] { "off", "connecting", "on", "on", "on" }[r.Next(5)], Trouble = bad ? codes[i / 3 % codes.Length] : "", Message = one(2) ? "说明" : "", Played = one(2), Source = one(2) ? "小林的手机" : "", Volume = one(6) ? -1 : 40, Mute = one(4), PodVolume = 30, Offset = 250, Level = one(3) ? 0 : 0.4, Media = one(5) ? null : new Now { App = "x", Title = one(3) ? "" : "两道波", Artist = one(3) ? "" : "演示乐团", Playing = one(2) } };
            s.UseSpeaker = one(2); s.UsePod = one(2);
            if (s.Phase == "off" && bad && one(2)) { s.Ended = "a|b{0}"; s.Source = ""; } if (s.Phase == "on" && s.UseSpeaker && s.UsePod) s.Err = errs[r.Next(errs.Length)]; int pods = r.Next(4); if (pods < 2) s.Pods.Add(Box.Make("a", "客厅", pods == 0)); if (pods == 0) s.Pods.Add(Box.Make("b", "卧室", false)); s.Pod = pods == 3 ? "" : "客厅"; if (pods == 1) s.Pods[0].Name = "卧室"; if (!one(4)) s.Outputs.Add(Box.Make("o", "USB", true));
            Told t = new Told { Locked = one(2), Bad = one(2) ? 3 : 11, Loose = new[] { 0, 2.9, 3.1, 16 }[r.Next(4)], Hush = one(2) ? 0 : 6, Last = one(2) ? double.NaN : 0.4 }; t.Done = t.Locked && one(2); Face f = Face.Of(s, t); Func<Act, string> act = delegate(Act a) { return a == Act.None ? "" : a == Act.Fine ? "ok" : a.ToString().ToLowerInvariant(); };
            Console.WriteLine("{\"s\":" + Remote.State(s) + ",\"t\":{\"locked\":" + yes(t.Locked) + ",\"done\":" + yes(t.Done) + ",\"bad\":" + num(t.Bad * 1000) + ",\"loose\":" + num(t.Loose * 1000) + ",\"hush\":" + num(t.Hush * 1000) + ",\"last\":" + num(t.Last) + "},\"f\":{\"main\":" + yes(f.Main) + ",\"disc\":\"" + f.Disc.ToString().ToLowerInvariant() + "\",\"title\":" + Remote.Q(f.Title) + ",\"note\":" + list(f.Note) + ",\"go\":\"" + (f.Main ? act(f.Go) : "") + "\",\"first\":\"" + act(f.First) + "\",\"second\":\"" + act(f.Second) + "\",\"quiet\":" + yes(f.Quiet) + ",\"pickPod\":" + yes(f.PickPod) + ",\"spare\":" + (f.Spare == null ? "null" : Remote.Q(f.Spare.Id)) + ",\"pc\":\"" + f.Pc.ToString().ToLowerInvariant() + "\",\"pod\":\"" + f.Pod.ToString().ToLowerInvariant() + "\",\"podName\":" + Remote.Q(f.PodName) + ",\"podNote\":" + Remote.Q(f.PodNote) + ",\"song\":" + Remote.Q(f.Song) + ",\"artist\":" + Remote.Q(f.Artist) + ",\"playing\":" + yes(f.Playing) + "}}");
        }
    }

    static Endpoint Dev(string id, string name) { Endpoint e = new Endpoint { Id = id, Name = name }; Endpoint.Devs.Add(e); return e; }
    static void Bg(ThreadStart f) { new Thread(f) { IsBackground = true }.Start(); }
    static void Main(string[] a) {
        System.Text.Encoding u = new System.Text.UTF8Encoding(false); Console.SetOut(System.IO.TextWriter.Synchronized(new System.IO.StreamWriter(Console.OpenStandardOutput(), u) { AutoFlush = true })); System.IO.StreamReader said = new System.IO.StreamReader(Console.OpenStandardInput(), u);
        if (a.Length > 0 && (a[0] == "buffer" || a[0] == "queue" || a[0] == "source-stop")) {
            try {
                if (a[0] == "buffer") NetworkBufferTest.Run();
                else if (a[0] == "queue") ReceiverQueueTest.Run();
                else SourceStopTest.Run();
            }
            catch (Exception e) { Console.WriteLine("FAIL " + e.Message); Environment.ExitCode = 1; }
            return;
        }
        if (a.Length == 1 && a[0] == "panel-room") {
            // Keep the native protocol and browser on a single private loopback port.
            Store.UseTestProfile();
            Remote.Box = new RealBox();
            if (Sync.SetTargets(false, false) != null) throw new Exception("test outputs");
            var here = System.Net.IPAddress.Loopback;
            int port = Hub.Listen(here, 0, delegate(NetSource n) { Work.Post(delegate { Sync.Play(n); }); });
            System.Net.Sockets.SocketError error;
            if (Web.TryPrimary(here, port, out error) || !Web.Sharing) throw new Exception("shared listener");
            Console.WriteLine("端口 " + port + " " + port);
            Engine.StartMs = 10;
            string scan;
            while ((scan = said.ReadLine()) != null) {
                var devices = new List<Finder.Found>();
                if (scan == "wireless") devices.Add(new Finder.Found {
                    Name = "Extra", Host = "test", Port = 7000, Model = "AudioAccessory" });
                else if (scan != "empty") throw new Exception("test input");
                Receivers.Discover(devices, null);
            }
            return;
        }
        if (a.Length == 1 && (a[0] == "sync-room" || a[0] == "mixed-room" || a[0] == "trim-room" ||
                a[0] == "all-room" || a[0] == "remove-room" || a[0] == "replace-room")) {
            Store.UseTestProfile();
            Environment.ExitCode = SourceRoom.Run(new RealBox(), delegate(NetSource n) {
                if (!Work.Do(delegate { Sync.Play(n); }, 3000)) throw new TimeoutException();
            }, a[0]);
            return;
        }
        // Clear saved device IDs in this test process before selecting fake endpoints.
        Store.UseTestProfile(); Words.Use("zh"); if (a.Length > 0 && a[0] == "faces") { Faces(); return; } Endpoint usb = Dev("usb", "USB"), hdmi = Dev("hdmi", "HDMI"); Dev("steam", "扬声器 (Steam Streaming Speakers)"); Dev("steammic", "扬声器 (Steam Streaming Microphone)"); Endpoint.Force(usb); foreach (string p in new[] { "客厅", "卧室" }) Finder.Air.Add(new Finder.Found { Name = p, Host = p, Port = 7000 });
        Remote.Box = new RealBox(); Sync.Watch(); int hub = Hub.Listen(0, delegate(NetSource n) { Work.Post(delegate { Sync.Play(n); }); }), web = Web.Listen(0); Console.WriteLine("端口 " + hub + " " + web); Hear(); string l;
        Receivers.Bus held = null;
        while ((l = said.ReadLine()) != null) {
            string[] w = l.Split(' '); Engine x = Engine.Last;
            if (w[0] == "dump") Console.WriteLine("看 " + w[1] + " phase=" + Sync.Phase + " msg=[" + Sync.Message + "] source=[" + Sync.Source + "] quiet=" + Sync.Quiet + " 引擎=" + Engine.Alive + " 默认=" + (Endpoint.Def == null ? "-" : Endpoint.Def.Id) + " usb静音=" + usb.Muted + " hdmi静音=" + hdmi.Muted + " restore=[" + Store.Get("restore", "") + "] 校准=" + Sync.Calibrating + " 短码=[" + Sync.Trouble + "] 响过=" + Sync.Played + " 停了谁=[" + Sync.Ended + "]");
            else if (w[0] == "local") {
                // 模拟窗口在 Work 上选择。只读测试进程的标准输入。
                string cmd = string.Join(" ", w, 2, w.Length - 2);
                Fault f = null;
                bool ok = Work.Do(delegate { f = Receivers.Local(cmd); }, 3000);
                Console.WriteLine("local " + w[1] + " " + (!ok ? "timeout" : f == null ? "ok" : f.Code));
            }
            else if (w[0] == "snapshot") {
                List<Receivers.Entry> copy = Receivers.Snapshot();
                if (copy.Count > 0) {
                    copy[0].On = false; copy[0].Volume = -1; copy[0].Id = ""; copy[0].Name = "";
                    Receivers.Entry first = Receivers.Snapshot()[0];
                    Console.WriteLine("snapshot " + copy.Count + " " + first.On + " " + first.Volume + " " + (first.Id.Length > 0 && first.Name.Length > 0));
                }
            }
            else if (w[0] == "hold") { held = Receivers.For(x); Console.WriteLine("held " + (held != null)); }
            else if (w[0] == "late" && held != null) {
                // 假设旧发送线程拿到了快照，直到下一轮才发出这一包、才通知停止。
                held.Send(0, Clock.Nanos() / 1000 + 500000, new short[MainMix.Frames * 2], Clock.Nanos());
                Receivers.Stop(held.Owner);
                Console.WriteLine("late " + (Receivers.For(held.Owner) == null && Receivers.For(x) != null));
            }
            else if (w[0] == "unplug") { Endpoint.Unplug(w[1], w[2]); if (x != null && x.Spk != null && x.Spk.Id == w[1]) Bg(delegate { x.Die("speaker_lost", "音箱 0x88890004"); }); }
            else if (w[0] == "plug") Endpoint.Devs.Find(delegate(Endpoint e) { return e.Id == w[1]; }).Plugged = true;
            else if (w[0] == "rdp") { Endpoint.Rdp = w[1] == "1"; if (Endpoint.Rdp && x != null && (x.Src == null || x.Spk != null)) Bg(delegate { x.Die("speaker_lost", "截声音 0x88890004"); }); Console.WriteLine("远程桌面 " + w[1]); }
            else if (w[0] == "pod") { Engine.PodDown = w[1] == "down"; if (Engine.PodDown && x != null && x.HasPod) Bg(delegate { x.Die("homepod_lost", "HomePod 断了"); }); }
            else if (w[0] == "key") { Endpoint d = Endpoint.Def; d.WriteVolume(d.Vol, w[1] == "mute" ? 1 : 0); } // 键盘上的静音键：动的是默认声卡
            else if (w[0] == "set") { int v = int.Parse(w[2]); if (w[1] == "stop") Engine.StopMs = v; if (w[1] == "start") Engine.StartMs = v; if (w[1] == "com") Endpoint.Ms = v; if (w[1] == "patience") Sync.Patience = v; }
            else if (w[0] == "air") lock (Finder.Air) { Finder.Air.Clear(); for (int i = 1; i < w.Length; i++) Finder.Air.Add(new Finder.Found { Name = w[i], Host = w[i], Port = 7000 }); }
            else if (w[0] == "restart") { Bg(delegate { Sync.Repair(); Console.WriteLine("重开程序后的补救做完了"); }); }
            else if (w[0] == "exit") {
                // 与窗口退出一样在 Work 上正常停机，检查还原后才结束假进程。
                bool ok = Work.Do(delegate { Sync.TurnOff(""); }, 4000);
                Console.WriteLine("退出还原 " + (ok && Endpoint.Def == usb && Store.Get("restore", "") == "" && usb.Muted == 0));
                return;
            }
        }
    }
}
