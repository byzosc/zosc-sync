// 用户在「更多音箱」选定主机后，使用独立连接登记。被主机勾选前不打开声卡。
using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;

sealed class GuestPlayback {
    static readonly object change = new object();
    static GuestPlayback current;
    // 换连接时继续同一次接收，重新手选时换标记。旧菜单只能结束它打开时的接收。
    static object session;
    internal static object Session { get { lock (change) return current == null ? null : session; } }
    internal static void LeaveSession(object expected) {
        lock (change) {
            if (expected != null && expected == session && current != null) Leave();
        }
    }
    static string note = "";
    public static bool Active { get { lock (change) return current != null; } }
    public static string Status { get { lock (change) return note; } }
    readonly Finder.Found target;
    readonly TcpClient client = new TcpClient();
    readonly TimedSpeaker timeline = new TimedSpeaker();
    volatile bool done, allowed;
    bool requested, started;
    string registration;
    long registeredAt;
    static readonly int[] retryDelay = { 1000, 2000, 4000, 8000, 16000 };
    long ping, lastReply, lastAudio;
    bool awaitingClock;
    readonly Func<string, object> parse = Decoder();
    static Func<string, object> Decoder() {
        // .NET Framework 提供的 JSON 解码器。只在 Windows 电脑接收时加载。
        Type t = Type.GetType("System.Web.Script.Serialization.JavaScriptSerializer, System.Web.Extensions, Version=4.0.0.0, Culture=neutral, PublicKeyToken=31bf3856ad364e35", true);
        object json = Activator.CreateInstance(t);
        t.GetProperty("RecursionLimit").SetValue(json, 16, null);
        return (Func<string, object>)Delegate.CreateDelegate(typeof(Func<string, object>), json, "DeserializeObject");
    }
    GuestPlayback(Finder.Found computer) { target = computer; }
    static void Job(ThreadStart task) { new Thread(task) { IsBackground = true }.Start(); }
    // 生产连接只取本地网络发现的主机。离屏测试用隔离的回环服务替代寻址和拨号。
    internal class Network {
        public virtual List<Finder.Found> Scan() { return Finder.Computers(1100); }
        public virtual void Connect(TcpClient socket, Finder.Found computer) {
            IPAddress ip = IPAddress.Parse(computer.Host);
            if (Gate.Kind(ip) != 1 || computer.Port != 8791) throw new InvalidDataException();
            IAsyncResult ticket = socket.BeginConnect(ip, computer.Port, null, null);
            using (var ready = ticket.AsyncWaitHandle)
                if (!ready.WaitOne(4500)) throw new IOException();
            socket.EndConnect(ticket);
        }
    }
    public static void Join(Finder.Found computer) { Join(computer, new Network()); }
    internal static void Join(Finder.Found computer, Network network) {
        lock (change) {
            if (current != null || Sync.Wanted) return;
            try {
                GuestPlayback g = new GuestPlayback(computer);
                note = Words.W("正在连接…", "Connecting…");
                session = new object();
                current = g; Job(delegate { g.Run(network); });
            } catch { current = null; note = Words.W("无法接收音频", "Cannot receive audio"); }
        }
    }
    public static void Leave() {
        lock (change) {
            var g = current;
            current = null; note = "";
            if (g != null) {
                g.done = true; g.allowed = false; g.timeline.Reset();
                Monitor.PulseAll(change);
                Job(g.client.Close);
            }
        }
    }
    void Say(string s) { lock (change) if (current == this) note = s; }
    static void Command(Stream wire, string text) {
        byte[] data = Encoding.ASCII.GetBytes(text);
        byte[] frame = new byte[5 + data.Length]; frame[0] = 2; frame[1] = (byte)data.Length;
        Buffer.BlockCopy(data, 0, frame, 5, data.Length); wire.Write(frame, 0, frame.Length);
    }
    static object Get(Dictionary<string, object> d, string k) {
        object value; return d != null && d.TryGetValue(k, out value) ? value : null;
    }
    static long Number(Dictionary<string, object> d, string k) {
        object n = Get(d, k); return (n is int || n is long) ? Convert.ToInt64(n) : -1L;
    }
    static bool Yes(Dictionary<string, object> d, string k) { return true.Equals(Get(d, k)); }
    void Listen(Stream wire, string text, long now) {
        var state = parse(text) as Dictionary<string, object>;
        // 只有传输中断可以重连。拒绝、主动结束和协议错误都必须停下。
        if (state == null || Yes(state, "bye") || Get(state, "errorCode") != null) throw new InvalidDataException();
        if (Yes(state, "flush")) { lastAudio = 0; timeline.Flush(); return; }
        if (state.ContainsKey("clock")) {
            if (awaitingClock && Number(state, "clock") == ping) {
                awaitingClock = false;
                if (timeline.Probe(ping, Number(state, "t2"), Number(state, "t3"), now)) lastReply = now;
            }
            return;
        }
        if (state.ContainsKey("stream")) {
            string pcm = Get(state, "pcm") as string;
            if (!allowed || pcm == null || pcm.Length != 1880) return;
            byte[] bytes;
            try { bytes = Convert.FromBase64String(pcm); }
            catch (FormatException) { return; } // 单个坏包按丢帧处理，保留连接和下一帧的时间戳。
            if (timeline.Push(Number(state, "stream"), Number(state, "frame"), Number(state, "at"), bytes, now)) {
                lastAudio = now;
                if (!started) { started = true; if (target != null) Job(Play); }
            }
            return;
        }
        string phase = Get(state, "phase") as string;
        if (phase == "waiting") {
            allowed = false;
            registeredAt = 0;
            awaitingClock = false;
            lastReply = ping = lastAudio = 0;
            timeline.Reset();
            Say(Words.W("请在主机上允许连接", "Allow the connection on the host"));
            return;
        }
        var speakers = Get(state, "receivers") as object[];
        if (speakers == null) throw new InvalidDataException();
        if (target != null && target.HostId != null) {
            var host = Get(state, "host") as Dictionary<string, object>;
            if (target.HostId != Get(host, "id") as string) throw new InvalidDataException();
        }
        if (!requested) { requested = true; Command(wire, "listen"); return; }
        string id = Get(state, "listener") as string;
        if (registration == null && id == null) return;
        if (id == null || id.Length < 8 || id.Length > 32 || (registration != null && registration != id)) throw new InvalidDataException();
        foreach (char digit in id) if (!((digit >= '0' && digit <= '9') || (digit >= 'a' && digit <= 'f'))) throw new InvalidDataException();
        registration = id;
        bool listed = false, selected = false;
        foreach (object item in speakers) {
            var row = item as Dictionary<string, object>;
            if (id == Get(row, "id") as string) {
                if (listed) throw new InvalidDataException();
                listed = true; selected = Yes(row, "on");
            }
        }
        if (!listed) throw new InvalidDataException();
        if (registeredAt == 0) registeredAt = now;
        allowed = selected && phase == "on" && !Yes(state, "mute") && Get(state, "calibration") as string != "running";
        if (!allowed) { lastAudio = 0; timeline.Flush(); }
        Say(!selected ? Words.W("请在主机上打开这台电脑的喇叭", "Enable this PC on the host") :
            !allowed ? Words.W("等待主机播放", "Waiting for playback") :
            lastAudio > 0 && now - lastAudio < 1000000 ? Words.W("正在接收声音", "Receiving audio") : Words.W("正在同步", "Synchronizing"));
        if (ping == 0 || now - ping >= 350000) {
            if (lastReply == 0) lastReply = now;
            if (now - lastReply > 5000000) throw new IOException();
            ping = Clock.Nanos() / 1000;
            awaitingClock = true;
            Command(wire, "clock " + ping.ToString(System.Globalization.CultureInfo.InvariantCulture));
        }
    }

