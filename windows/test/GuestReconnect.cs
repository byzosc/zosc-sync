// Separate entry point. The default suite uses one ephemeral loopback listener.
// No PCM, capture, playback, host admission UI or persistent preferences.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;

partial class Window {
    // Exercise the same surface and work queue as the app, without opening any audio endpoint.
    internal void CheckStoppedGroup(FakeBox box, string pictures) {
        Action refresh = delegate {
            if (!Work.Do(delegate {}, 2500)) throw new Exception("playback queue timeout");
            Apply(box.Read(), true);
        };
        Action stop = delegate { Press(Act.Only); refresh(); };
        Func<int, ButtonPart> previous = count => Page.Parts.Find(p => p is ButtonPart &&
            p.Name == Words.Format("恢复上次的音箱（{0}）", "Restore previous speakers ({0})", count.ToString())) as ButtonPart;
        Action<string> shot = name => {
            if (pictures == null) return;
            foreach (bool dark in new[] { false, true }) {
                Osc.Dark = dark;
                Redo();
                for (int i = 0; i < 45; i++) Page.Step(16);
                foreach (var part in Page.Parts)
                    if (Cut(part) != "") throw new Exception("clipped replay control " + name);
                Save(Path.Combine(pictures, name + (dark ? "-dark.png" : "-light.png")));
            }
        };
        var devices = new List<Finder.Found> {
            new Finder.Found { Name = "Studio", Model = "AudioAccessory", Host = "a", Port = 1 },
            new Finder.Found { Name = "Studio", Model = "AudioAccessory", Host = "b", Port = 1 }
        };
        try {
            if (pictures != null) { Pane.Sharp(); Page.Zoom = 2; }
            Tall(200);
            Receivers.Discover(devices, null);
            refresh();
            string a = receivers[0].Id, b = receivers[1].Id;
            Tap(receiverRows[a].Home, 34);
            Tap(receiverRows[b].Home, 52);
            go.Click(); refresh();
            if (now.Phase != "on" || !receivers.TrueForAll(x => x.On)) throw new Exception("first start");
            stop();
            if (now.Phase != "off" || receivers.Exists(x => x.On) || extraPlaying != 0)
                throw new Exception("automatic selection after stop");
            shot("previous");
            var restore = previous(2);
            if (restore == null) throw new Exception("no restore action for two still connected speakers before replay");
            restore.Click(); refresh();
            if (now.Phase != "off" || receivers.Exists(x => x.On) || extraPlaying != 2 ||
                receiverRows[a].Home.Volume != 34 || receiverRows[b].Home.Volume != 52 || previous(2) != null)
                throw new Exception("restore must only prepare 34 and 52");
            shot("restored");
            receiverRows[b].Home.ToggleOutput();
            Tap(receiverRows[a].Home, 27);
            restore.Click(); refresh();
            if (extraPlaying != 1 || receiverRows[a].Home.Volume != 27 || receiverRows[b].Home.Selected)
                throw new Exception("old restore overwrote edits");
            go.Click(); refresh();
            if (now.Phase != "on" || !receivers[0].On || receivers[0].Volume != 27 || receivers[1].On)
                throw new Exception("edited replay");
            stop();
            if (previous(1) == null) throw new Exception("disabled speaker returned or selection lost");
            restore.Click(); refresh();
            if (extraPlaying != 0) throw new Exception("old action crossed rounds");
            var one = previous(1);
            Receivers.Discover(new List<Finder.Found> { devices[1] }, null);
            Receivers.Discover(devices, null);
            one.Click(); refresh();
            if (previous(1) != null || extraPlaying != 0 || receivers[0].Id == a)
                throw new Exception("replacement inherited previous registration");
            Tap(receiverRows[b].Home, 32);
            go.Click(); refresh();
            stop();
            one = previous(1);
            if (one == null) throw new Exception("second preview missing");
            if (!Work.Do(delegate { Remote.Do("on"); }, 2500)) throw new Exception("remote start");
            refresh(); one.Click(); refresh();
            if (now.Phase != "on" || receivers.Exists(x => x.On)) throw new Exception("remote inherited preview");
            stop();
            if (previous(1) != null) throw new Exception("old preview resurfaced");
            Console.WriteLine("PASS preview 34/52, edited replay 27/off, stale click, replacement, remote, empty stop");
        } finally {
            box.Off();
            Receivers.Discover(new List<Finder.Found>(), null);
        }
    }

