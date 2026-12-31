// 直接控制发送线程何时取包。时间是模拟时钟，不依赖系统调度或真实声卡。
using System;
using System.Collections.Generic;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;

static class ReceiverQueueTest {
    static Receivers.Packet Packet(long index) {
        long frame = index * MainMix.Frames;
        return new Receivers.Packet { Stream = 1, Frame = frame,
            At = MainMix.HeardUs(0, frame, 22050, 250) };
    }

    static void Check(bool ok, string message) {
        if (!ok) throw new Exception(message);
    }

    static void WaitFor(Func<bool> ready, string message) {
        for (int i = 0; i < 400 && !ready(); i++) Thread.Sleep(5);
        Check(ready(), message);
    }

    static void MultiplePods() {
        Finder.Found a = new Finder.Found { Name = "A", Model = "AudioAccessory", Host = "a", Port = 1 };
        Finder.Found b = new Finder.Found { Name = "B", Model = "AudioAccessory", Host = "b", Port = 1 };
        Finder.Found c = new Finder.Found { Name = "C", Model = "AudioAccessory", Host = "c", Port = 1 };
        Finder.Found other = new Finder.Found { Name = "D", Model = "Computer", Host = "d", Port = 1 };
        List<Finder.Found> all = new List<Finder.Found> { a, b, c, other, b };
        Receivers.Discover(all, a);
        List<Receivers.Entry> extra = Receivers.Snapshot();
        Check(extra.Count == 2 && extra[0].Name == "B" && extra[1].Name == "C", "不能重复连接主音箱或电脑");
        string id = extra[0].Id, second = extra[1].Id;
        Engine owner = new Engine(null) { Latency = 11025 };
        Receivers.Start(null, owner, false);
        Check(AirPlaySender.Opened == 0 && Receivers.For(owner) == null, "只发现不能连接");
        Check(Receivers.Command(null, new[] { "receiver", id, "1" }) != null, "没有权限不能播放");
        Check(Receivers.Local("rvol " + id + " 21") == null && Receivers.Local("receiver " + id + " 1") == null, "可以加入");
        WaitFor(delegate { return AirPlaySender.Opened == 1; }, "没有连上");
        long start = Clock.Nanos();
        short[] data = new short[704];
        // Opened marks the start of the handshake. The sender may pick up a
        // later packet first. Never re-offer the same frame while it wakes up.
        var offered = new List<long>();
        Action send = delegate {
            long frame = MainMix.Rate + offered.Count * MainMix.Frames;
            offered.Add(start + frame * 1000000000L / MainMix.Rate);
            Receivers.For(owner).Send(frame, MainMix.HeardUs(start, frame, owner.Latency, 250), data, start);
        };
        while (offered.Count < 60 && Thread.VolatileRead(ref AirPlaySender.Sent) == 0) {
            send();
            Thread.Sleep(12);
        }
        int first = offered.IndexOf(Interlocked.Read(ref AirPlaySender.First));
        Check(first >= 0 && AirPlaySender.Volume == 21, "同一时间线，独立音量");
        WaitFor(delegate { return Thread.VolatileRead(ref AirPlaySender.Sent) == offered.Count - first; },
                "已连接的音箱没有收到连续的音频帧");
        AirPlaySender.Fail = true;
        Receivers.Local("receiver " + second + " 1");
        WaitFor(delegate { return !Receivers.Snapshot()[1].On; }, "失败应撤下自己的勾选");
        Check(Receivers.Snapshot()[0].On, "其他音箱不受影响");
        send();
        WaitFor(delegate { return Thread.VolatileRead(ref AirPlaySender.Sent) == offered.Count - first; },
                "一路连接失败后另一路仍须继续收帧");
        AirPlaySender.Fail = false;
        Receivers.Local("receiver " + second + " 1");
        WaitFor(delegate { return AirPlaySender.Opened == 3; }, "多路");
        Receivers.Pause(owner, true);
        Check(Receivers.For(owner) == null, "静音仍发声");
        Receivers.Local("receiver " + second + " 0");
        Receivers.Pause(owner, false);
        WaitFor(delegate { return AirPlaySender.Opened == 4; }, "恢复时只开选中的那一只");
        Receivers.Discover(all, b);
        Check(Receivers.Local("receiver " + id + " 1") != null && Receivers.For(owner) == null, "切换主音箱后原编号失效");
        Receivers.Local("receiver " + second + " 1");
        Receivers.Source(null);
        Check(!Receivers.Snapshot().Exists(delegate(Receivers.Entry e) { return e.On; }), "换声源要取消勾选");
        Receivers.Discover(new List<Finder.Found>(), null);
    }

