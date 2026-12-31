// 往 HomePod 发声音（AirPlay 2 实时流）。照手机端 RaopSender.kt 移植，那份已经在同一只 HomePod 上跑通。
// 关键约定：第 n 个采样在 T0 + (n + Latency) / 44100 这个时刻响（再加 HomePod 自己固定的一点延迟），T0 用电脑的高精度时钟。
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;

class AirPlaySender {
    public const int Rate = MainMix.Rate, Frames = MainMix.Frames;
    const int Backlog = 2048;

    public readonly int Latency;
    public Action<string> Log = delegate { };
    public Action<string> Dead = delegate { };
    public long Sent; // 已经发了多少个采样
    public int LostAsked;

    readonly string host; readonly int port;
    volatile TcpClient tcp, evt; volatile bool cancelled; Stream s; UdpClient audio, control, timing; IPAddress addr;
    volatile bool running; int deadOnce;
    readonly object wlock = new object();
    readonly byte[][] back = new byte[Backlog][]; readonly int[] backSeq = new int[Backlog];
    byte[] outKey, inKey, evOut, evIn, audioKey; bool enc; long outCtr, inCtr, evOutCtr, evInCtr, audioCtr;
    int cseq, seq, eventPort, dataPort, ctrlPort; long sessionId, t0, wall0, nano0; string dacp, uuid, mac, localIp; long remote;
    MemoryStream rx = new MemoryStream();
    readonly byte[] aad = new byte[8], hdr = new byte[12];

    public AirPlaySender(string host, int port, int latency) { this.host = host; this.port = port; Latency = latency; }

    class Resp { public int Code; public byte[] Body; public int Seq = -1; }

    // ---- 连接 ----

    // 只取消仍在准备的连接。正在播放的一轮由 Close 正常收尾。
    public void CancelConnect() {
        cancelled = true;
        try { if (tcp != null) tcp.Close(); } catch (Exception) { }
        try { if (evt != null) evt.Close(); } catch (Exception) { }
    }

    public void Connect() {
        byte[] r = new byte[32]; new System.Security.Cryptography.RNGCryptoServiceProvider().GetBytes(r);
        sessionId = BitConverter.ToUInt32(r, 0); remote = BitConverter.ToUInt32(r, 4); seq = BitConverter.ToUInt16(r, 8);
        dacp = BitConverter.ToString(r, 12, 8).Replace("-", ""); mac = BitConverter.ToString(r, 20, 6).Replace("-", ":"); uuid = Guid.NewGuid().ToString().ToUpperInvariant();
        for (int i = 0; i < Backlog; i++) backSeq[i] = -1;
        tcp = new TcpClient(); if (cancelled) throw new OperationCanceledException(); if (!tcp.ConnectAsync(host, port).Wait(6000)) throw new IOException(Words.W("连不上 HomePod", "Can\u2019t reach the HomePod"));
        tcp.NoDelay = true; s = tcp.GetStream(); s.ReadTimeout = 10000; s.WriteTimeout = 5000;
        addr = ((IPEndPoint)tcp.Client.RemoteEndPoint).Address; if (addr.IsIPv4MappedToIPv6) addr = addr.MapToIPv4();
        IPAddress me = ((IPEndPoint)tcp.Client.LocalEndPoint).Address; localIp = (me.IsIPv4MappedToIPv6 ? me.MapToIPv4() : me).ToString();
        audio = Udp(); control = Udp(); timing = Udp();
        wall0 = (DateTime.UtcNow - new DateTime(1900, 1, 1)).Ticks / 10; nano0 = Clock.Nanos(); running = true;
        Spawn(TimingLoop, "timing"); Spawn(ControlLoop, "control"); // HomePod 在 SETUP 过程中就会来对时，必须先开着
        Pair();
        Need(Rtsp("GET", "/info", null, null, false, 10000), "GET /info");
        Resp a = Need(Rtsp("SETUP", Uri(), "application/x-apple-binary-plist", Plist.Encode(SessionBody()), true, 8000), "SETUP session");
        Dict d = Plist.Decode(a.Body) as Dict; eventPort = Num(d, "eventPort");
        if (eventPort > 0) {
            evt = new TcpClient(); if (cancelled) throw new OperationCanceledException(); if (!evt.ConnectAsync(host, eventPort).Wait(5000)) throw new IOException(Words.W("事件通道连不上", "No event channel"));
            evt.NoDelay = true; Spawn(EventLoop, "event");
        }
        Rtsp("RECORD", Uri(), null, null, false, 10000);
        Dict st = new Dict().Put("audioFormat", 0x40000L).Put("audioMode", "default").Put("controlPort", (long)Port(control)).Put("ct", 2L).Put("isMedia", true)
            .Put("latencyMax", (long)Math.Max(88200, Latency)).Put("latencyMin", (long)Math.Min(11025, Latency)).Put("shk", audioKey).Put("spf", (long)Frames).Put("sr", (long)Rate)
            .Put("type", 0x60L).Put("supportsDynamicStreamID", false).Put("streamConnectionID", sessionId);
        a = Need(Rtsp("SETUP", Uri(), "application/x-apple-binary-plist", Plist.Encode(new Dict().Put("streams", new object[] { st })), true, 10000), "SETUP stream");
        d = Plist.Decode(a.Body) as Dict; object[] arr = d == null ? null : d.Get("streams") as object[]; d = arr == null || arr.Length == 0 ? null : arr[0] as Dict;
        dataPort = Num(d, "dataPort"); ctrlPort = Num(d, "controlPort"); if (ctrlPort == 0) ctrlPort = dataPort;
        if (dataPort == 0) throw new IOException(Words.W("HomePod 没给声音端口", "The HomePod gave no port for the sound"));
        Log("HomePod 连上了");
    }