    // 通过真实面板和命令队列提交给模拟混音器，不打开音频设备。
    internal void CheckPreparedOutputs(FakeBox box) {
        Action refresh = delegate {
            if (!Work.Do(delegate {}, 2500)) throw new Exception("start queue");
            Apply(box.Read(), true);
        };
        var devices = new List<Finder.Found> {
            new Finder.Found { Name = "Desk", Model = "AudioAccessory", Host = "a", Port = 1 },
            new Finder.Found { Name = "Desk", Model = "AudioAccessory", Host = "b", Port = 1 }
        };
        try {
            Tall(200);
            Receivers.Discover(devices, null);
            refresh();
            string a = receivers[0].Id, b = receivers[1].Id;
            Tap(receiverRows[a].Home, 38);
            refresh();
            if (receivers.Exists(x => x.On) || !receiverRows[a].Home.Selected || box.Read().Phase != "off")
                throw new Exception("premature join");
            go.Click(); refresh();
            if (now.Phase != "on" || !now.UseSpeaker || !now.UsePod || !receivers[0].On ||
                receivers[0].Volume != 38 || receivers[1].On) throw new Exception("wrong preselection");
            Press(Act.Only); refresh();
            if (now.Phase != "off" || receivers.Exists(x => x.On)) throw new Exception("stop selection");
            go.Click(); refresh();
            if (now.Phase != "on" || receivers.Exists(x => x.On)) throw new Exception("replay selection");
            Press(Act.Only); refresh();
            box.Targets(false, false); refresh();
            Tap(receiverRows[a].Home, 34);
            Tap(receiverRows[b].Home, 52);
            go.Click(); refresh();
            if (!receivers.TrueForAll(x => x.On) || receivers[0].Volume != 34 || receivers[1].Volume != 52 ||
                now.UsePod || now.UseSpeaker) throw new Exception("extras only");
            Press(Act.Only); refresh();
            Tap(receiverRows[a].Home, 41);
            Receivers.Discover(new List<Finder.Found> { devices[1] }, null);
            Receivers.Discover(devices, null);
            go.Click(); refresh();
            if (now.Phase != "off" || receivers[0].Id == a || receivers.Exists(x => x.On)) throw new Exception("stale registration");
            Tap(receiverRows[b].Home, 55);
            if (!Work.Do(delegate { Remote.Do("on"); }, 2500)) throw new Exception("remote start");
            refresh();
            if (now.Phase != "on" || receivers.Exists(x => x.On)) throw new Exception("remote inherited draft");
            Console.WriteLine("PASS staged start 38, stop, replay, extras only 34/52, stale id, remote isolation");
        } finally {
            box.Off();
            Receivers.Discover(new List<Finder.Found>(), null);
        }
    }
    internal void SnapshotGuest(string directory) {
        Pane.Sharp();
        Page.Zoom = 2;
        Tall(200);
        foreach (bool dark in new[] { false, true }) {
            Osc.Dark = dark;
            Redo();
            for (int i = 0; i < 45; i++) Page.Step(16);
            foreach (var part in Page.Parts)
                if (Cut(part) != "") throw new Exception("clipped receiver control");
            Save(Path.Combine(directory, dark ? "guest-dark.png" : "guest-light.png"));
        }
    }
    internal Part GuestHome() {
        Apply(now);
        var stop = Page.Parts.Find(p => p is ButtonPart && p.Name == StopReceiving);
        bool local = Page.Parts.Contains(go) && go.Name == Words.Start;
        bool shortcut = Page.Parts.Exists(p => p is KeyPart && p.Name == MoreSpeakers);
        Console.WriteLine("guest home stop={0} localStart={1} speakersKey={2}", stop != null, local, shortcut);
        if (stop == null || local || !shortcut || !Page.Parts.Contains(guestDisc) ||
            guestDisc.Second != GuestPlayback.Status || Page.Disc.Count != 1)
            throw new Exception("wrong receiver controls");
        return stop;
    }
    internal void CheckIdleHome() {
        Apply(now);
        if (!Page.Parts.Contains(go) || go.Name != Words.Start || Page.Disc.Count != 2 || wish != "")
            throw new Exception("local home not restored");
    }
    internal Action TrayAction(string expected) {
        UpdateTrayCommand();
        if (flip.Text != expected) throw new Exception("wrong tray action");
        return trayCommand;
    }
    internal Action SavedStops() {
        Part previous = GuestHome();
        var trayStop = TrayAction(StopReceiving);
        Page.Parts.Find(p => p is KeyPart && p.Name == MoreSpeakers).Click();
        var detailStop = Page.Parts.Find(p => p is ButtonPart && p.Name == StopReceiving);
        if (detailStop == null || at != At.Receivers) throw new Exception("detail stop");
        Go(Up);
        return delegate { previous.Click(); detailStop.Click(); trayStop(); };
    }
    internal void CheckSpeakerShortcuts() {
        CheckIdleHome();
        int opens = 0;
        using (var menu = TrayMenu(delegate { opens++; })) {
            if (menu.Items.Count != 6 || menu.Items[0].Text != Words.Open || menu.Items[1].Text != Words.Start ||
                menu.Items[2].Text != MoreSpeakers || menu.Items[3].Text != Words.Remote || menu.Items[5].Text != Words.Quit)
                throw new Exception("tray items");
            menu.Items[2].PerformClick();
            if (opens != 1 || at != At.Receivers || Up != At.Main) throw new Exception("tray shortcut");
            menu.Items[2].PerformClick();
            if (Up != At.Main) throw new Exception("recursive navigation");
            Go(Up);
        }
        foreach (string lang in new[] { "zh", "ja", "es", "fr", "en" }) {
            Words.Use(lang);
            Redo();
            var speaker = Page.Parts.Find(p => p is KeyPart && p.Name == MoreSpeakers);
            var gear = Page.Parts.Find(p => p is KeyPart && p.Name == Words.Settings);
            if (speaker == null || gear == null || !speaker.CanFocus || !gear.CanFocus ||
                speaker.At.IntersectsWith(gear.At) || speaker.At.Width < Osc.HitSize ||
                (lang != "en" && StopReceiving == "Stop receiving")) throw new Exception("header keys");
            speaker.Key(System.Windows.Forms.Keys.Enter);
            if (at != At.Receivers || Up != At.Main) throw new Exception("speaker key");
            Go(Up);
        }
        Console.WriteLine("PASS tray items, repeat open, five languages, distinct settings and speakers, keyboard and return");
    }
    // Two full searches, driven at the real window's polling interval.
    // With no test channel this mode only counts rows and never selects one.
    internal void ObserveComputerPage(Func<int, List<Finder.Found>> query, Action<Finder.Found> select) {
        IntPtr hidden = Handle;
        if (query != null) readComputers = query;
        if (select != null) joinComputer = select;
        looking = true;
        Apply(now);
        Page.Parts.Find(p => p is KeyPart && p.Name == MoreSpeakers).Click();
        if (at != At.Receivers || Up != At.Main) throw new Exception("more speakers did not open");
        long start = Ms, previous = 0;
        for (int round = 1; round <= 2; round++) {
            while (nextComputerSearch <= previous && Ms - start < 13000) {
                Thread.Sleep(300);
                System.Windows.Forms.Application.DoEvents();
                Apply(now);
            }
            if (nextComputerSearch <= previous || GuestPlayback.Active) throw new Exception("missing automatic search or unexpected join");
            previous = nextComputerSearch;
            Console.WriteLine("PASS page search {0} after {1} ms, hosts={2} with id={3} automatic joins=0",
                round, Ms - start, computers.Count, computers.FindAll(f => Gate.GoodId(f.HostId)).Count);
            if (select == null) continue;
            if (round == 1 && computers.Count != 0) throw new Exception("late room visible early");
            if (round == 2) {
                if (computers.Count != 1) throw new Exception("late room missing");
                var row = Page.Parts.Find(p => p is RowPart && p.Name == computers[0].Name);
                if (row == null) throw new Exception("missing host row");
                row.Click();
            }
        }
        Go(At.Main);
        looking = false;
    }
}