    static void DelayedDelivery() {
        TimedSpeaker q = new TimedSpeaker();
        byte[] pcm = new byte[1408]; pcm[1] = 32; pcm[3] = 192;
        float[] samples = new float[8];
        Check(q.Probe(1000, 3100, 3100, 1200) && q.Probe(2050, 4150, 4150, 2250), "initial clock");
        Check(q.Push(1, 0, 252000, pcm, 4000), "queued");
        Check(q.Probe(9000, 11100, 11100, 67000), "one slow reply");
        Check(q.Fill(250000000, 48000, 2, 4, samples) && samples[0] == 0.25f && samples[1] == -0.5f,
              "a delayed clock reply must not flush queued PCM");
        Check(q.Probe(300000, 702100, 702100, 300200), "real clock jump");
        Check(!q.Push(1, 352, 712000, pcm, 300300), "wait for clock after real jump");
        var outbox = new Receivers.Outbox();
        for (int j = 0; j < 24; ++j) outbox.Offer(Packet(j));
        for (int j = 0; j < 24; ++j) {
            var p = outbox.Take(200000);
            Check(p != null && p.Frame == j * MainMix.Frames, "200 ms stall lost a playable packet");
        }
    }

    static NetSource Open(TcpListener server, List<TcpClient> sockets, string id, int rate) {
        TcpClient c = new TcpClient();
        sockets.Add(c);
        c.Connect((IPEndPoint)server.LocalEndpoint);
        var hello = Encoding.ASCII.GetBytes("OSCSYNC 2 " + rate + " " + id + " Desk\n");
        c.GetStream().Write(hello, 0, hello.Length);
        var n = NetSource.Greet(server.AcceptTcpClient());
        if (rate == 0) Check(Receivers.Command(n, new[] { "listen" }) == null, "登记失败");
        return n;
    }
    static void RememberedRoom() {
        Store.UseTestProfile();
        var server = new TcpListener(IPAddress.Loopback, 0);
        var sockets = new List<TcpClient>();
        string id = Guid.NewGuid().ToString("N"), host = Guid.NewGuid().ToString("N");
        Store.Set("trust." + id, "test");
        Store.Set("trust." + host, "test");
        server.Start();
        try {
            var peer = Open(server, sockets, id, 0);
            var src = Open(server, sockets, host, 44100);
            string handle = Receivers.Snapshot()[0].Id;
            var draft = new Dictionary<string, int> { { handle, 37 } };
            Receivers.Source(null);
            var session = new object();
            Receivers.Start(null, session, false, draft);
            var staged = Receivers.Snapshot()[0];
            Check(staged.On && staged.Volume == 37 && Receivers.For(session) != null, "预选登记在本机开始时加入");
            Check(Receivers.Local("receiver " + handle + " 0") == null && Work.Do(delegate {}, 2000), "关闭预选接收端");
            Receivers.Source(src);
            Receivers.Start(src, new object(), false, draft);
            Check(!Receivers.Snapshot()[0].On && Receivers.For(session) == null, "网络音源不能继承本地预选");
            Console.WriteLine("PASS selected listener at 37, network source isolated");
            Check(Receivers.Local("rvol " + handle + " 42") == null && Receivers.Local("receiver " + handle + " 1") == null, "开启音箱");
            Check(Work.Do(delegate {}, 2000) && Store.Under("room.").Count == 1, "保存音量");
            Receivers.Source(null);
            Receivers.Start(null, new object(), false);
            Check(Receivers.Snapshot()[0].RecallLevel == 0, "换源不展示");
            Receivers.Source(src);
            Receivers.Start(src, new object(), false);
            var before = Receivers.Snapshot();
            Check(!before[0].On && before[0].RecallLevel == 42, "只预览不播放");
            peer.Close("");
            var other = Open(server, sockets, Guid.NewGuid().ToString("N"), 0);
            Check(Receivers.Snapshot()[0].RecallLevel == 0, "同名不继承");
            other.Close("");
            peer = Open(server, sockets, id, 0);
            Check(Receivers.Recall(before) == 0, "旧登记不可恢复");
            var duplicate = Open(server, sockets, id, 0);
            Check(Receivers.Snapshot().TrueForAll(e => e.RecallLevel == 0), "身份重复不预览");
            duplicate.Close("");
            var preview = Receivers.Snapshot();
            Check(Receivers.Recall(preview) == 1 && Receivers.Snapshot()[0].Volume == 42, "明确确认才恢复");
            Check(Receivers.Recall(preview) == 0, "不能重复确认");
            Check(Receivers.Local("receiver " + preview[0].Id + " 0") == null && Work.Do(delegate {}, 2000)
                && Store.Under("room.").Count == 0, "明确关闭就忘记");
            Receivers.Local("receiver " + preview[0].Id + " 1");
            Receivers.Source(null);
            Receivers.Source(src);
            Receivers.Start(src, new object(), false);
            preview = Receivers.Snapshot();
            Check(preview[0].RecallLevel == 42, "再次保存");
            Check(Work.Do(delegate {}, 2000) && Store.Under("room.").Count == 1, "撤销之前已落盘");
            Receivers.Forget(host);
            Check(Work.Do(delegate {}, 2000) && Store.Under("room.").Count == 0 &&
                Receivers.Recall(preview) == 0, "撤销音源后清空已落盘记录");
            Check(Receivers.Local("receiver " + preview[0].Id + " 1") == null, "再次明确选择");
            Check(Work.Do(delegate {}, 2000) && Store.Under("room.").Count == 1, "接收端撤权前保存");
            Store.Set("room.local.unrelated", 28);
            Receivers.Forget(id);
            Check(Store.Under("room.").Count == 1 && Store.Get("room.local.unrelated", "") == "28",
                "撤销接收端不误删其他设置");
            peer.Close(""); src.Close("");
            Console.WriteLine("复播、重登、同名、撤权和单路移除通过");
        } finally {
            Receivers.Source(null);
            server.Stop();
            foreach (var s in sockets) s.Close();
        }
    }

