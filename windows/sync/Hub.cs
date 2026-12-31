// 收手机、Mac 传来的声音和遥控命令。协议见 docs/protocol.md，谁能连见 Gate.cs。
using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;

class NetSource {
    public string Name, Id = ""; public int Rate; // Rate = 0：只遥控，不传声音
    long audioAt;
    public long LastAudioNs { get { return Interlocked.Read(ref audioAt); } }
    public readonly Ring Ring = new Ring(); public volatile bool Alive = true, Listening; public volatile float Level; public volatile string Bye = "";
    readonly TcpClient c; readonly NetworkStream s; readonly object ending = new object(); readonly AutoResetEvent wake = new AutoResetEvent(false); readonly Todo todo; volatile Done done = new Done();
    class Done { public int Acks; public Fault Fault; }
    int stoppingAck;
    Action<NetSource> departed;

    // 安装回调和判断连接是否仍在必须是同一个操作，避免错过刚接入就断开的音源。
    public bool WatchDeparture(Action<NetSource> callback) {
        lock (ending) {
            if (!Alive || Rate == 0 || departed != null) return false;
            departed = callback;
            return true;
        }
    }

    NetSource(TcpClient c) { this.c = c; s = c.GetStream(); todo = new Todo(Obey); }

    /// 读第一行。总共只等 5 秒，一个字一个字磨的不等
    public static NetSource Greet(TcpClient c) { return Greet(c, Clock.Nanos() / 1000000 + 5000); }
    internal static NetSource Greet(TcpClient c, long end) {
        c.NoDelay = true; c.SendTimeout = 3000; c.ReceiveBufferSize = 1 << 18; NetSource n = new NetSource(c); MemoryStream m = new MemoryStream(); int b;
        while (true) { int left = (int)(end - Clock.Nanos() / 1000000); if (left <= 0) return null; c.ReceiveTimeout = left; b = n.s.ReadByte(); if (b == 10) break; if (b < 0 || m.Length >= 200) return null; m.WriteByte((byte)b); }
        string line = Encoding.UTF8.GetString(m.ToArray()).TrimEnd('\r'); bool two = line.StartsWith("OSCSYNC 2 ", StringComparison.Ordinal); string[] a = line.Split(new[] { ' ' }, two ? 5 : 4); int r;
        if (a.Length < (two ? 5 : 4) || a[0] != "OSCSYNC" || (!two && a[1] != "1") || !int.TryParse(a[2], System.Globalization.NumberStyles.None, null, out r) || (r != 0 && (r < 8000 || r > 192000)) || (r == 0 && !two)) return null;
        if (two) { if (!Gate.GoodId(a[3])) return null; n.Id = a[3]; }
        n.Rate = r; n.Name = Gate.Clean(a[a.Length - 1]); c.ReceiveTimeout = r == 0 ? 0 : 10000; return n; // 遥控的平时不说话，不能算超时
    }

    public void Say(string json) { Say(json, false); }
    public void Notify() { wake.Set(); }

    // A panel may be on a separate connection from both the source and the
    // joining speaker. Only signal its existing reporter. Never write to a
    // socket or advance a command ack on the thread changing the room.
    static event Action<bool> panelChange = delegate { };
    internal static void RefreshPanels(bool includeSources) { panelChange(includeSources); }
    void WakePanel(bool includeSources) {
        if (Alive && !Listening && (includeSources || Rate == 0)) wake.Set();
    }

    public void LimitAudioBacklog() { c.SendBufferSize = 16384; }
    public void SayAudio(Receivers.Link link, long at, string json) {
        byte[] o = Encoding.UTF8.GetBytes(json + "\n");
        // 可能在等状态行或对时回包，真正写之前再核对订阅和播放期限。
        lock (s) if (Alive && link.Sink.Active == link && at > Clock.Nanos() / 1000)
            s.Write(o, 0, o.Length);
    }
    void Say(string json, bool last) { byte[] o = Encoding.UTF8.GetBytes(json + "\n"); lock (s) if (Alive || last) s.Write(o, 0, o.Length); } // 再见之后不再说别的
    void Report(int finalAck = 0) {
        Done d = finalAck == 0 ? done : new Done { Acks = finalAck }; // 先取回执，再取执行之后的状态
        Receivers.Link first = Receivers.Pending(this);
        Snap snap = Remote.Box.Read();
        string j = Remote.State(snap);
        Say(j.Substring(0, j.Length - 1) + Receivers.State(this) + ",\"acks\":" + d.Acks
            + (d.Fault == null ? "" : "," + d.Fault.Json) + "}", finalAck != 0);
        if (first != null && !snap.Mute && snap.Phase == "on" && snap.Calibration != "running")
            first.Sink.Announced(first);
    }