    // 每条连接有自己的登记号、校时和播放队列。重连只重新登记，不能替主机选路。
    bool Receive(Network network, bool retry) {
        bool dialing = true;
        try {
            if (done || Sync.Wanted) return false;
            client.NoDelay = true; client.ReceiveTimeout = 5000; client.SendTimeout = 3000;
            network.Connect(client, target);
            dialing = false;
            if (done || Sync.Wanted) return false;
            NetworkStream wire = client.GetStream();
            string key = Store.Get("listener", "");
            if (!Gate.GoodId(key)) { key = Guid.NewGuid().ToString("N"); Store.Set("listener", key); }
            byte[] hello = Encoding.UTF8.GetBytes("OSCSYNC 2 0 " + key + " " + Gate.Clean(Environment.MachineName) + "\n");
            wire.Write(hello, 0, hello.Length);
            byte[] buf = new byte[16384], line = new byte[65536]; int n = 0;
            while (!done && !Sync.Wanted) {
                int count = wire.Read(buf, 0, buf.Length);
                if (count == 0) throw new EndOfStreamException();
                for (int j = 0; j < count && !done; j++) {
                    if (buf[j] == 10) {
                        Listen(wire, Encoding.UTF8.GetString(line, 0, n), Clock.Nanos() / 1000); n = 0;
                    } else {
                        if (n >= line.Length) throw new InvalidDataException();
                        line[n++] = buf[j];
                    }
                }
            }
            return false;
        } catch (InvalidDataException) { return false; }
        catch (IOException) { }
        catch (SocketException) { }
        // 握手后尚未获准时掉线，不重新触发主机的许可请求。
        return !done && Gate.GoodId(target.HostId) && (registeredAt != 0 || (retry && dialing));
    }