static class GuestReconnect {
    const string Room = "homesound-test-room", Other = "homesound-room-other";
    const string Bye = "{\"phase\":\"off\",\"bye\":true,\"reason\":\"turned_off\"}";
    const string Waiting = "{\"phase\":\"waiting\"}";

    static void Check(bool ok, string which) { if (!ok) throw new Exception(which); }
    static void Wait(Func<bool> ready, int ms, string which) {
        var timer = Stopwatch.StartNew();
        while (!ready()) { Check(timer.ElapsedMilliseconds < ms, which); Thread.Sleep(10); }
    }
    static string State(string host, string id, bool on) {
        return "{\"phase\":\"off\",\"host\":{\"id\":\"" + host + "\"},\"receivers\":[" +
            (id == null ? "" : "{\"id\":\"" + id + "\",\"on\":" + (on ? "true" : "false") + "}") + "]" +
            (id == null ? "" : ",\"listener\":\"" + id + "\"") + "}";
    }
    static Finder.Found Host(string id) { return new Finder.Found { Name = "Room", HostId = id, Port = 8791 }; }

    static byte[] Answer(params string[] txt) {
        var packet = new List<byte> { 0, 0, 132, 0, 0, 0, 0, 3, 0, 0, 0, 0 };
        Action<string> label = delegate(string name) {
            foreach (var part in name.Split('.')) { packet.Add((byte)part.Length); packet.AddRange(Encoding.ASCII.GetBytes(part)); }
            packet.Add(0);
        };
        const string service = "Room._oscsync._tcp.local";
        label(service);
        packet.AddRange(new byte[] { 0,33,0,1,0,0,0,60,0,15,0,0,0,0,8791 >> 8,8791 & 255 });
        label("x.local");
        label("x.local");
        packet.AddRange(new byte[] { 0,1,0,1,0,0,0,60,0,4 });
        packet.AddRange(IPAddress.Loopback.GetAddressBytes());
        label(service);
        var data = new List<byte>();
        foreach (string field in txt) { data.Add((byte)field.Length); data.AddRange(Encoding.ASCII.GetBytes(field)); }
        packet.AddRange(new byte[] { 0,16,0,1,0,0,0,60,0,(byte)data.Count });
        packet.AddRange(data); return packet.ToArray();
    }
    static void Discovery() {
        var ok = Answer("v=2", "id=" + Room, "os=mac");
        var list = Finder.Digest(new[] { ok, ok }, "_oscsync");
        Check(list.Count == 1 && list[0].HostId == Room && list[0].Port == 8791, "discovery id");
        Check(Finder.Digest(new[] { Answer("v=2") }, "_oscsync")[0].HostId == null, "manual legacy");
        Check(Finder.Digest(new[] { ok, Answer("id=" + Other) }, "_oscsync").Count == 0, "conflicting identity");
        Check(Finder.Digest(new[] { Answer("id=short") }, "_oscsync").Count == 0, "invalid identity");
        Array.Resize(ref ok, ok.Length - 1);
        Check(Finder.Digest(new[] { ok }, "_oscsync").Count == 0, "truncated TXT");
        Console.WriteLine("PASS DNS-SD host id, repeated, legacy, conflict, invalid and truncated TXT");
    }


