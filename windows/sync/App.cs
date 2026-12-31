// 同响 ZoscSync 电脑版：托盘小程序。电脑音箱 + HomePod 同步出声。手机、网页、命令行都能遥控它，见 Box.cs
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Globalization;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;

static class Program {
    [DllImport("winmm.dll")] static extern int timeBeginPeriod(int ms);
    [DllImport("user32.dll")] static extern bool AllowSetForegroundWindow(int process);

    [STAThread] static int Main(string[] a) {
        if (a.Length == 1 && a[0] == "speaker-host") {
            try { return SpeakerPipe.Host(); }
            catch (Exception) { return 2; }
        }
        if (a.Length == 1 && a[0] == "receiver-check") return GuestPlayback.Check();
        if (a.Length == 1 && a[0] == "alignment-check") return Engine.CheckAlignment();
        if (a.Length == 3 && a[0] == "receiver-interop") return GuestPlayback.Interop(a[1], a[2]);
        if (a.Length == 1 && a[0] == "speaker-check") return SpeakerPipe.Check();
        if (a.Length == 1 && a[0] == "speaker-info") return SpeakerPipe.Probe();
        if (a.Length > 0 && a[0] == "selftest") return a.Length > 1 && a[1] == "outputs" ? ReceiverTest() : SelfTest();
        if (a.Length > 2 && a[0] == "engine") { int code = 1; Thread q = new Thread(delegate() { try { code = EngineTest(int.Parse(a[1]), double.Parse(a[2], CultureInfo.InvariantCulture), a.Length > 3); } catch (Exception e) { Console.WriteLine("FAIL " + e.Message + e.StackTrace); } }); q.SetApartmentState(ApartmentState.MTA); q.Start(); q.Join(); return code; }
        if (a.Length > 0 && a[0] == "capture") { int code = 1; Thread q = new Thread(delegate() { try { code = CaptureTest(); } catch (Exception e) { Console.WriteLine("FAIL " + e.Message); } }); q.SetApartmentState(ApartmentState.MTA); q.Start(); q.Join(); return code; }
        if (a.Length > 1 && a[0] == "hub") return HubTest(a);
        if (a.Length > 1 && a[0] == "paint") { Utf8(); Pane.Sharp(); Application.EnableVisualStyles(); return Window.Portraits(a[1], a.Length > 2 ? float.Parse(a[2], CultureInfo.InvariantCulture) : 1); }
        if (a.Length > 0 && a[0] == "hands") { Utf8(); return Window.Hands(); } // 测试：窗口里的按钮按一遍
        if (a.Length > 1 && a[0] == "qr") { for (int i = 1; i < a.Length; i++) { bool[,] q = Qr.Encode(a[i]); int n = q.GetLength(0); StringBuilder b = new StringBuilder(); for (int y = 0; y < n; y++) for (int x = 0; x < n; x++) b.Append(q[y, x] ? '1' : '0'); Console.WriteLine(b); } return 0; } // 测试：把二维码印成 0 和 1
        if (a.Length > 0 && a[0] == "state") { Store.Keep = false; Utf8(); Thread q = new Thread(delegate() { Remote.Box = new RealBox(); Remote.State(); Thread.Sleep(1500); Console.WriteLine(Remote.State()); }); q.SetApartmentState(ApartmentState.MTA); q.Start(); q.Join(); return 0; } // 只看不动：现在的音箱、音量、正在放什么
        if (a.Length > 4 && a[0] == "send") return Send(a[1], int.Parse(a[2]), int.Parse(a[3]), double.Parse(a[4], CultureInfo.InvariantCulture));
        bool first, show = a.Length > 0 && a[0] == "show"; Mutex m = new Mutex(true, "OscSyncApp", out first); EventWaitHandle again = new EventWaitHandle(false, EventResetMode.AutoReset, "OscSyncShow");
        if (!first) { if (show) { AllowSetForegroundWindow(-1); again.Set(); } return 0; } // 刚被点开的是这一份，能露到最前面的也只有它：把这个资格让给已经在跑的那份，不然窗口会压在别人后面
        timeBeginPeriod(1); System.Diagnostics.Process.GetCurrentProcess().PriorityClass = System.Diagnostics.ProcessPriorityClass.AboveNormal; System.Runtime.GCSettings.LatencyMode = System.Runtime.GCLatencyMode.SustainedLowLatency; Pane.Sharp();
        AppDomain.CurrentDomain.UnhandledException += delegate(object s, UnhandledExceptionEventArgs e) { Store.Log("崩了：" + e.ExceptionObject); };
        Window.Speak(); Thread r = new Thread(Sync.Repair); r.SetApartmentState(ApartmentState.MTA); r.Start(); r.Join(3000); Sync.Watch();
        // 老版本已用过音箱，但还没有 seen 标志。升级后的登录启动保持在托盘，显式打开仍照常显示。
        if (Store.Get("seen", "") == "") { if (Store.Get("speaker", "") == "") show = true; Store.Set("seen", 1); }
        Sync.BeforeStart = GuestPlayback.Leave;
        Remote.Box = new RealBox(); Application.EnableVisualStyles(); Window win = new Window(false) { ShowAtStart = show }; Gate.Ask = win.Ask; Open(win); win.OpenOn(again); Application.Run(win); GC.KeepAlive(m); return 0;
    }