    /// 从现在起第 0 个采样对应 t0（纳秒）
    public void Begin(long t0Nanos, double volumePct) {
        t0 = t0Nanos; Sync(true); SetVolume(volumePct);
        Spawn(SyncLoop, "sync"); Spawn(ReadLoop, "rtsp"); Spawn(FeedbackLoop, "feedback");
    }

    public void Close() {
        bool was = running; running = false;
        // 取消勾选不等卡住的控制通道。空闲时尽量交代正常结束，然后直接关闭。
        if (was && dataPort != 0 && Monitor.TryEnter(wlock)) {
            try { s.WriteTimeout = 100; Send(Req("TEARDOWN", Uri(), null, null, false)); }
            catch (Exception) { }
            finally { Monitor.Exit(wlock); }
        }
        foreach (IDisposable x in new IDisposable[] { tcp, evt, audio, control, timing }) try { if (x != null) x.Dispose(); } catch { }
    }

    void Fail(string why) { if (running && Interlocked.Exchange(ref deadOnce, 1) == 0) { running = false; ThreadPool.QueueUserWorkItem(delegate { Dead(why); }); } }
    void Spawn(ThreadStart f, string name) { new Thread(f) { IsBackground = true, Name = "airplay-" + name, Priority = ThreadPriority.AboveNormal }.Start(); }
    static UdpClient Udp() { UdpClient u = new UdpClient(new IPEndPoint(IPAddress.Any, 0)); try { u.Client.IOControl(unchecked((int)0x9800000C), new byte[4], null); } catch { } u.Client.ReceiveBufferSize = 256 * 1024; u.Client.SendBufferSize = 512 * 1024; return u; } // 忽略 ICMP 不可达
    static int Port(UdpClient u) { return ((IPEndPoint)u.Client.LocalEndPoint).Port; }
    static int Num(Dict d, string k) { object v = d == null ? null : d.Get(k); return v is long ? (int)(long)v : 0; }
    string Uri() { return "rtsp://" + localIp + "/" + sessionId; }
    static Resp Need(Resp r, string what) {
        if (r.Code == 470 || r.Code == 403) throw new Snag("homepod_refused", r.Code == 470 ? Words.W("HomePod 要密码", "The HomePod wants a password") : Words.W("HomePod 只让家里人用", "The HomePod only plays for people of its home"));
        if (r.Code < 200 || r.Code > 299) throw new IOException(what + Words.W(" 被拒：", " refused: ") + r.Code); return r;
    }

    Dict SessionBody() {
        return new Dict().Put("deviceID", mac).Put("sessionUUID", uuid).Put("timingPort", (long)Port(timing)).Put("timingProtocol", "NTP").Put("isMultiSelectAirPlay", true)
            .Put("groupContainsGroupLeader", false).Put("macAddress", mac).Put("model", "iPhone14,3").Put("name", "ZoscSync").Put("osBuildVersion", "20F66").Put("osName", "iPhone OS")
            .Put("osVersion", "16.5").Put("senderSupportsRelay", false).Put("sourceVersion", "690.7.1").Put("statsCollectionEnabled", false);
    }