    // Real Sync lifecycle with a loopback listener and the in-memory endpoints from fakes.cs.
    static void LocalPreview() {
        Store.UseTestProfile();
        var local = new Endpoint { Id = "usb", Name = "USB" };
        Endpoint.Devs.Add(local);
        Endpoint.Devs.Add(new Endpoint { Id = "steam", Name = "Steam Streaming Speakers" });
        Endpoint.Force(local);
        var server = new TcpListener(IPAddress.Loopback, 0);
        var sockets = new List<TcpClient>();
        string id = Guid.NewGuid().ToString("N");
        Store.Set("trust." + id, "test");
        server.Start();
        try {
            Check(Sync.SetTargets(true, false) == null, "primary selection");
            var peer = Open(server, sockets, id, 0);
            string handle = Receivers.Snapshot()[0].Id;
            Action<int> play = level => {
                var selected = new Dictionary<string, int> { { handle, level } };
                Check(Work.Do(delegate { Sync.TurnOn(selected); }, 2000), "start");
                WaitFor(() => Sync.Phase == "on" && Receivers.Snapshot()[0].On, "local start");
            };
            Action stop = delegate {
                Check(Work.Do(delegate { Sync.TurnOff(""); }, 2000), "stop");
                Check(!Sync.Wanted && Engine.Alive == 0 && !Receivers.Snapshot()[0].On, "stopped");
            };
            play(31);
            Check(Receivers.Local("rvol " + handle + " 46") == null, "live level");
            stop();
            var previous = Receivers.Snapshot();
            Check(previous[0].RecallLevel == 46 && Receivers.Recall(previous) == 0, "preview cannot route");
            play(previous[0].RecallLevel);
            Check(Receivers.Snapshot()[0].Volume == 46 && Receivers.Recall(previous) == 0, "replay volume");
            Check(Receivers.Local("receiver " + handle + " 0") == null, "disable");
            stop();
            Check(Receivers.Snapshot()[0].RecallLevel == 0, "explicit removal");
            play(32);
            stop();
            Receivers.Forget(id);
            Check(Receivers.Snapshot()[0].RecallLevel == 0, "withdrawn preview");
            play(35);
            stop();
            peer.Close("");
            peer = Open(server, sockets, id, 0);
            var rejoined = Receivers.Snapshot();
            Check(rejoined.Count == 1 && rejoined[0].Id != handle && rejoined[0].RecallLevel == 0,
                "new registration must not inherit idle preview");
            peer.Close("");
            Console.WriteLine("PASS Sync local stop, listener 31 to 46, replay, off, forget, same identity rejoin");
        } finally {
            if (Sync.Wanted) Sync.TurnOff("");
            server.Stop();
            foreach (var socket in sockets) socket.Close();
        }
    }

    public static void Run() {
        RememberedRoom();
        DelayedDelivery();
        MultiplePods();
        Receivers.Outbox box = new Receivers.Outbox();
        // 上一包 218944，写线程晚醒两包后必须依次交出 219296、219648、220000。
        box.Offer(Packet(622));
        Receivers.Packet prev = box.Take(0);
        Check(prev.Frame == 218944, "首帧");
        long i = 623;
        for (int round = 0; round < 500; round++) {
            int count = round == 0 ? 3 : 1 + round % Receivers.Outbox.Capacity;
            for (int j = 0; j < count; j++) box.Offer(Packet(i++));
            long now = Packet(i - 1).At - 750000;
            for (int j = 0; j < count; j++) {
                Receivers.Packet next = box.Take(now);
                Check(next != null && next.Stream == prev.Stream && next.Frame == prev.Frame + MainMix.Frames,
                    "短暂停顿跳帧");
                long step = next.At - prev.At;
                Check(step == 7981 || step == 7982, "短暂停顿时间戳不连续");
                prev = next;
            }
            Check(box.Take(now) == null, "重复发包");
        }
        box.Offer(Packet(i)); box.Offer(Packet(i + 1)); box.Offer(Packet(i + 2));
        Check(box.Take(Packet(i + 1).At).Frame == Packet(i + 2).Frame, "不能补发过期包");
        i += 3;
        for (int j = 0; j < Receivers.Outbox.Capacity * 20; j++) box.Offer(Packet(i++));
        Check(box.Take(0).Frame == Packet(i - 1).Frame && box.Take(0) == null, "长时间堵塞后不能追发积压");
        Console.WriteLine("三包积压、500 轮短暂停顿、过期丢弃和超限恢复通过");
        LocalPreview();
    }
}