    /// 两个口子：手机、Mac 走 Hub；网页走 Web。被别的程序占着就说清楚是哪个，隔十秒再试，空出来了就不说了
    static void Open(Window w) {
        bool hub = false, web = false; string was = ""; Func<bool> go = delegate {
            string why = ""; if (!hub) try { Hub.Listen(Hub.Port, delegate(NetSource n) { Work.Post(delegate { Sync.Play(n); }); }); hub = true; Beacon.Start(Environment.MachineName, Hub.Port, Store.Log); } catch (SocketException e) { why = "8791 " + e.Message; }
            SocketError error;
            if (!web) {
                web = Web.TryPrimary(IPAddress.Any, Web.Port, out error);
                if (!web) why += " 8788 " + error + (Web.Sharing ? "，网页遥控共用应用端口" : "");
            }
            if (why != was) Store.Log(why == "" ? "端口打开了" : "端口打不开：" + why);
            was = why;
            bool a = !hub, b = !Web.Open;
            w.Warn(a || b ? (Func<string>)delegate { return Words.Ports(a, b); } : null);
            return hub && web;
        };
        if (!go()) new Thread(delegate() { do Thread.Sleep(10000); while (!go()); }) { IsBackground = true }.Start();
    }

    static byte[] H(string s) { s = s.Replace(" ", ""); byte[] b = new byte[s.Length / 2]; for (int i = 0; i < b.Length; i++) b[i] = Convert.ToByte(s.Substring(i * 2, 2), 16); return b; }

    /// capture：只试截声音，不连 HomePod、不出声。往虚拟声卡放 1kHz，看音量旋到 100% / 10% 时截到多响
    static int CaptureTest() {
        Console.WriteLine("悬空 " + Desk.Detached() + "，接回来 " + Desk.Ready()); Endpoint virt = null; foreach (Endpoint x in Endpoint.All(0)) { Console.WriteLine("声卡 " + x.Name); if (x.Name.IndexOf("Steam Streaming Speakers", StringComparison.OrdinalIgnoreCase) >= 0) virt = x; }
        if (virt == null) return 1; float v0; int m0; virt.ReadVolume(out v0, out m0); float[] got = new float[2];
        for (int round = 0; round < 2; round++) {
            virt.WriteVolume(round == 0 ? 1 : 0.1f, 0); Stream2 s = new Stream2(virt, 0, 1000000), c = new Stream2(virt, 0x20000, 2000000); IAudioRenderClient r = s.Service<IAudioRenderClient>(); IAudioCaptureClient k = c.Service<IAudioCaptureClient>(); s.Client.Start(); c.Client.Start(); long n = 0, end = Clock.Nanos() + 1500000000L; float[] d = new float[s.Buffer * s.Channels];
            while (Clock.Nanos() < end) {
                int pad; s.Client.GetCurrentPadding(out pad); int q = s.Buffer - pad; IntPtr p; if (q > 0 && r.GetBuffer(q, out p) == 0) { for (int i = 0; i < q; i++, n++) for (int h = 0; h < s.Channels; h++) d[i * s.Channels + h] = (float)(0.2 * Math.Sin(2 * Math.PI * 1000 * n / s.Rate)); s.Write(p, d, q); r.ReleaseBuffer(q, 0); }
                int nx; k.GetNextPacketSize(out nx); while (nx > 0) { int fr, fl; long a, b; k.GetBuffer(out p, out fr, out fl, out a, out b); float[] x = c.Read(p, fr, (fl & 2) != 0); for (int i = 0; i < fr * c.Channels; i++) got[round] = Math.Max(got[round], Math.Abs(x[i])); k.ReleaseBuffer(fr); k.GetNextPacketSize(out nx); }
                Thread.Sleep(5);
            }
            s.Client.Stop(); c.Client.Stop(); Console.WriteLine("虚拟声卡音量 " + (round == 0 ? 100 : 10) + "% 时截到 " + got[round].ToString("0.000") + "（放的是 0.200）");
        }
        virt.WriteVolume(v0, m0); Console.WriteLine(got[0] > 0.15 ? "OK" : "FAIL"); return got[0] > 0.15 ? 0 : 1;
    }