    void Pair() {
        Dictionary<int, byte[]> m = Tlv.Decode(Need(Post("/pair-setup", Tlv.Encode(0, new byte[] { 0 }, 6, new byte[] { 1 }, 0x13, new byte[] { 0x10 })), Words.W("配对", "Pairing")).Body);
        // 3 刚试太多次、4 连它的太多、5 试的次数到顶、7 正忙：过一会儿就好，照掉线那样再试。别的多半是设置里没放行
        if (m.ContainsKey(7)) { byte why = m[7].Length > 0 ? m[7][0] : (byte)0; string say = Words.W("HomePod 拒绝配对 ", "The HomePod refused to pair ") + why; if (why == 3 || why == 4 || why == 5 || why == 7) throw new IOException(say); throw new Snag("homepod_refused", say); }
        Srp p = new Srp(); byte[] A = p.Start(); p.Process(m[2], m[3]);
        m = Tlv.Decode(Need(Post("/pair-setup", Tlv.Encode(6, new byte[] { 3 }, 3, A, 4, p.Proof)), Words.W("配对", "Pairing")).Body);
        if (m.ContainsKey(7) || !m.ContainsKey(4) || !p.Check(m[4])) throw new IOException(Words.W("HomePod 配对没通过", "Pairing with the HomePod failed"));
        outKey = Kdf.Hkdf("Control-Salt", "Control-Write-Encryption-Key", p.Key); inKey = Kdf.Hkdf("Control-Salt", "Control-Read-Encryption-Key", p.Key);
        evIn = Kdf.Hkdf("Events-Salt", "Events-Write-Encryption-Key", p.Key); evOut = Kdf.Hkdf("Events-Salt", "Events-Read-Encryption-Key", p.Key);
        audioKey = new byte[32]; Array.Copy(p.Key, audioKey, 32); enc = true;
    }

    // ---- 控制通道 ----

    string Common() { return "User-Agent: AirPlay/550.10\r\nDACP-ID: " + dacp + "\r\nActive-Remote: " + remote + "\r\nClient-Instance: " + dacp + "\r\n"; }

    byte[] Req(string method, string uri, string type, byte[] body, bool stream) {
        int c = Interlocked.Increment(ref cseq); int n = body == null ? 0 : body.Length;
        byte[] h = Encoding.ASCII.GetBytes(method + " " + uri + " RTSP/1.0\r\nCSeq: " + c + "\r\n" + Common() + "X-Apple-Client-Name: ZoscSync\r\n" + (stream ? "X-Apple-StreamID: 1\r\n" : "") + (type != null ? "Content-Type: " + type + "\r\n" : "") + (n > 0 || method == "POST" ? "Content-Length: " + n + "\r\n" : "") + "\r\n");
        return Join(h, body);
    }

    static byte[] Join(byte[] a, byte[] b) { if (b == null) return a; byte[] o = new byte[a.Length + b.Length]; a.CopyTo(o, 0); b.CopyTo(o, a.Length); return o; }

    Resp Rtsp(string method, string uri, string type, byte[] body, bool stream, int timeout) {
        byte[] r = Req(method, uri, type, body, stream); int want = cseq; Send(r); return Read(timeout, want);
    }

    Resp Post(string uri, byte[] body) {
        int c = Interlocked.Increment(ref cseq);
        Send(Join(Encoding.ASCII.GetBytes("POST " + uri + " HTTP/1.1\r\nCSeq: " + c + "\r\nConnection: keep-alive\r\nX-Apple-HKP: 4\r\n" + Common() + "X-Apple-Client-Name: ZoscSync\r\nContent-Type: application/octet-stream\r\nContent-Length: " + body.Length + "\r\n\r\n"), body));
        return Read(10000, c);
    }

    void Send(byte[] d) {
        lock (wlock) {
            if (!enc) s.Write(d, 0, d.Length); else outCtr = Seal(s, outKey, outCtr, d);
            s.Flush();
        }
    }

    static long Seal(Stream o, byte[] key, long ctr, byte[] d) {
        for (int p = 0; p < d.Length; p += 1024) { int n = Math.Min(1024, d.Length - p); byte[] l = { (byte)n, (byte)(n >> 8) }; byte[] c = Join(l, Aead.Seal(key, Aead.Nonce(ctr++), d, p, n, l)); o.Write(c, 0, c.Length); }
        return ctr;
    }

    static byte[] Full(Stream i, int n) { byte[] b = new byte[n]; int p = 0; while (p < n) { int r = i.Read(b, p, n - p); if (r <= 0) throw new IOException(Words.W("HomePod 断开了", "The HomePod hung up")); p += r; } return b; }