    // DNS-SD can deliver one record at a time, with independent casing.
    const string Type = "_oscsync._tcp.local", Instance = "Room." + Type;
    static byte[] Labels(params string[] names) {
        var result = new List<byte>();
        foreach (string name in names) {
            var b = Encoding.UTF8.GetBytes(name);
            result.Add((byte)b.Length); result.AddRange(b);
        }
        result.Add(0); return result.ToArray();
    }
    static byte[] Record(string name, byte type, byte[] data, byte ttl = 60) {
        var p = new List<byte> { 0,0,132,0,0,0,0,1,0,0,0,0 };
        p.AddRange(Labels(name.Split('.')));
        p.AddRange(new byte[] { 0,type,0,1,0,0,0,ttl,0,(byte)data.Length });
        p.AddRange(data); return p.ToArray();
    }
    static byte[] Server(string name, string target, byte ttl = 60) {
        var srv = new List<byte> { 0,0,0,0,8791 >> 8,8791 & 255 };
        srv.AddRange(Labels(target, "local"));
        return Record(name, 33, srv.ToArray(), ttl);
    }
    static byte[] Identity(string name, string id) {
        var txt = new List<byte>(Labels("v=2", "id=" + id));
        txt.RemoveAt(txt.Count - 1);
        return Record(name, 16, txt.ToArray());
    }
    static List<Finder.Found> SplitRoom() {
        return Finder.Digest(new[] {
            Server(Instance, "Host"), Identity(Instance.ToUpperInvariant(), Room),
            Record("host.local", 1, IPAddress.Loopback.GetAddressBytes())
        }, "_oscsync");
    }
    static void SeparateAnnouncements() {
        var found = SplitRoom();
        var other = Identity(Instance.ToLowerInvariant(), Other);
        var ok = Answer("v=2", "id=" + Room);
        var bye = Record(Type, 12, Labels(Instance.Split('.')), 0);
        bool identity = found.Count == 1 && found[0].HostId == Room && found[0].Name == "Room";
        bool conflict = Finder.Digest(new[] { ok, other }, "_oscsync").Count == 0;
        bool gone = Finder.Digest(new[] { ok, bye }, "_oscsync").Count == 0;
        bool merged = Finder.Digest(new[] { ok, Server(Instance.ToUpperInvariant(), "x") }, "_oscsync").Count == 1;
        Console.WriteLine("split id={0} conflict ignored={1} goodbye removed={2} single row={3}",
            identity, conflict, gone, merged);
        Check(identity && conflict && gone && merged, "split discovery");
        Check(Finder.Digest(new[] { ok, Server(Instance, "another") }, "_oscsync").Count == 0,
            "ambiguous service target");
        Check(Finder.Digest(new[] { ok, Server(Instance, "another", 0) }, "_oscsync").Count == 1,
            "withdrawal of unrelated target");
    }

    static void Question(byte[] packet, byte type, params string[] labels) {
        byte[] name = Labels(labels);
        Check(packet.Length == name.Length + 16 && packet[5] == 1, "one question");
        for (int i = 0; i < name.Length; i++) Check(packet[12 + i] == name[i], "question label");
        int k = 12 + name.Length;
        Check(packet[k] == 0 && packet[k + 1] == type && packet[k + 2] == 128 && packet[k + 3] == 1, "question type");
    }
    // Answer only follow-up questions. Drop the first reply to each requested
    // type in the mask, as can happen while a computer is waking up.
    static void LossyDiscovery(string service, int loss, int window) {
        string type = service + "._tcp.local", instance = "Room." + type;
        var counts = new Dictionary<int, int> { { 1, 0 }, { 16, 0 }, { 33, 0 } };
        List<Finder.Found> result = null;
        using (var responder = new UdpClient(new IPEndPoint(IPAddress.Loopback, 0))) {
            var endpoint = (IPEndPoint)responder.Client.LocalEndPoint;
            var scan = new Thread(delegate() {
                result = Finder.Scan(window, service, new[] { IPAddress.Loopback }, endpoint);
            }) { IsBackground = true };
            scan.Start();
            while (scan.IsAlive) {
                if (!responder.Client.Poll(20000, SelectMode.SelectRead)) continue;
                IPEndPoint from = null;
                byte[] query = responder.Receive(ref from);
                int kind = query[query.Length - 3];
                byte[] reply;
                if (kind == 12) reply = Record(type, 12, Labels(instance.Split('.')));
                else {
                    int flag = kind == 33 ? 1 : kind == 16 ? 2 : 4;
                    if (++counts[kind] == 1 && (loss & flag) != 0) continue;
                    if (kind == 33) reply = Server(instance, "Room");
                    else if (kind == 16) reply = service == "_oscsync" ? Identity(instance, Room)
                        : Record(instance, 16, Labels("model=AudioAccessory"));
                    else reply = Record("Room.local", 1, new byte[] { 10, 0, 0, 2 });
                }
                responder.Send(reply, reply.Length, from);
            }
            scan.Join();
        }
        bool ready = result.Count == 1 && result[0].Name == "Room" &&
            (service == "_oscsync" ? result[0].HostId == Room : result[0].Model == "AudioAccessory");
        Console.WriteLine("discovery service={0} ms={1} loss={2} SRV={3} TXT={4} A={5} rows={6} identified={7}",
            service, window, loss, counts[33], counts[16], counts[1], result.Count, ready);
        Check(ready, "did not recover the complete device within the original search");
        Check(counts[33] == 1 + (loss & 1) && counts[16] == 1 + ((loss >> 1) & 1) &&
            counts[1] == 1 + ((loss >> 2) & 1), "queried resolved records again");
    }