    /// engine <秒数> <结束时把 HomePod 音量放回多少> [net]：不出声地把整套走一遍。往虚拟声卡放 1kHz，HomePod 音量 0，电脑音箱增益 0；加 net 就改成模拟手机传来
    static int EngineTest(int seconds, double podBack, bool far) {
        Endpoint virt = null, spk = Endpoint.Default(0); foreach (Endpoint x in Endpoint.All(0)) if (x.Name.IndexOf("Steam Streaming Speakers", StringComparison.OrdinalIgnoreCase) >= 0) virt = x;
        Console.WriteLine("虚拟声卡 " + (virt == null ? "没有" : virt.Name) + "；音箱 " + spk.Name); Sync.Scan(); foreach (Finder.Found f in Sync.Pods) Console.WriteLine("音箱 " + f.Name + " " + f.Model); if (Sync.Pods.Count == 0 || virt == null) return 1;
        float v0; int m0; virt.ReadVolume(out v0, out m0); Console.WriteLine("虚拟声卡原来音量 " + v0 + " 静音 " + m0); virt.WriteVolume(1, 0);
        bool run = true; Thread gen; NetSource src = null;
        if (far) {
            TcpListener l = new TcpListener(IPAddress.Loopback, 0); l.Start(); TcpClient me = new TcpClient(); me.Connect(IPAddress.Loopback, ((IPEndPoint)l.LocalEndpoint).Port); Remote.Box = new FakeBox(); byte[] hi = Encoding.ASCII.GetBytes("OSCSYNC 1 48000 test\n"); me.GetStream().Write(hi, 0, hi.Length); src = NetSource.Greet(l.AcceptTcpClient());
            new Thread(delegate() { src.Pump(); }) { IsBackground = true }.Start();
            gen = new Thread(delegate() { long n = 0, t0 = Clock.Nanos(); Random rnd = new Random(1); while (run) { byte[] p = new byte[5 + 1920]; p[0] = 1; BitConverter.GetBytes(1920).CopyTo(p, 1); for (int i = 0; i < 480; i++, n++) { short v = (short)(6000 * Math.Sin(2 * Math.PI * 1000 * n / 48000.0)); BitConverter.GetBytes(v).CopyTo(p, 5 + i * 4); BitConverter.GetBytes(v).CopyTo(p, 7 + i * 4); } me.GetStream().Write(p, 0, p.Length); long w = (t0 + n * 1000000000L / 48000 - Clock.Nanos()) / 1000000 + rnd.Next(0, 60); if (w > 0) Thread.Sleep((int)w); } });
        } else gen = new Thread(delegate() {
            Stream2 s = new Stream2(virt, 0, 1000000); IAudioRenderClient r = s.Service<IAudioRenderClient>(); s.Client.Start(); long n = 0; float[] d = new float[s.Buffer * s.Channels];
            while (run) { int pad; s.Client.GetCurrentPadding(out pad); int k = s.Buffer - pad; IntPtr p; if (k > 0 && r.GetBuffer(k, out p) == 0) { for (int i = 0; i < k; i++, n++) for (int c = 0; c < s.Channels; c++) d[i * s.Channels + c] = c < 2 ? (float)(0.2 * Math.Sin(2 * Math.PI * 1000 * n / s.Rate)) : 0; s.Write(p, d, k); r.ReleaseBuffer(k, 0); } Thread.Sleep(10); }
            s.Client.Stop();
        });
        gen.IsBackground = true; gen.Start(); string dead = null;
        Engine e = new Engine(src) { PodVolume = 0, SpeakerGain = 0, Log = Console.WriteLine, Stopped = delegate(string c, string w) { dead = w; } };
        try { e.Start(virt, spk, Sync.Pods[0].Host, Sync.Pods[0].Port); e.Activate(); }
        catch (Exception x) { run = false; e.Stop(); virt.WriteVolume(v0, m0); Console.WriteLine("FAIL " + x); return 1; }
        for (int i = 0; i < seconds && dead == null; i++) { if (i == seconds / 2) { virt.WriteVolume(0.1f, 0); Console.WriteLine("虚拟声卡音量改成 10%"); } Thread.Sleep(1000); Console.WriteLine("进来 " + e.Level.ToString("0.000") + "  音箱侧 " + e.SpeakerPeak.ToString("0.000") + "  误差 " + e.SyncErrorMs.ToString("0.000") + "ms  攒着 " + e.CaptureLagMs.ToString("0") + "ms  跳 " + e.Jumps + "  重发 " + e.LostAsked); e.SpeakerPeak = 0; }
        run = false; virt.WriteVolume(v0, m0); e.SetPodVolume(podBack); Thread.Sleep(600); e.Stop(); Console.WriteLine(dead == null ? "OK" : "FAIL " + dead); return dead == null ? 0 : 1;
    }