    void Command(string cmd, long readUs) {
        // 对时不排 Work，不算命令回执。等到能写整行时再取 t3。
        if (cmd != "clock" && !cmd.StartsWith("clock ", StringComparison.Ordinal)) { todo.Add(cmd); return; }
        long t1;
        if (!Listening || cmd.Length < 7 || !long.TryParse(cmd.Substring(6), System.Globalization.NumberStyles.None,
            System.Globalization.CultureInfo.InvariantCulture, out t1) || t1 < 0) return;
        lock (s) if (Alive && Listening)
            Say("{\"clock\":" + t1 + ",\"t2\":" + readUs + ",\"t3\":" + (Clock.Nanos() / 1000) + "}");
    }

    bool Full(byte[] b, int n) { int p = 0; while (p < n) { int r = s.Read(b, p, n - p); if (r <= 0) return false; p += r; } return true; }

    void ReportLoop() {
        // 报状态的线。报不出去时先等一下再断：对方可能是发完命令就走了，留一会儿让下面把已经到的收完
        // 头一句晚一点点说：有的发完一条命令就走，它走的时候要是还有没读的话，Windows 会把它刚发来的命令也扔掉
        try {
            wake.WaitOne(60);
            panelChange += WakePanel;
            try { while (Alive) { Report(); wake.WaitOne(500); } }
            finally { panelChange -= WakePanel; }
        } catch (Exception) { Thread.Sleep(300); Close(""); }
    }

    /// 一直收到断开为止。这条线只管收，不等别的：等了声音就断
    public void Pump() {
        new Thread(ReportLoop) { IsBackground = true }.Start();
        byte[] h = new byte[5], d = new byte[1 << 16];
        try {
            while (Alive && Full(h, 5)) {
                int n = BitConverter.ToInt32(h, 1); if (n < 0 || n > d.Length || !Full(d, n)) break;
                if (h[0] == 1 && Rate > 0) {
                    float peak = 0; for (int i = 0; i + 3 < n; i += 4) { float l = BitConverter.ToInt16(d, i) / 32768f, r = BitConverter.ToInt16(d, i + 2) / 32768f; Ring.Add(l, r); peak = Math.Max(peak, Math.Max(Math.Abs(l), Math.Abs(r))); }
                    Ring.Commit();
                    if (n >= 4) Interlocked.Exchange(ref audioAt, Clock.Nanos());
                    Level = Math.Max(peak, Level * 0.8f);
                } else if (h[0] == 2) {
                    long readUs = Clock.Nanos() / 1000;
                    Command(Encoding.ASCII.GetString(d, 0, Math.Min(n, 200)), readUs);
                }
            }
        } catch (Exception) { }
        if (Bye != "") Drain(); Close("");
    }

    /// 在 Work 队里做一条命令，做完叫醒报状态的那条线。对方发完就断开的照样做；被这边请走的不做
    void Obey(string cmd, int count, bool lost) {
        if (Bye != "") return;
        int ack = done.Acks + count;
        if (Rate > 0 && cmd.Trim() == "off") stoppingAck = ack;
        Fault f = Remote.Do(cmd, this);
        stoppingAck = 0;
        done = new Done { Acks = ack, Fault = lost ? new Fault("busy", Words.W("命令来得太多，后面的没做", "Too many commands, the last ones were dropped")) : f };
        wake.Set();
    }

    /// why = "" 是对方自己断的。否则是这边要断：在后台说一声再见，关掉发的那一半，再收一秒才真断。
    /// 对方还在发声音时直接断，连接会被重置，再见就丢了，对方会以为是网络问题又连回来
    public void Close(string why, string reason = "turned_off", string code = "") {
        Action<NetSource> notify;
        lock (ending) {
            if (!Alive) return;
            if (why != "") Bye = why;
            Alive = false;
            notify = departed; departed = null;
        }
        bool listener = Listening;
        int ack = reason == "turned_off" ? stoppingAck : 0;
        Receivers.Disconnected(this);
        if (notify != null) notify(this);
        wake.Set();
        if (why == "") { c.Close(); return; }
        new Thread(delegate() {
            // 声源自己要求停播，先回最后一条命令，再发 bye。两行都不阻塞 Work。
            if (ack != 0) try { Report(ack); } catch (Exception) { }
            if (listener) try { Say("{\"flush\":true}", true); } catch (Exception) { }
            try { Say("{\"phase\":\"off\",\"bye\":true,\"reason\":" + Remote.Q(reason) + ",\"message\":" + Remote.Q(why) + (code == "" ? "" : ",\"errorCode\":\"" + code + "\"") + "}", true); c.Client.Shutdown(SocketShutdown.Send); Thread.Sleep(1000); } catch (Exception) { }
            c.Close();
        }) { IsBackground = true }.Start();
    }