    static void FollowUp() {
        var scan = new Finder.Browse("_oscsync", null);
        byte[] local = IPAddress.Loopback.GetAddressBytes();
        // One compressed PTR with a literal dot in the instance label.
        var ptr = new List<byte>(Labels("Room.2"));
        ptr.RemoveAt(ptr.Count - 1); ptr.Add(192); ptr.Add(12);
        scan.Read(Record(Type, 12, ptr.ToArray()));
        var q = scan.Missing();
        Check(q.Count == 2, "missing both service and identity");
        Question(q[0], 33, "Room.2", "_oscsync", "_tcp", "local");
        Question(q[1], 16, "Room.2", "_oscsync", "_tcp", "local");
        Check(scan.Missing().Count == 0 && scan.Results().Count == 0, "no question loop or partial row");

        // Respond to PTR, SRV, TXT and A separately, including a compressed hostname.
        scan = new Finder.Browse("_oscsync", null);
        scan.Read(Record(Type, 12, Labels(Instance.Split('.'))));
        Check(scan.Missing().Count == 2, "initial questions");
        scan.Read(Identity(Instance.ToUpperInvariant(), Room));
        var service = new List<byte> { 0,0,0,0,8791 >> 8,8791 & 255,1,(byte)'x',192,
            (byte)(12 + Labels("Room", "_oscsync", "_tcp").Length - 1) };
        scan.Read(Record(Instance, 33, service.ToArray()));
        q = scan.Missing();
        Check(q.Count == 1 && scan.Results().Count == 0, "wait for host address");
        Question(q[0], 1, "x", "local");
        scan.Read(Record("X.local", 1, local));
        var hits = scan.Results();
        Check(hits.Count == 1 && hits[0].HostId == Room && hits[0].Port == 8791 && scan.Missing().Count == 0, "assembled host");
        scan.Read(Record("x.local", 1, local, 0));
        Check(scan.Results().Count == 0, "retired address");
        scan.Read(Record("x.local", 1, local));
        scan.Read(Server(Instance, "x", 0));
        Check(scan.Results().Count == 0, "retired service");
        scan.Read(Answer("id=" + Room));
        Check(scan.Results().Count == 1 && scan.Missing().Count == 0, "returned full host");
        Console.WriteLine("PASS split PTR/SRV/TXT/A, compressed names, dotted label, withdrawal and return");

        // Discard a self address or an unsupported address before ranking candidates.
        byte[] a = { 10,0,0,1 }, b = { 10,0,0,2 };
        scan = new Finder.Browse("_oscsync", new[] { new IPAddress(a) });
        scan.Read(Answer("id=" + Room));
        scan.Read(Record("x.local", 1, a));
        Check(scan.Results().Count == 0 && scan.Missing().Count == 1, "skip self and loopback");
        scan.Read(Record("X.LOCAL", 1, b));
        hits = scan.Results();
        Check(hits.Count == 1 && hits[0].Host == new IPAddress(b).ToString(), "usable address after self");
        scan.Read(Identity(Instance, Room.ToUpperInvariant()));
        Check(scan.Results().Count == 0, "case-sensitive device id");
        Console.WriteLine("PASS usable secondary address, no self, id comparison remains exact");

        var air = new Finder.Browse("_airplay", null);
        const string pod = "Pod._airplay._tcp.local";
        air.Read(Record("X.local", 1, local));
        air.Read(Server(pod, "x"));
        q = air.Missing();
        Check(q.Count == 1, "only missing TXT");
        Question(q[0], 16, "Pod", "_airplay", "_tcp", "local");
        air.Read(Record(pod.ToLowerInvariant(), 16, Labels("model=AudioAccessory")));
        air.Read(Server("Two._airplay._tcp.local", "Y"));
        air.Read(Record("y.local", 1, local));
        hits = air.Results();
        Check(hits.Count == 2 && hits[0].Model == "AudioAccessory" && hits[0].Name == "Pod", "two separate speakers");
        air.Read(Record(Type, 12, Labels(Instance.Split('.'))));
        Check(air.Missing().Count == 1 && air.Results().Count == 2, "no cross-service query");
        air.Read(Record("_airplay._tcp.local", 12, Labels(pod.Split('.')), 0));
        Check(air.Results().Count == 1 && air.Results()[0].Name == "Two", "only remove one");
        Console.WriteLine("PASS out-of-order AirPlay, two distinct rows, one leaves");

        scan = new Finder.Browse("_oscsync", null);
        for (int i = 0; i < 90; i++) scan.Read(Record(Type, 12, Labels("Device" + i, "_oscsync", "_tcp", "local")));
        int queries = 0;
        for (int i = 0; i < 20; i++) { q = scan.Missing(); Check(q.Count <= 8, "batch limit"); queries += q.Count; }
        Check(queries == 128 && scan.Results().Count == 0, "bounded partial replies");
        for (int i = 0; i < 20; i++) {
            q = scan.Missing(400 + i * 60);
            Check(q.Count <= 8, "retry batch limit");
            queries += q.Count;
        }
        Check(queries == 192 && scan.Missing(3000).Count == 0, "shared search budget");
        Console.WriteLine("PASS bounded follow-up, 90 partial services, 64 retained, 8 queries per batch");

        scan = new Finder.Browse("_oscsync", null);
        scan.Read(Record(Type, 12, Labels(Instance.Split('.'))));
        Check(scan.Missing(60).Count == 2 && scan.Missing(359).Count == 0, "respect retry delay");
        scan.Read(Identity(Instance, Room));
        q = scan.Missing(360);
        Check(q.Count == 1, "only unanswered record");
        Question(q[0], 33, "Room", "_oscsync", "_tcp", "local");
        Check(scan.Missing(900).Count == 0, "no third question");
        scan.Read(Server(Instance, "Room"));
        Check(scan.Missing(960).Count == 1, "new address question");
        scan.Read(Record(Type, 12, Labels(Instance.Split('.')), 0));
        Check(scan.Missing(1300).Count == 0, "no retry after goodbye");
        scan = new Finder.Browse("_oscsync", null);
        scan.Read(Server(Instance, "Room"));
        Check(scan.Missing(60).Count == 2, "await address and identity");
        scan.Read(Identity(Instance, Other));
        scan.Read(Identity(Instance, Room));
        Check(scan.Missing(420).Count == 0 && scan.Results().Count == 0, "no retry of conflicting id");
        Console.WriteLine("PASS retry timing, completed records, goodbye, conflicting id and total budget");
    }