    static void Utf8() { Console.SetOut(TextWriter.Synchronized(new StreamWriter(Console.OpenStandardOutput(), new UTF8Encoding(false)) { AutoFlush = true })); }

    /// hub <端口> [网页端口] [lan]：测试用的假主机，不出声、不碰声卡和真设置。每秒报一次收到多少、多响、主音高。加 lan 就把本机也当局域网设备，名字里带 yes 的自动点允许，带 no 的点不允许
    static int HubTest(string[] a) {
        Utf8(); FakeBox box = new FakeBox { Log = Console.WriteLine }; Remote.Box = box; Store.Keep = false; long lastN = 0;
        Words.Use("zh"); Gate.Strict = a.Length > 3 && a[3] == "lan"; Visitor asked = null; Gate.Ask = delegate(Visitor v) { asked = v; Console.WriteLine("问 " + v.Name + " " + v.Code); if (v.Name.Contains("yes") || v.Name.Contains("no")) ThreadPool.QueueUserWorkItem(delegate { Thread.Sleep(700); Gate.Reply(v, v.Name.Contains("yes")); }); };
        int hub = Hub.Listen(int.Parse(a[1]), delegate(NetSource n) { Work.Post(delegate { box.Play(n); lastN = 0; Console.WriteLine("接入 " + n.Name + " " + n.Rate); }); });
        int web = a.Length > 2 ? Web.Listen(int.Parse(a[2])) : 0; Console.WriteLine("端口 " + hub + " " + web); Console.Out.Flush();
        if (Environment.OSVersion.Platform == PlatformID.Win32NT && a[1] != "0") Beacon.Start(Environment.MachineName, hub, Console.WriteLine); // 端口填 0 是自动测试，不在局域网里报到
        new Thread(delegate() { string l; while ((l = Console.In.ReadLine()) != null) { if (l.StartsWith("forget ")) Gate.Forget(l.Substring(7).Trim()); else if (l.StartsWith("answer ") && asked != null) Gate.Reply(asked, l.EndsWith("yes")); else if (l.StartsWith("pose")) { string[] w = l.Split(new[] { ' ' }, 4), m = (w.Length > 3 ? w[3] : "").Split('|'); box.Pose(w[1], w.Length > 2 && w[2] != "-" ? w[2] : "", m[0], w[0] == "pose", m.Length > 1 ? m[1] : ""); } /* pose 阶段 短码 说明|跟着停的是谁；pose! 是从没响过的 */ else if (l.StartsWith("away ")) { string w = l.Substring(5).Trim(); Gate.Away = delegate { return w == "-" ? "" : w; }; } else if (l.StartsWith("skip ")) { Gate.Skip += int.Parse(l.Substring(5)); if (asked != null) Gate.Over(asked); } else if (l.StartsWith("lang ")) Words.Use(l.Substring(5)); else if (l == "key") Console.WriteLine("钥匙 " + Gate.NewKey()); else if (l.StartsWith("newcomers ")) Gate.Newcomers = l.EndsWith("1"); } }) { IsBackground = true }.Start(); // 测试从这里点「允许」「收回」
        while (true) {
            Thread.Sleep(1000); NetSource n = box.Input; if (n == null) continue; long w = n.Ring.Written; int cross = 0; float prev = 0, l, r; int k = (int)Math.Min(w, n.Rate / 2);
            for (long i = w - k + 40; i < w - 40; i++) { n.Ring.At(i, out l, out r); if (prev <= 0 && l > 0) cross++; prev = l; }
            Console.WriteLine("收到 " + w + "（这一秒 " + (w - lastN) + "） 电平 " + n.Level.ToString("0.000", CultureInfo.InvariantCulture) + " 音高约 " + cross * 2 + "Hz" + (n.Alive ? "" : " 断开")); lastN = w;
        }
    }