    Resp Read(int timeout, int want) {
        s.ReadTimeout = timeout;
        while (true) {
            Resp r = Parse(ref rx); if (r != null) { if (want >= 0 && r.Seq >= 0 && r.Seq != want) continue; return r; }
            byte[] d;
            if (enc) { byte[] l = Full(s, 2); d = Aead.Open(inKey, Aead.Nonce(inCtr++), Full(s, (l[0] | l[1] << 8) + 16), l); if (d == null) throw new IOException(Words.W("控制通道解密失败", "Could not decrypt the control channel")); }
            else d = Full(s, 1);
            rx.Write(d, 0, d.Length);
        }
    }

    static Resp Parse(ref MemoryStream m) {
        byte[] b = m.GetBuffer(); int len = (int)m.Length, h = -1;
        for (int i = 0; i + 3 < len; i++) if (b[i] == 13 && b[i + 1] == 10 && b[i + 2] == 13 && b[i + 3] == 10) { h = i; break; }
        if (h < 0) return null;
        string[] lines = Encoding.ASCII.GetString(b, 0, h).Split(new[] { "\r\n" }, StringSplitOptions.None); Resp r = new Resp(); int n = 0;
        string[] f = lines[0].Split(' '); if (f.Length > 1) int.TryParse(f[1], out r.Code);
        foreach (string x in lines) { if (x.StartsWith("Content-Length:", StringComparison.OrdinalIgnoreCase)) int.TryParse(x.Substring(15).Trim(), out n); if (x.StartsWith("CSeq:", StringComparison.OrdinalIgnoreCase)) { int q; if (int.TryParse(x.Substring(5).Trim(), out q)) r.Seq = q; } }
        if (len < h + 4 + n) return null;
        r.Body = new byte[n]; Array.Copy(b, h + 4, r.Body, 0, n);
        MemoryStream rest = new MemoryStream(); rest.Write(b, h + 4 + n, len - h - 4 - n); m = rest; return r;
    }

    void ReadLoop() { while (running) try { Read(5000, -1); } catch (IOException e) { SocketException x = e.InnerException as SocketException; if (x != null && x.SocketErrorCode == SocketError.TimedOut) continue; Fail(e.Message); } catch (Exception e) { Fail(e.Message); } }
    void FeedbackLoop() { while (running) { Thread.Sleep(2000); if (running) try { Send(Req("POST", "/feedback", null, null, false)); } catch (Exception e) { Fail(e.Message); } } }

    public void SetVolume(double pct) {
        double db = pct < 0.5 ? -144 : -30 + 0.3 * Math.Min(100, pct);
        if (running) try { Send(Req("SET_PARAMETER", Uri(), "text/parameters", Encoding.ASCII.GetBytes("volume: " + db.ToString("0.000000", CultureInfo.InvariantCulture)), false)); } catch (Exception e) { Fail(e.Message); }
    }

    void EventLoop() {
        MemoryStream m = new MemoryStream(); Stream e = evt.GetStream();
        try {
            while (running) {
                byte[] l = Full(e, 2); byte[] d = Aead.Open(evIn, Aead.Nonce(evInCtr++), Full(e, (l[0] | l[1] << 8) + 16), l); if (d == null) { Log("事件通道解密失败，不管它"); return; }
                m.Write(d, 0, d.Length); Resp r;
                while ((r = Parse(ref m)) != null) evOutCtr = Seal(e, evOut, evOutCtr, Encoding.ASCII.GetBytes("RTSP/1.0 200 OK\r\nServer: AirTunes/550.10\r\n" + (r.Seq >= 0 ? "CSeq: " + r.Seq + "\r\n" : "") + "\r\n"));
            }
        } catch (Exception x) { Fail(x.Message); }
    }

    // ---- 时间 ----

    ulong Ntp(long nanos) { long us = wall0 + (nanos - nano0) / 1000; return ((ulong)(us / 1000000) << 32) | (((ulong)(us % 1000000) << 32) / 1000000); }
    static void Be(byte[] b, int o, uint v) { b[o] = (byte)(v >> 24); b[o + 1] = (byte)(v >> 16); b[o + 2] = (byte)(v >> 8); b[o + 3] = (byte)v; }