    sealed class Link : IDisposable {
        readonly TcpClient peer;
        readonly BinaryReader input;
        public readonly string Key;
        public Link(TcpClient p) {
            peer = p; p.ReceiveTimeout = 2000; p.SendTimeout = 1000;
            input = new BinaryReader(p.GetStream());
            var bytes = new List<byte>();
            for (byte b; (b = input.ReadByte()) != 10; ) { Check(bytes.Count < 200, "hello"); bytes.Add(b); }
            var fields = Encoding.UTF8.GetString(bytes.ToArray()).Split(' ');
            Check(fields.Length >= 5 && fields[0] == "OSCSYNC" && fields[1] == "2" && fields[2] == "0", "listener greeting");
            Key = fields[3];
        }
        public void Send(string line) {
            var data = Encoding.UTF8.GetBytes(line + "\n");
            peer.GetStream().Write(data, 0, data.Length);
        }
        string Command() {
            Check(input.ReadByte() == 2, "only command frames expected");
            int n = input.ReadInt32(); Check(n > 0 && n <= 200, "command length");
            return Encoding.ASCII.GetString(input.ReadBytes(n));
        }
        public void Register(string id, bool on) {
            Send(State(Room, null, false));
            Check(Command() == "listen", "one registration");
            Send(State(Room, id, on));
            Check(Command().StartsWith("clock "), "fresh clock and no route command");
            Check(GuestPlayback.Status == (on ? "Waiting for playback" : "Enable this PC on the host"), "selection leaked");
        }
        public void Closed() {
            Check(peer.GetStream().ReadByte() == -1, "unexpected command");
        }
        public void Dispose() { peer.Close(); }
    }

    sealed class RoomNetwork : GuestPlayback.Network, IDisposable {
        readonly TcpListener listener = new TcpListener(IPAddress.Loopback, 0);
        public int Scans, Calls;
        public Func<int,List<Finder.Found>> Find = delegate { return new List<Finder.Found> { Host(Other), Host(Room) }; };
        public RoomNetwork() { listener.Start(); }
        public override List<Finder.Found> Scan() { return Find(Interlocked.Increment(ref Scans)); }
        public override void Connect(TcpClient socket, Finder.Found computer) {
            Interlocked.Increment(ref Calls);
            Check(computer.HostId == Room, "wrong discovery identity");
            socket.Connect((IPEndPoint)listener.LocalEndpoint);
        }
        public Link Accept(int ms) {
            Wait(delegate { return listener.Pending(); }, ms, "no registration after transport loss");
            return new Link(listener.AcceptTcpClient());
        }
        public Link Start() { GuestPlayback.Join(Host(Room), this); return Accept(2300); }
        public NetSource AcceptHost() {
            Wait(delegate { return listener.Pending(); }, 4000, "missing host");
            var guest = NetSource.Greet(listener.AcceptTcpClient());
            Check(guest != null && guest.Rate == 0, "host expected a listener");
            new Thread(guest.Pump) { IsBackground = true }.Start();
            Wait(delegate { return Receivers.Snapshot().Count == 1 && GuestPlayback.Status == "Enable this PC on the host"; }, 2000, "host missing registration");
            return guest;
        }
        public void Ended(int ms) { Wait(delegate { return !GuestPlayback.Active; }, ms, "listener did not stop"); }
        public void Dispose() { GuestPlayback.Leave(); listener.Stop(); }
    }
    static void Rejoin() {
        using (var net = new RoomNetwork()) {
            net.Find = delegate { var rows = SplitRoom(); rows.Insert(0, Host(Other)); return rows; };
            string key;
            using (var first = net.Start()) { key = first.Key; first.Register("aa012345", true); }
            using (var next = net.Accept(3500)) {
                Check(next.Key == key && net.Calls == 2 && net.Scans == 1, "same listener, same host");
                next.Register("bb987654", false);
                next.Send(Bye); next.Closed();
            }
            net.Ended(700);
        }
        Console.WriteLine("PASS dropped socket, new registration, deselected, bye");
    }
    static void Terminal() {
        foreach (string message in new[] { Bye, Waiting, "{\"errorCode\":\"not_allowed\"}",
                State(Other, "aa012345", true), State(Room, "bb987654", true), "{bad" }) {
            using (var net = new RoomNetwork()) {
                using (var first = net.Start()) { first.Register("aa012345", true); first.Send(message); }
                net.Ended(700); Check(net.Calls == 1 && net.Scans == 0, "unexpected retry");
            }
        }
        using (var net = new RoomNetwork()) {
            using (var first = net.Start()) { first.Send(Waiting); }
            net.Ended(700);
        }
        using (var net = new RoomNetwork()) {
            using (var first = net.Start()) { first.Send(State(Other, null, false)); first.Closed(); }
            net.Ended(700);
        }
        Console.WriteLine("PASS bye, pending, denied, swapped host/registration, malformed, first permission, wrong initial host");
    }
    static void LostAdmission() {
        foreach (string message in new[] { Waiting, State(Other, null, false), Bye }) {
            using (var net = new RoomNetwork()) {
                using (var first = net.Start()) { first.Register("aa012345", true); }
                using (var next = net.Accept(3000)) {
                    next.Send(message);
                    if (message == Waiting)
                        Wait(delegate { return GuestPlayback.Status == "Allow the connection on the host"; }, 600, "new permission");
                    else next.Closed();
                }
                net.Ended(700);
                Check(net.Calls == 2 && net.Scans == 1, "retried after re-approval or host change");
            }
        }
        Console.WriteLine("PASS no third dial after waiting, wrong identity or bye on reconnect");
    }
    static void Cancel() {
        using (var net = new RoomNetwork()) {
            using (var first = net.Start()) { first.Register("aa012345", true); }
            Wait(delegate { return GuestPlayback.Status == "Reconnecting…"; }, 700, "retry status");
            GuestPlayback.Leave();
            Thread.Sleep(1300);
            Check(!GuestPlayback.Active && GuestPlayback.Status == "" && net.Scans == 0 && net.Calls == 1, "retry after stop");
        }
        using (var net = new RoomNetwork())
        using (var entered = new ManualResetEvent(false))
        using (var resume = new ManualResetEvent(false)) {
            net.Find = delegate { entered.Set(); resume.WaitOne(3000); return new List<Finder.Found> { Host(Room) }; };
            using (var first = net.Start()) { first.Register("aa012345", false); }
            Check(entered.WaitOne(2500), "rediscovery");
            GuestPlayback.Leave();
            using (var replacement = net.Start()) {
                replacement.Register("cc012345", false); resume.Set(); Thread.Sleep(300);
                Check(GuestPlayback.Active && net.Calls == 2, "cancelled scan replaced a new session");
                replacement.Send(Bye); replacement.Closed();
            }
            net.Ended(700);
        }
        Console.WriteLine("PASS stop during wait, stop during discovery, immediate replacement");
    }
    static void Limit() {
        using (var net = new RoomNetwork()) {
            net.Find = delegate { return new List<Finder.Found> { Host(Other), Host(null) }; };
            using (var first = net.Start()) { first.Register("aa012345", false); }
            net.Ended(40000);
            Check(net.Scans == 5 && net.Calls == 1, "retry budget or same-name fallback");
        }
        Console.WriteLine("PASS bounded retries, no fallback to same name or unknown identity");
    }
    static void WindowsHost() {
        Store.Set("hostid", Room);
        var box = new FakeBox();
        Remote.Box = box;
        Check(box.Targets(false, false) == null, "disable test outputs");
        using (var net = new RoomNetwork()) {
            GuestPlayback.Join(Host(Room), net);
            var first = net.AcceptHost();
            var old = Receivers.Snapshot()[0];
            first.Close("");
            Check(Receivers.Snapshot().Count == 0, "stale listener during retry");
            var next = net.AcceptHost();
            var fresh = Receivers.Snapshot()[0];
            Check(first.Id == next.Id && fresh.Id != old.Id && !fresh.On && !old.On, "wrong registration");
            GuestPlayback.Leave();
            Wait(delegate { return Receivers.Snapshot().Count == 0 && !next.Alive; }, 2000, "ghost registration");
            Check(box.Read().Phase == "off" && net.Calls == 2, "unexpected connection or playback");
        }
        Console.WriteLine("PASS Windows NetSource: fresh id, off throughout, roster 1/0/1/0");
    }