    /// 再见说完，把对方还在路上的收掉扔了，直到它也断开
    public void Drain() { byte[] b = new byte[1 << 14]; try { while (s.Read(b, 0, b.Length) > 0) { } } catch (Exception) { } }
}

static class Hub {
    public const int Port = 8791;
    static volatile int bound;
    internal static int Bound { get { return bound; } }
    // 各算各的名额：没允许过的再多，也挡不住允许过的和自己的设备
    static readonly Limit own = new Limit(64, 64), known = new Limit(64, 16); static readonly Lobby lobby = new Lobby(96, 8); static readonly List<NetSource> live = new List<NetSource>();

    /// 等有人在电脑上点「允许」，一边等一边告诉对方
    static bool Admit(NetSource n, string ip) {
        string say, why; int v;
        while ((v = Gate.Check(n.Id, n.Name, n.Rate > 0, ip, "", out say, out why)) == 0) { n.Say(Remote.Waiting(say, why)); Thread.Sleep(500); }
        if (v < 0) { n.Close(say, "not_allowed", why); n.Drain(); } return v > 0;
    }

    static void Serve(TcpClient c, int trust, string ip, Action<NetSource> arrived) {
        object seat = null; Limit room = null; if (trust == 2) { if (!own.Enter(ip)) return; room = own; } else { seat = lobby.Enter(ip, delegate { c.Close(); }); if (seat == null) return; }
        try {
            long end = Clock.Nanos() / 1000000 + 5000;
            if (Web.TryServeShared(c, trust, ip, end)) return;
            NetSource n = null; try { n = NetSource.Greet(c, end); } catch (Exception) { } if (n == null) return;
            if (trust < 2) {
                if (n.Id == "") { n.Close(Words.W("这个版本太旧，更新一下再连", "This version is too old, update it first"), "too_old"); n.Drain(); return; } try { if (!Admit(n, ip)) return; } catch (Exception) { return; }
                if (!known.Enter(ip)) { n.Close(Words.W("这台设备连得太多了", "Too many connections from this device")); n.Drain(); return; } room = known; lobby.Leave(seat); seat = null;
            }
            lock (live) live.Add(n);
            try { if (trust < 2 && !Gate.Known(n.Id)) return; if (n.Rate > 0) arrived(n); n.Pump(); } finally { lock (live) live.Remove(n); }
        } finally { if (room != null) room.Leave(ip); if (seat != null) lobby.Leave(seat); }
    }

    /// 收回允许的时候，把它正开着的连接也断掉
    static void Drop(string id) {
        Receivers.Forget(id);
        List<NetSource> l;
        lock (live) l = live.FindAll(delegate(NetSource n) { return n.Id == id; });
        foreach (NetSource n in l) n.Close(Words.W("电脑上收回了允许", "The computer has taken the permission back"), "not_allowed");
    }

    /// arrived 在收声音之前调用，里面把引擎接上（只遥控的不调）。返回真正用的端口
    public static int Listen(int port, Action<NetSource> arrived) {
        return Listen(IPAddress.Any, port, arrived);
    }
    internal static int Listen(IPAddress bind, int port, Action<NetSource> arrived) {
        TcpListener l = new TcpListener(bind, port); l.Start(); Gate.Forgotten += Drop;
        new Thread(delegate() {
            while (true) {
                TcpClient c; int trust; string ip; try { c = l.AcceptTcpClient(); } catch (Exception) { Thread.Sleep(300); continue; }
                try { trust = Gate.Trust(c.Client.RemoteEndPoint, c.Client.LocalEndPoint); ip = ((IPEndPoint)c.Client.RemoteEndPoint).Address.ToString(); } catch (Exception) { c.Close(); continue; }
                if (trust == 0) { c.Close(); continue; }
                Thread w = new Thread(delegate() { try { Serve(c, trust, ip, arrived); } catch (Exception e) { Store.Log("连接出错：" + e.Message); } finally { c.Close(); } }, 1 << 18) { IsBackground = true, Priority = ThreadPriority.AboveNormal };
                w.SetApartmentState(ApartmentState.MTA); w.Start();
            }
        }) { IsBackground = true }.Start();
        bound = ((IPEndPoint)l.LocalEndpoint).Port;
        return bound;
    }
}