    void TimingLoop() {
        while (running) try {
            IPEndPoint p = null; byte[] q = timing.Receive(ref p); ulong now = Ntp(Clock.Nanos()); if (q.Length < 32) continue;
            byte[] r = new byte[32]; r[0] = q[0]; r[1] = 0xD3; r[3] = 7; Array.Copy(q, 24, r, 8, 8);
            Be(r, 16, (uint)(now >> 32)); Be(r, 20, (uint)now); now = Ntp(Clock.Nanos()); Be(r, 24, (uint)(now >> 32)); Be(r, 28, (uint)now); timing.Send(r, 32, p);
        } catch (Exception) { if (running) Thread.Sleep(50); }
    }

    void ControlLoop() {
        long[] last = new long[Backlog];
        while (running) try {
            IPEndPoint p = null; byte[] q = control.Receive(ref p); if (q.Length < 8 || (q[1] & 0x7F) != 0x55) continue;
            int from = q[4] << 8 | q[5], n = q[6] << 8 | q[7]; LostAsked += n; long now = Clock.Nanos();
            for (int i = 0; i < n && i < 64; i++) {
                int sq = (from + i) & 0xFFFF, k = sq % Backlog; byte[] d; lock (back) d = backSeq[k] == sq ? back[k] : null;
                if (d == null || now - last[k] < 100000000L) continue; last[k] = now;
                byte[] r = new byte[4 + d.Length]; r[0] = 0x80; r[1] = 0xD6; r[2] = (byte)(sq >> 8); r[3] = (byte)sq; d.CopyTo(r, 4); control.Send(r, r.Length, p);
            }
        } catch (Exception) { if (running) Thread.Sleep(50); }
    }

    void SyncLoop() { while (running) { Thread.Sleep(500); try { Sync(false); } catch { } } }

    void Sync(bool first) {
        long n = Interlocked.Read(ref Sent); ulong t = Ntp(t0 + n * 1000000000L / Rate); byte[] p = new byte[20];
        p[0] = (byte)(first ? 0x90 : 0x80); p[1] = 0xD4; p[3] = 7; Be(p, 4, (uint)n); Be(p, 8, (uint)(t >> 32)); Be(p, 12, (uint)t); Be(p, 16, (uint)(n + Latency));
        control.Send(p, 20, new IPEndPoint(addr, ctrlPort));
    }

    // ---- 声音 ----

    /// 正好 352 个立体声采样。包是不压缩的 ALAC 帧：电脑接网线，不差这点带宽
    public void SendFrames(short[] pcm) {
        long n = Sent; byte[] body = Alac(pcm);
        hdr[0] = 0x80; hdr[1] = (byte)(n == 0 ? 0xE0 : 0x60); hdr[2] = (byte)(seq >> 8); hdr[3] = (byte)seq; Be(hdr, 4, (uint)(n + Latency)); Be(hdr, 8, (uint)sessionId);
        Array.Copy(hdr, 4, aad, 0, 8); byte[] nonce = Aead.Nonce(audioCtr++), c = Aead.Seal(audioKey, nonce, body, 0, body.Length, aad);
        byte[] p = new byte[12 + c.Length + 8]; hdr.CopyTo(p, 0); c.CopyTo(p, 12); nonce.CopyTo(p, 12 + c.Length);
        lock (back) { back[seq % Backlog] = p; backSeq[seq % Backlog] = seq; }
        seq = (seq + 1) & 0xFFFF; Interlocked.Add(ref Sent, Frames);
        try { audio.Send(p, p.Length, new IPEndPoint(addr, dataPort)); } catch (Exception e) { if (running) Fail(e.Message); }
    }

    static byte[] Alac(short[] pcm) {
        byte[] o = new byte[(55 + Frames * 32 + 3 + 7) / 8]; int bit = 0;
        Bits(o, ref bit, 1, 3); Bits(o, ref bit, 0, 4); Bits(o, ref bit, 0, 12); Bits(o, ref bit, 1, 1); Bits(o, ref bit, 0, 2); Bits(o, ref bit, 1, 1); Bits(o, ref bit, 0, 16); Bits(o, ref bit, Frames, 16);
        for (int i = 0; i < Frames * 2; i++) Bits(o, ref bit, (ushort)pcm[i], 16);
        Bits(o, ref bit, 7, 3); return o;
    }

    static void Bits(byte[] o, ref int bit, int v, int n) {
        while (n > 0) { int room = 8 - (bit & 7), k = Math.Min(room, n); o[bit >> 3] |= (byte)(((v >> (n - k)) & ((1 << k) - 1)) << (room - k)); bit += k; n -= k; }
    }
}