    // Optional link to a separate, silent test room. The coordinator closes
    // the first connection after it has observed two clock probes.
    sealed class TestChannel : GuestPlayback.Network {
        readonly IPEndPoint room;
        readonly IPAddress local;
        public int Calls, Scans;
        public TestChannel() {
            var args = Console.ReadLine().Split(' ');
            room = new IPEndPoint(IPAddress.Parse(args[0]), int.Parse(args[1]));
            Check(Gate.Kind(room.Address) == 1 && room.Port >= 49152, "ephemeral room required");
            if (args.Length == 3) {
                local = IPAddress.Parse(args[2]);
                Check(Gate.Kind(local) == 1 && !local.Equals(room.Address), "private test interface");
            }
        }
        public override List<Finder.Found> Scan() { return Browse(1100); }
        public List<Finder.Found> Browse(int ms) {
            if (local == null) return SplitRoom();
            var found = Finder.Scan(ms, "_oscsync", new[] { local }, room);
            if (found.Count == 0) return found;
            Check(found.Count == 1 && found[0].Host == room.Address.ToString() && found[0].HostId == Room &&
                found[0].Port == 8791, "split announcements did not resolve the test host");
            Console.WriteLine("PASS split response on private channel, scan " + Interlocked.Increment(ref Scans));
            return found;
        }
        public override void Connect(TcpClient socket, Finder.Found target) {
            Check(target.HostId == Room, "test host");
            socket.Connect(room);
            Interlocked.Increment(ref Calls);
        }
    }
    static void GuestMenu(string directory = null) {
        var log = new List<string>();
        var previous = Remote.Box;
        Remote.Box = new FakeBox { Log = delegate(string line) { lock (log) log.Add(line); } };
        try {
            using (var panel = new Window(true)) panel.CheckSpeakerShortcuts();
            using (var net = new RoomNetwork())
            using (var w = new Window(true)) {
                Action oldStart = w.TrayAction(Words.Start);
                Action stale;
                using (var first = net.Start()) {
                    first.Register("aa012345", false);
                    oldStart();
                    stale = w.SavedStops();
                    if (directory != null) w.SnapshotGuest(directory);
                    first.Send(Bye);
                    first.Closed();
                    net.Ended(800);
                }
                stale();
                w.CheckIdleHome();
                using (var next = net.Start()) {
                    next.Register("bb012345", false);
                    stale();
                    Check(GuestPlayback.Active, "old stop hit a later session");
                    w.GuestHome().Click();
                    next.Closed();
                    net.Ended(800);
                }
                w.CheckIdleHome();
                Console.WriteLine("PASS old start, old home, detail and tray stops ignored, fresh stop restores local home");
                Action stop;
                using (var link = net.Start()) {
                    link.Register("cc012345", true);
                    w.GuestHome();
                    stop = w.TrayAction("Stop receiving");
                }
                Wait(delegate { return GuestPlayback.Status == "Reconnecting…"; }, 900, "missing retry");
                w.GuestHome();
                using (var retry = net.Accept(3500)) {
                    retry.Register("dd012345", false);
                    w.GuestHome();
                    stop();
                    retry.Closed();
                    net.Ended(800);
                }
                w.CheckIdleHome();
                using (var pending = net.Start()) {
                    pending.Send(Waiting);
                    Wait(delegate { return GuestPlayback.Status == "Allow the connection on the host"; }, 800, "approval state");
                    w.GuestHome();
                    w.TrayAction("Stop receiving")();
                    pending.Closed();
                    net.Ended(800);
                }
                w.CheckIdleHome();
                Work.Do(delegate { }, 2500);
                lock (log) Check(log.Count == 0 && !Sync.Wanted, "local command leaked");
                Console.WriteLine("PASS same session tray stop across reconnect, stop during approval, local commands=0");
            }
        } finally { Remote.Box = previous; }
    }
    static void Desktop(bool late) {
        var channel = new TestChannel();
        using (var page = late ? new Window(true) : null) {
            if (late) page.ObserveComputerPage(channel.Browse, f => GuestPlayback.Join(f, channel));
            else GuestPlayback.Join(channel.Scan()[0], channel);
            for (int attempt = 1; attempt <= 2; attempt++) {
                Wait(delegate { return channel.Calls == attempt && GuestPlayback.Status == "Enable this PC on the host"; },
                    10000, "desktop registration");
                if (late) page.GuestHome();
                Console.WriteLine("PASS desktop registration {0} off", attempt);
            }
            Thread.Sleep(1600);
            Check(channel.Scans == 0 || channel.Scans == 2, "unexpected extra discovery");
            Check(GuestPlayback.Active && channel.Calls == 2 && GuestPlayback.Status == "Enable this PC on the host", "desktop status");
            if (late) {
                page.GuestHome().Click();
                Check(!GuestPlayback.Active && !Sync.Wanted, "guest stop changed source");
                page.CheckIdleHome();
                Console.WriteLine("PASS speaker key to home stop, idle restored, no local start");
            } else GuestPlayback.Leave();
        }
    }
    [STAThread] static int Main(string[] args) {
        Store.UseTestProfile(); Words.Use("en");
        try {
            if (args.Length == 1 && args[0] == "staged") {
                var box = new FakeBox { Log = delegate {} };
                Remote.Box = box;
                using (var w = new Window(true)) w.CheckPreparedOutputs(box);
                return 0;
            }
            if ((args.Length == 1 || args.Length == 2) && args[0] == "replay") {
                string pictures = args.Length == 2 ? args[1] : null;
                if (pictures != null) {
                    if (Directory.Exists(pictures)) return 2;
                    Directory.CreateDirectory(pictures);
                    Words.Zh = OscText.Chinese = true;
                }
                var box = new FakeBox { Log = delegate {} };
                Remote.Box = box;
                using (var w = new Window(true)) w.CheckStoppedGroup(box, pictures);
                return 0;
            }
            if (args.Length == 2 && args[0] == "guest-view") {
                if (Directory.Exists(args[1])) throw new Exception("choose a fresh image directory");
                Directory.CreateDirectory(args[1]);
                GuestMenu(args[1]);
                return 0;
            }
            if (args.Length == 1 && args[0] == "guest-menu") { GuestMenu(); return 0; }
            if (args.Length == 2 && args[0] == "loss") {
                LossyDiscovery("_oscsync", int.Parse(args[1]), 1100);
                return 0;
            }
            if (args.Length == 1 && args[0] == "silent-room") { Desktop(false); return 0; }
            if (args.Length == 1 && args[0] == "silent-page") { Desktop(true); return 0; }
            if (args.Length == 1 && args[0] == "discover-page") {
                using (var panel = new Window(true)) panel.ObserveComputerPage(null, null);
                return 0;
            }
            if (args.Length == 1 && args[0] == "discover") {
                var found = Finder.Computers(2300);
                Console.WriteLine("LAN hosts={0} with id={1}", found.Count, found.FindAll(x => Gate.GoodId(x.HostId)).Count);
                return 0;
            }
            if (args.Length != 0) return 2;
            Discovery(); SeparateAnnouncements(); FollowUp();
            LossyDiscovery("_oscsync", 7, 1100);
            LossyDiscovery("_airplay", 7, 1700);
            GuestMenu(); Rejoin(); Terminal(); LostAdmission(); Cancel(); WindowsHost(); Limit();
            return 0;
        } catch (Exception e) {
            Console.WriteLine("FAIL " + (e.GetType() == typeof(Exception) ? e.Message : e.GetType().Name));
            return 1;
        } finally { GuestPlayback.Leave(); }
    }
}