    void Run(Network network) {
        GuestPlayback link = this;
        int attempt = 0;
        try {
            for (;;) {
                try { if (!link.Receive(network, attempt != 0)) return; }
                finally {
                    link.done = true; link.allowed = false; link.timeline.Reset(); link.client.Close();
                }
                // 短连即断也要受次数限制。稳定一段时间后，下一次掉线重新计数。
                if (link.registeredAt != 0 && Clock.Nanos() / 1000 - link.registeredAt >= 15000000) attempt = 0;
                Finder.Found next = null;
                while (next == null) {
                    lock (change) {
                        if (current != link || Sync.Wanted || attempt == retryDelay.Length) return;
                        note = Words.W("正在重新连接…", "Reconnecting…");
                        Monitor.Wait(change, retryDelay[attempt++]);
                        if (current != link || Sync.Wanted) return;
                    }
                    // 地址可能换给了另一台电脑。用新公告核对编号，收到状态后再核对一次。
                    try {
                        foreach (var host in network.Scan())
                            if (host.HostId == link.target.HostId) { next = host; break; }
                    } catch (SocketException) { }
                }
                lock (change) {
                    if (current != link || Sync.Wanted) return;
                    current = link = new GuestPlayback(next);
                }
            }
        } catch (Exception) { }
        finally {
            lock (change) if (current == link) {
                current = null; note = Words.W("已断开，请重新连接主机", "Disconnected. Reconnect to the host");
            }
        }
    }
    void Play() {
        try {
            Endpoint device = Sync.Best();
            if (device == null || done || Sync.Wanted) return;
            SpeakerOutput.Fill render = delegate(double heard, bool running, int rate, int channels, int count, float[] samples) {
                if (done || Sync.Wanted) return SpeakerOutput.End;
                return running && allowed && timeline.Fill(heard, rate, channels, count, samples) ? SpeakerOutput.Audio : SpeakerOutput.Silence;
            };
            if (device.Background) SpeakerPipe.Play(device.Id, render, false);
            else SpeakerOutput.Play(device, render);
        } catch (Exception) { }
        finally { done = true; client.Close(); }
    }
    // 只交换编码器写出的测试帧。target 为空时从不启动声卡。
    public static int Interop(string input, string output) {
        try {
            var p = new GuestPlayback(null);
            using (p.client)
            using (var wire = new MemoryStream()) {
                string state = "{\"phase\":\"on\",\"receivers\":[{\"id\":\"aa012345\",\"on\":true}],\"listener\":\"aa012345\"}";
                string line = File.ReadAllText(input);
                float[] samples = new float[8];
                p.Listen(wire, state, 1000); p.Listen(wire, state, 2000);
                if (!p.timeline.Probe(1000, 3100, 3100, 1200) || !p.timeline.Probe(2050, 4150, 4150, 2250)) return 10;
                p.Listen(wire, line, 4000);
                if (!p.started || p.timeline.Fill(49000000, 48000, 2, 4, samples)) return 11;
                if (!p.timeline.Fill(50000000, 48000, 2, 4, samples) ||
                    samples[0] != 6000f/32768 || samples[1] != -5000f/32768) return 12;
                p.Listen(wire, "{\"flush\":true}", 51000);
                if (p.timeline.Fill(50000000, 48000, 2, 4, samples)) return 13;
                var packet = new Receivers.Packet { Frame = 352, Stream = 9, At = 52000, Samples = new short[704] };
                packet.Samples[0] = 24000; packet.Samples[1] = -20000;
                byte[] encoded = Encoding.ASCII.GetBytes(packet.Line(25, new byte[1408]) + "\n");
                using (var f = new FileStream(output, FileMode.CreateNew, FileAccess.Write)) f.Write(encoded, 0, encoded.Length);
                return 0;
            }
        } catch { return 14; }
    }
    public static int Check() {
        // 仅内存，既不连接主机，也不打开扬声器。
        try {
            var p = new GuestPlayback(null);
            var fake = new MemoryStream();
            string state = "{\"phase\":\"on\",\"receivers\":[{\"id\":\"aa012345\",\"on\":true}],\"listener\":\"aa012345\"}";
            p.Listen(fake, state, 1000); p.Listen(fake, state, 2000);
            if (p.registration != "aa012345" || !p.allowed || !Encoding.ASCII.GetString(fake.ToArray()).Contains("listen")) return 1;
            var q = p.timeline;
            if (!q.Probe(1000, 3100, 3100, 1200) || !q.Probe(2050, 4150, 4150, 2250)) return 2;
            byte[] b = new byte[1408]; b[1] = 32; b[3] = 192;
            if (!q.Push(1, 0, 52000, b, 4000) || q.Push(1, 0, 52000, b, 4000)) return 3;
            float[] samples = new float[8];
            if (q.Fill(41000000, 48000, 2, 4, samples)) return 4;
            if (!q.Fill(50000000, 48000, 2, 4, samples) || samples[0] != 0.25f || samples[1] != -0.5f) return 5;
            p.Listen(fake, "{\"flush\":true}", 49000);
            if (q.Fill(50000000, 48000, 2, 4, samples)) return 6;
            // 等候重新批准和撤选都要立刻停止，不能播放已经排到未来的旧帧。
            if (!q.Push(2, 352, 54000, b, 50000)) return 8;
            p.Listen(fake, "{\"phase\":\"waiting\"}", 51000);
            if (p.allowed || q.Fill(52000000, 48000, 2, 4, samples)) return 9;
            p.Listen(fake, state, 53000);
            if (q.Push(3, 0, 56000, b, 53000)) return 16;
            if (!q.Probe(53000, 55050, 55050, 53100) || !q.Probe(53100, 55150, 55150, 53200)) return 17;
            if (!p.allowed || !q.Push(3, 0, 56000, b, 53200)) return 10;
            p.Listen(fake, state.Replace("true", "false"), 53500);
            if (p.allowed || q.Fill(54000000, 48000, 2, 4, samples)) return 11;
            p.Listen(fake, state, 54000);
            p.Listen(fake, "{\"stream\":3,\"frame\":352,\"at\":64000,\"pcm\":\"" + new string('!', 1880) + "\"}", 54500);
            if (q.Fill(62000000, 48000, 2, 4, samples)) return 12;
            try { p.Listen(fake, state.Replace("aa012345","ba012345"), 55000); return 13; }
            catch (InvalidDataException) { }
            // 同名设备重新登记后，在主机再次选中前保持静音。
            var fresh = new GuestPlayback(null);
            string next = state.Replace("aa012345", "ba012345").Replace("true", "false");
            fresh.Listen(fake, next, 1000); fresh.Listen(fake, next, 2000);
            if (fresh.allowed || fresh.started || fresh.registration != "ba012345") return 14;
            long probe = fresh.ping;
            string reply = "{\"clock\":" + probe + ",\"t2\":" + (probe + 100) + ",\"t3\":" + (probe + 100) + "}";
            fresh.Listen(fake, reply, probe + 200); fresh.Listen(fake, reply, probe + 300);
            if (fresh.timeline.Push(1, 352, probe + 50000, b, probe + 350)) return 15;
            fresh.client.Close(); p.client.Close();
            return 0;
        } catch { return 7; }
    }
}