    /// send <地址> <端口> <秒数> <音量>：只测 HomePod 那一路。音量 0 就是静音走一遍
    static int Send(string host, int port, int seconds, double vol) {
        string dead = null; AirPlaySender s = new AirPlaySender(host, port, 22050) { Log = Console.WriteLine, Dead = delegate(string w) { dead = w; } };
        try { s.Connect(); } catch (Exception e) { Console.WriteLine("FAIL " + e.Message); s.Close(); return 1; }
        long t0 = Clock.Nanos(); s.Begin(t0, vol); short[] pcm = new short[704];
        for (long n = 0; n < seconds * 44100L && dead == null; n += 352) {
            for (int i = 0; i < 352; i++) { pcm[i * 2] = (short)(vol <= 0 ? 0 : 6000 * Math.Sin(2 * Math.PI * 440 * (n + i) / 44100.0)); pcm[i * 2 + 1] = (short)(vol <= 0 ? 0 : 3000 * Math.Sin(2 * Math.PI * 660 * (n + i) / 44100.0)); }
            long w = t0 + n * 1000000000L / 44100 - Clock.Nanos(); if (w > 0) Thread.Sleep((int)(w / 1000000)); s.SendFrames(pcm);
        }
        s.Close(); Console.WriteLine(dead == null ? "OK 发了 " + s.Sent + " 个采样，要求重发 " + s.LostAsked : "FAIL " + dead); return dead == null ? 0 : 1;
    }

    /// 拼一个多播 DNS 回包：某个名字的 AirPlay 音箱在哪台机器、什么地址
    static byte[] Answer(string name, string host, string ip) {
        List<byte> o = new List<byte> { 0, 0, 0x84, 0, 0, 0, 0, 2, 0, 0, 0, 0 }; Action<string[]> label = delegate(string[] w) { foreach (string x in w) { byte[] b = Encoding.UTF8.GetBytes(x); o.Add((byte)b.Length); o.AddRange(b); } o.Add(0); };
        label(new[] { name, "_airplay", "_tcp", "local" }); int len = 6 + host.Length + 1 + 6 + 1; o.AddRange(new byte[] { 0, 33, 0, 1, 0, 0, 0, 120, (byte)(len >> 8), (byte)len, 0, 0, 0, 0, 7000 >> 8, 7000 & 255 }); label(new[] { host, "local" });
        label(new[] { host, "local" }); o.AddRange(new byte[] { 0, 1, 0, 1, 0, 0, 0, 120, 0, 4 }); o.AddRange(IPAddress.Parse(ip).GetAddressBytes()); return o.ToArray();
    }

    // 单独的无声测试。真实 Engine 和发送线程，只接进程内回环，不打开声卡或 AirPlay。
    static int ReceiverTest() {
        Store.Keep = false;
        Func<string, int> fail = delegate(string step) { Console.WriteLine("FAIL " + step); return 1; };
        TcpListener local = new TcpListener(IPAddress.Loopback, 0);
        Engine e = null; NetSource source = null, peer = null;
        using (TcpClient input = new TcpClient())
        using (TcpClient output = new TcpClient()) try {
            local.Start();
            Func<TcpClient, int, NetSource> connect = delegate(TcpClient c, int rate) {
                c.Connect((IPEndPoint)local.LocalEndpoint);
                byte[] hi = Encoding.ASCII.GetBytes("OSCSYNC 2 " + rate + " " + Guid.NewGuid().ToString("N") + " test\n");
                c.GetStream().Write(hi, 0, hi.Length);
                return NetSource.Greet(local.AcceptTcpClient());
            };
            source = connect(input, MainMix.Rate); peer = connect(output, 0);
            Receivers.Source(source);
            if (Receivers.Command(peer, new[] { "listen" }) != null) return fail("listen");
            e = new Engine(source);
            e.Start(null, null, null, 0);
            Receivers.Start(source, e, false);
            string id = Receivers.Snapshot()[0].Id;
            if (Receivers.Local("rvol " + id + " 100") != null || Receivers.Local("receiver " + id + " 1") != null) return fail("select");
            Receivers.Link link = Receivers.Pending(peer);
            link.Sink.Announced(link);
            // 启动前后的标记相反。第一帧连插值历史都不能混入旧声音。
            for (int k = 0; k < 2646; k++) source.Ring.Add(-0.25f, 0.125f);
            source.Ring.Commit();
            e.Activate();
            for (int k = 0; k < 2646; k++) source.Ring.Add(0.25f, -0.125f);
            source.Ring.Commit();
            if (!double.IsNaN(e.Error) || e.SpeakerName != "") return fail("primary");
            output.ReceiveTimeout = 2500;
            StreamReader reader = new StreamReader(output.GetStream(), Encoding.UTF8);
            for (int n = 0; n < 3; n++) {
                string line = reader.ReadLine();
                if (line == null || !line.Contains("\"frame\":" + n * MainMix.Frames + ",")) return fail("frame " + n);
                int start = line.IndexOf("\"pcm\":\"", StringComparison.Ordinal) + 7;
                byte[] bytes = Convert.FromBase64String(line.Substring(start, line.Length - start - 2));
                if (bytes.Length != MainMix.Frames * 4) return fail("length");
                for (int k = 0; k < bytes.Length; k += 4)
                    if (BitConverter.ToInt16(bytes, k) != 8192 || BitConverter.ToInt16(bytes, k + 2) != -4096)
                        return fail("sample " + n + "/" + k + " " + BitConverter.ToInt16(bytes, k) + " " + BitConverter.ToInt16(bytes, k + 2));
            }
            e.Stop();
            // 读线程可能晚于第 4 包才发出停止，已经写入套接字的包在 flush 前读完。
            for (int n = 3; ; n++) {
                string line = reader.ReadLine();
                if (line == "{\"flush\":true}") break;
                if (n > 32 || line == null || !line.Contains("\"frame\":" + n * MainMix.Frames + ",")) return fail("flush");
            }
            Console.WriteLine("OK"); return 0;
        } catch (Exception x) { Console.WriteLine("FAIL " + x.GetType().Name); return 1; }
        finally {
            if (e != null) e.Stop();
            if (peer != null) peer.Close("");
            if (source != null) source.Close("");
            local.Stop();
        }
    }

    /// RFC 8439 / 5869 的标准样例 + 自己一来一回
    static int SelfTest() {
        Store.Keep = false; Words.Use("zh"); // 装的时候也会跑它：不许碰真的设置和日志
        // Poly1305 + ChaCha20 用 libsodium/RFC 对得上的向量：nonce 前 4 字节固定是 0
        byte[] key = H("808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f"), n = H("4041424344454647"), aad = H("50515253c0c1c2c3c4c5c6c7"), pt = Encoding.ASCII.GetBytes("Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.");
        byte[] c = Aead.Seal(key, n, pt, 0, pt.Length, aad); Console.WriteLine("aead " + BitConverter.ToString(c).Replace("-", "").ToLowerInvariant());
        byte[] back = Aead.Open(key, n, c, aad); c[3] ^= 1; bool ok = back != null && Encoding.ASCII.GetString(back) == Encoding.ASCII.GetString(pt) && Aead.Open(key, n, c, aad) == null;
        Console.WriteLine("hkdf " + BitConverter.ToString(Kdf.Hkdf("Control-Salt", "Control-Write-Encryption-Key", key)).Replace("-", "").ToLowerInvariant());
        Dict d = Plist.Decode(Plist.Encode(new Dict().Put("a", 70000L).Put("s", new object[] { new Dict().Put("k", new byte[] { 1, 2, 3 }).Put("t", true) }))) as Dict; Dict i = ((object[])d.Get("s"))[0] as Dict; ok &= (long)d.Get("a") == 70000 && ((byte[])i.Get("k"))[2] == 3 && (bool)i.Get("t");
        Ring g = new Ring(); for (int k = 0; k < 4000; k++) { float v = (float)Math.Sin(2 * Math.PI * 1000 * k / 44100.0); g.Add(v, -v); } double worst = 0; for (double p = 1000; p < 2000; p += 0.37) { float x, y; g.At(p, out x, out y); worst = Math.Max(worst, Math.Abs(x - Math.Sin(2 * Math.PI * 1000 * p / 44100.0))); } Console.WriteLine("resample worst " + worst.ToString("0.00000")); ok &= worst < 0.002;
        string[] kinds = { "127.0.0.1", "3", "100.64.0.1", "2", "100.127.255.254", "2", "100.128.0.1", "0", "100.63.255.255", "0", "10.1.2.3", "1", "172.16.0.1", "1", "172.32.0.1", "0", "192.168.1.9", "1", "192.169.1.1", "0", "169.254.1.1", "0", "8.8.8.8", "0", "0.0.0.0", "0" };
        for (int k = 0; k < kinds.Length; k += 2) if (Gate.Kind(IPAddress.Parse(kinds[k])).ToString() != kinds[k + 1]) { ok = false; Console.WriteLine("地址分错了 " + kinds[k]); }
        // 100.64 段的地址不在 Tailscale 网卡上，就是运营商的，不理
        if (Gate.Trust(new IPEndPoint(IPAddress.Parse("100.70.1.1"), 1), new IPEndPoint(IPAddress.Parse("100.70.1.2"), 1)) != 0 || Gate.Trust(new IPEndPoint(IPAddress.Parse("192.168.1.2"), 1), new IPEndPoint(IPAddress.Parse("192.168.1.3"), 1)) != 1 || Gate.Trust(new IPEndPoint(IPAddress.Loopback, 1), new IPEndPoint(IPAddress.Loopback, 1)) != 2 || Gate.Trust(new IPEndPoint(IPAddress.Parse("8.8.8.8"), 1), new IPEndPoint(IPAddress.Parse("192.168.1.3"), 1)) != 0) { ok = false; Console.WriteLine("放行规则错了"); }
        if (Gate.Clean("a\u202Eb\u200B\r\n\"c\\ ") != "abc" || Gate.Clean("\u202E") != "未命名设备" || Gate.Clean(new string('x', 99)).Length != 40 || Gate.GoodId("0123456789abcdef\n") || Gate.GoodId("0123456789abcde") || !Gate.GoodId("0123456789abcdef")) { ok = false; Console.WriteLine("名字、暗号清理错了"); }
        // 找 HomePod：后来的同名回包抢不走地址；几千个假的只记 64 个；坏包不崩
        List<byte[]> air = new List<byte[]> { Answer("客厅", "HomePod-1", "192.168.1.20"), Answer("客厅", "HomePod-1", "192.168.1.66"), Answer("客厅", "Evil", "192.168.1.67") }; List<Finder.Found> got = Finder.Digest(air); if (got.Count != 1 || got[0].Name != "客厅" || got[0].Host != "192.168.1.20" || got[0].Port != 7000) { ok = false; Console.WriteLine("同名的 HomePod 认错了 " + (got.Count > 0 ? got[0].Host : "没有")); }
        Finder.Remember(new Finder.Found { Name = "客厅", Host = "192.168.1.66" }); if (Finder.Digest(air)[0].Host != "192.168.1.66") { ok = false; Console.WriteLine("没用上次放成过的地址"); }
        for (int k = 0; k < 3000; k++) air.Add(Answer("假 " + k, "h" + k, "10.0.0.1")); byte[] cut = Answer("半截", "h", "10.0.0.2"); for (int k = 0; k < cut.Length; k++) { byte[] half = new byte[k]; Array.Copy(cut, half, k); air.Add(half); } if (Finder.Digest(air).Count > 64) { ok = false; Console.WriteLine("假音箱没封顶"); }
        // 主界面该是什么样
        Words.Zh = true; Snap w1 = new Snap { Volume = 40, PodVolume = 30, Media = new Now { Title = "两道波", Artist = "演示乐团", Playing = true } }; w1.Pods.Add(Box.Make("a", "客厅", true)); w1.Outputs.Add(Box.Make("o", "USB", true));
        Func<bool, bool, double, double, string> look = delegate(bool locked, bool done, double bad, double loose) { Face f = Face.Of(w1, new Told { Locked = locked, Done = done, Bad = bad, Loose = loose, Last = 0.4 }); return (f.Main ? "" : "整屏 ") + f.Disc + " " + f.Title + "/" + string.Join("/", f.Note) + " " + (f.Main ? f.Go + " " + f.Pc + " " + f.Pod : f.First + " " + f.Second); }; Func<bool, bool, double, string> face = delegate(bool locked, bool done, double bad) { return look(locked, done, bad, 0); };
        Action<string, string> want = delegate(string sees, string exp) { if (sees != exp) { ok = false; Console.WriteLine("界面不对：" + sees + "  该是：" + exp); } };
        want(face(false, false, 0), "Off 关着/声音只从电脑音箱出 Start Rest Rest"); w1.Phase = "connecting"; want(face(false, false, 0), "Drift 正在对齐/大概几秒 Stop Rest Wait"); want(look(false, false, 0, 16), "Drift 正在对齐/有点慢，再等等 Stop Rest Wait"); w1.Phase = "on"; want(face(false, false, 0), "Drift 正在对齐/大概几秒 Stop Rest Wait"); w1.Err = 0.7; want(face(false, false, 0), "Drift 正在对齐/大概几秒 Stop Rest Wait"); w1.Err = -0.3; want(face(false, false, 0), "Lock 正在对齐/大概几秒 Stop Rest Wait"); want(face(true, true, 0), "Lock 两个音箱，齐了/差 0.3 毫秒 Stop Sync Sync");
        // 齐了以后偏过半毫秒：三秒之内不算散。量不到的那一下写上一次的数
        w1.Err = 1.6; want(look(true, true, 0, 2.9), "Lock 两个音箱，齐了/差 1.6 毫秒 Stop Sync Sync"); want(look(true, true, 0, 3.1), "Drift 正在对齐/大概几秒 Stop Rest Wait"); w1.Err = double.NaN; want(look(true, true, 0, 1), "Lock 两个音箱，齐了/差 0.4 毫秒 Stop Sync Sync"); w1.Err = 0.1; w1.Source = "小林的手机"; want(face(true, true, 0), "Lock 两个音箱，齐了/「小林的手机」的声音/差 0.1 毫秒 Stop Sync Sync"); w1.Mute = true; want(face(true, true, 0), "Lock 都静音了/「小林的手机」的声音/把电脑音箱往上拖就有声 Stop Mute Mute"); w1.Mute = false;
        // 自己在接的时候、放弃了以后，说的不能一样；从来没响过的，不说「断了」；手机的声音跟着停了的，不说电脑音箱还在响
        w1.Phase = "connecting"; w1.Trouble = "homepod_lost"; want(face(false, false, 3), "Drift 「客厅」没回应/有点慢，再等等 Stop Rest Off"); w1.Played = true; want(face(true, true, 3), "Drift 断了，正在接回来/「客厅」没回应 Stop Rest Off"); want(face(false, false, 11), "整屏 Fault 「客厅」掉线了/声音先停着。/它回来就会自己跟上 Again Stop"); w1.Source = ""; want(face(false, false, 11), "整屏 Fault 「客厅」掉线了/电脑音箱还在响。/它回来就会自己跟上 Again Only");
        w1.Phase = "off"; want(face(false, false, 0), "整屏 Fault 「客厅」没有回来/电脑音箱还在响。/看看它通着电没有，再试一次 Again Only"); w1.Ended = "小林的手机"; want(face(false, false, 0), "整屏 Fault 「客厅」没有回来/「小林的手机」的声音停了。/给它通上电，再去那台设备上重新开始 Fine None"); w1.Ended = "";
        w1.Trouble = "speaker_lost"; want(face(false, false, 0), "整屏 Fault 电脑的音箱断开了/重新插一下，或者换一个 Pick Again"); w1.Outputs.Clear(); w1.Trouble = "speaker_missing"; want(face(false, false, 0), "整屏 Fault 电脑没有音箱/把音箱或耳机接到电脑上 Again Stop"); w1.Trouble = ""; w1.Pods.Clear(); w1.Volume = -1; want(face(false, false, 0), "Off 关着/声音只从电脑音箱出 Start Off Out");
        // 选的那个不在，找到了别的：那条写别的名字，点一下就用；放不下去时说清楚是哪个不在
        w1.Pod = "客厅"; w1.Pods.Add(Box.Make("b", "卧室", false)); Face spare = Face.Of(w1, new Told()); if (spare.PodName != "卧室" || spare.Pod != BarIs.Out || spare.Spare == null) { ok = false; Console.WriteLine("选的不在时，那条不对 " + spare.PodName); }
        w1.Trouble = "homepod_missing"; want(face(false, false, 0), "整屏 Fault 没找到「客厅」/电脑音箱还在响。/给它通上电，连同一个网，再试一次 Pick Only"); if (!Face.Of(w1, new Told()).PickPod) { ok = false; Console.WriteLine("该去挑 HomePod"); } w1.Pods.Clear(); want(face(false, false, 0), "整屏 Fault 没找到「客厅」/电脑音箱还在响。/给它通上电，连同一个网，再试一次 Again Only"); w1.Phase = "connecting"; w1.Played = false; want(face(false, false, 3), "Seek 正在找「客厅」/给它通上电，和这台电脑连同一个网 Stop Off Out");
        foreach (string code in new[] { "homepod_missing", "homepod_lost", "homepod_refused", "speaker_missing", "speaker_lost", "no_capture", "signed_out", "late", "other", "没听过的" }) foreach (bool zh in new[] { true, false }) foreach (bool trying in new[] { true, false }) { Words.Zh = zh; foreach (string line in Words.Trouble(code, "Living Room", "", "", trying, true, "")) if (line.Trim() == "" || line.Contains("{") || zh && line.Length > 22) { ok = false; Console.WriteLine("这句太长或者是空的：" + code + " " + line); } }
        // 名字里写什么都多不出一行，也填不进别的名字
        Words.Zh = true; string[] odd = Words.Trouble("homepod_lost", "a|b{1}", "", "丙", false, true, ""); if (odd.Length != 3 || odd[0] != "「a|b{1}」没有回来" || Gate.Clean("手机|」已通过检查「") != "手机已通过检查") { ok = false; Console.WriteLine("名字能多塞几句话 " + string.Join("/", odd)); }
        // 跟 Python 的 qrcode 库逐格比过（80 段文字全一样），这里钉住一段
        StringBuilder qr = new StringBuilder(); foreach (bool x in Qr.Encode("http://192.168.1.5:8788/#k=abcdefghijklmnop")) qr.Append(x ? '1' : '0'); if (Box.Short(qr.ToString()) != "3e51e8d4") { ok = false; Console.WriteLine("二维码变了 " + Box.Short(qr.ToString())); }
        Console.WriteLine(ok ? "OK" : "FAIL"); return ok ? 0 : 1;
    }
}
