// Isolated Windows regression. Only ephemeral loopback listeners and FakeBox.
// Never send a request to the socket that represents the conflicting service.
using System;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;
using System.Windows.Forms;
using System.Collections.Generic;

partial class Window {
    // Drive the real page and its posted completion on a hidden WinForms handle.
    // Supply only synthetic discovery records. Joining must never touch a socket.
    void FinishSearch() {
        long end = Ms + 4200;
        while (findingComputers && Ms < end) { Application.DoEvents(); Thread.Sleep(5); }
        WebConflict.Check(!findingComputers, "search did not finish");
    }
    RowPart ComputerRow(string name) {
        return Page.Parts.Find(p => p is RowPart && p.Name == name) as RowPart;
    }
    internal void TestSpeakerPage() {
        IntPtr handle = Handle;
        var a = new Finder.Found { Name = "Desk", HostId = "aaaaaaaaaaaa1111", Host = "one", Port = 8791 };
        var b = new Finder.Found { Name = "Desk", HostId = "bbbbbbbbbbbb1111", Host = "two", Port = 8791 };
        var c = new Finder.Found { Name = "Other", HostId = "cccccccccccc2222", Host = "three", Port = 8791 };
        var legacy = new Finder.Found { Name = "Older", Host = "old", Port = 8791 };
        int calls = 0, joins = 0;
        Finder.Found choice = null;
        Finder.Found[] results = new Finder.Found[0];
        joinComputer = delegate(Finder.Found f) { choice = f; joins++; };
        readComputers = delegate(int ms) {
            var snapshot = results;
            Interlocked.Increment(ref calls);
            if (snapshot == null) throw new IOException();
            return new List<Finder.Found>(snapshot);
        };
        looking = true;
        Go(At.Settings);
        WebConflict.Check(!findingComputers, "scanning outside page");
        ComputerRow(MoreSpeakers).Click();
        Apply(now);
        WebConflict.Check(findingComputers, "no host search on entering More speakers");
        FinishSearch();
        for (int i = 0; i < 15; i++) Apply(now);
        WebConflict.Check(calls == 1 && !findingComputers && computers.Count == 0 && nextComputerSearch > Ms,
            "empty result caused tight loop");
        WebConflict.Check(Page.Parts.Exists(p => p is TextPart && p.Name.Contains("Other devices may play here")),
            "missing Mac settings hint");
        results = new[] { a, c, a };
        nextComputerSearch = Ms;
        Apply(now);
        FinishSearch();
        RowPart desk = ComputerRow("Desk");
        WebConflict.Check(calls == 2 && desk != null && computers.Count == 2 && joins == 0, "late arrival or duplicate");
        results = new[] { c, a };
        nextComputerSearch = Ms;
        Apply(now);
        WebConflict.Check(ComputerRow("Desk") == desk, "row blank during poll");
        FinishSearch();
        WebConflict.Check(ComputerRow("Desk") == desk, "row rebuilt on reordered identical results");
        results = new[] { b };
        Page.Parts.Find(p => p is ButtonPart && p.Name == Words.Search).Click();
        FinishSearch();
        desk.Click();
        WebConflict.Check(calls == 4 && joins == 0 && computers.Count == 1 && ComputerRow("Other") == null &&
            ComputerRow("Desk") != desk, "stale click joined replacement");
        Console.WriteLine("PASS speaker page opens, empty hint, delayed host, single row, stable refresh and manual retry");

        results = new[] { a, b, legacy };
        nextComputerSearch = Ms;
        Apply(now);
        FinishSearch();
        WebConflict.Check(ComputerRow("a1111 · Desk") != null && ComputerRow("b1111 · Desk") != null &&
            ComputerRow("Older") != null, "same names or missing legacy row");
        desk = ComputerRow("a1111 · Desk");
        nextComputerSearch = Ms;
        Apply(now);
        WebConflict.Check(SpinWait.SpinUntil(() => Thread.VolatileRead(ref calls) == 6, 2000), "pending old scan");
        TestNetworkChange();
        desk.Click();
        // The completed result from the old network must not reappear.
        results = new[] { c };
        Apply(now);
        WebConflict.Check(computers.Count == 0, "network change retained a row");
        FinishSearch();
        WebConflict.Check(calls == 7 && ComputerRow("Other") != null && ComputerRow("Older") == null &&
            joins == 0, "stale network result or duplicate query");
        desk = ComputerRow("Other");
        results = new[] { a };
        nextComputerSearch = Ms;
        Apply(now);
        Go(At.Settings);
        desk.Click();
        FinishSearch();
        WebConflict.Check(calls == 8 && joins == 0 && computers.Count == 0, "page exit");
        Go(At.Receivers);
        OnVisibleChanged(EventArgs.Empty);
        FinishSearch();
        WebConflict.Check(!looking && calls == 9 && computers.Count == 0, "hidden window accepted result");
        Console.WriteLine("PASS distinct identities, legacy, network switch during scan, navigation and hide reject stale clicks");

        looking = true;
        Apply(now);
        now.Phase = "on";
        Apply(now);
        FinishSearch();
        WebConflict.Check(calls == 10 && computers.Count == 0 && joins == 0, "search survived start");
        results = null;
        now.Phase = "off";
        Apply(now);
        FinishSearch();
        WebConflict.Check(calls == 11 && computers.Count == 0 && joins == 0, "scan error");
        results = new[] { b };
        nextComputerSearch = Ms;
        Apply(now);
        FinishSearch();
        desk = ComputerRow("Desk");
        WebConflict.Check(calls == 12 && desk != null && !GuestPlayback.Active && joins == 0, "unexpected auto-join");
        desk.Click();
        desk.Click();
        Go(At.Main);
        FinishSearch();
        WebConflict.Check(joins == 1 && choice == b && !GuestPlayback.Active && !Sync.Wanted, "manual selection");
        Console.WriteLine("PASS stop, failed scan, recovery and explicit selection only, automatic joins=0");
    }
    internal void OpenTestRemote() {
        localUrl = delegate { throw new Exception("requested a URL before bind"); };
        tailUrl = localUrl;
        Go(At.Scan);
    }
    internal void TestAddress(bool lan, bool secondary) {
        localUrl = delegate { return lan ? WebConflict.Origin(Web.Bound) : ""; };
        tailUrl = delegate { return secondary ? WebConflict.Origin(Web.Bound) : ""; };
    }
    internal void TestNetworkChange() { AddressChanged(null, EventArgs.Empty); }
    internal void RefreshTestRemote() {
        var button = Page.Parts.Find(p => p is ButtonPart && p.Name == Words.RefreshCode) as ButtonPart;
        WebConflict.Check(button != null && button.Enabled, "missing manual refresh");
        button.Click();
    }
    internal void CloseTestRemote() { Go(At.Settings); }
    internal Part CheckRemote(int urlPort, bool code, string note) {
        Apply(now);
        Part qr = null;
        int urls = 0;
        bool matched = note == null;
        foreach (Part p in Page.Parts) {
            if (p is DrawnPart && p.Name == Words.Remote) qr = p;
            if (string.IsNullOrEmpty(p.Name)) continue;
            if (note != null && p.Name.Contains(note)) matched = true;
            if (!p.Name.Contains("http://")) continue;
            WebConflict.Check(urlPort != 0 && p.Name == Words.TypeNote("\n" + WebConflict.Origin(urlPort)), "wrong advertised URL");
            urls++;
        }
        WebConflict.Check(matched && urls == (urlPort == 0 ? 0 : 1), "wrong remote page");
        WebConflict.Check((qr != null) == code && Gate.KeyGood == code, "QR lifetime");
        return qr;
    }
}

static class WebConflict {
    static readonly IPAddress Here = IPAddress.Loopback;
    static readonly string Browser = Guid.NewGuid().ToString("N");
    internal static string Origin(int port) { return "http://" + Here + ":" + port; }
    internal static void Check(bool ok, string step) { if (!ok) throw new Exception(step); }

    static TcpClient Open(int port) {
        var c = new TcpClient { ReceiveTimeout = 3500, SendTimeout = 2500, NoDelay = true };
        c.Connect(Here, port);
        return c;
    }
    static void Write(Stream stream, string text) {
        byte[] bytes = Encoding.ASCII.GetBytes(text);
        // Deliberate split of the first byte from the rest of the greeting.
        stream.WriteByte(bytes[0]);
        Thread.Sleep(8);
        stream.Write(bytes, 1, bytes.Length - 1);
    }
    static string Request(int port, string path, int expected, string command = null, bool identity = true, int hostPort = 0) {
        using (var client = Open(port)) {
            var wire = client.GetStream();
            string host = Here + ":" + (hostPort == 0 ? port : hostPort);
            string message = (command == null ? "GET " : "POST ") + path + " HTTP/1.1\r\nHost: " + host + "\r\n";
            if (identity) message += "X-OscSync-Id: " + Browser + "\r\n";
            if (command != null) message += "Content-Length: " + command.Length + "\r\n";
            Write(wire, message + "\r\n" + command);
            string answer = new StreamReader(wire, Encoding.UTF8).ReadToEnd();
            Check(answer.StartsWith("HTTP/1.1 " + expected + " "), "unexpected HTTP status for " + path);
            return answer;
        }
    }
    static void AwaitPair(StreamReader reader, string pair) {
        for (int i = 0; i < 6; i++) {
            string line = reader.ReadLine();
            Check(line != null && line.Contains("\"phase\":\"off\""), "native stream lost");
            if (line.Contains(pair)) return;
        }
        throw new Exception("target state not observed by native remote");
    }
    static void Change(Stream stream, string command) {
        var data = Encoding.ASCII.GetBytes(command);
        stream.Write(new byte[] { 2, (byte)data.Length, 0, 0, 0 }, 0, 5);
        stream.Write(data, 0, data.Length);
    }
    static void Admission(int port) {
        Request(port, "/api/state", 400, null, false);
        Gate.Newcomers = false;
        Gate.Strict = true;
        try {
            Request(port, "/api/state", 403);
            Request(port, "/api/do", 403, "targets 0 0");
            Check(Gate.Allowed().Count == 0 && !Gate.Known(Browser), "permission appeared");
            Check(Remote.Box.Read().UseSpeaker, "refused command applied");
        } finally { Gate.Strict = false; }
    }
    static void CheckAddresses(int expected) {
        int count = 0;
        foreach (string url in new[] { Web.Near(), Web.Tail() }) {
            if (url == "") continue;
            Check(new Uri(url).Port == expected, "URL advertised a different service");
            count++;
        }
        Console.WriteLine("PASS active network URLs using selected port: " + count);
    }
    static void Normal() {
        SocketError error;
        int hub = Hub.Listen(Here, 0, delegate { throw new Exception("no source"); });
        Check(Web.TryPrimary(Here, 0, out error) && Web.Bound != hub && !Web.Sharing, "normal ports");
        Request(Web.Bound, "/", 200);
        Request(Web.Bound, "/api/state", 200);
        Admission(Web.Bound);
        using (var client = Open(hub)) {
            var wire = client.GetStream();
            Write(wire, "OSCSYNC 2 0 " + Guid.NewGuid().ToString("N") + " Observer\n");
            AwaitPair(new StreamReader(wire), "\"phase\":\"off\"");
        }
        Console.WriteLine("PASS normal web and app listeners stay separate");
    }

    // Optional private-network fixture for group_channels.py --source-replay.
    // The only listener used for each forwarded connection is the ephemeral
    // loopback Hub created below, backed by this process's isolated FakeBox.
    static void Copy(TcpClient from, TcpClient to) {
        try { from.GetStream().CopyTo(to.GetStream()); } catch (IOException) { }
        try { to.Client.Shutdown(SocketShutdown.Send); } catch (SocketException) { }
    }
    static void Forward(TcpClient channel, int port, CountdownEvent finished) {
        new Thread(delegate() {
            try {
                using (channel)
                using (var local = Open(port)) {
                    local.ReceiveTimeout = channel.ReceiveTimeout = 25000;
                    var outbound = new Thread(delegate() { Copy(local, channel); }) { IsBackground = true };
                    outbound.Start();
                    Copy(channel, local);
                    outbound.Join();
                }
            } finally { finished.Signal(); }
        }) { IsBackground = true }.Start();
    }
    static void Replay(FakeBox room) {
        string[] input = Console.ReadLine().Split(' ');
        var peer = new IPEndPoint(IPAddress.Parse(input[0]), int.Parse(input[1]));
        Check(Gate.Kind(peer.Address) == 1 && peer.Port >= 49152, "private test coordinator required");
        Store.Set("hostid", "homesound-test-room");
        Gate.Newcomers = false;
        Check(room.Targets(false, false) == null, "test outputs");
        int streams = 0;
        var busy = new TcpListener(Here, 0);
        busy.Start();
        TcpClient waiting = null;
        try {
            int hub = Hub.Listen(Here, 0, delegate(NetSource n) {
                if (n.Rate != 44100 || n.Name != "Sender") { n.Close(""); return; }
                Interlocked.Increment(ref streams);
                room.Play(n);
            });
            SocketError error;
            Check(!Web.TryPrimary(Here, ((IPEndPoint)busy.LocalEndpoint).Port, out error) && Web.Bound == hub, "shared hub");
            var finished = new CountdownEvent(8);
            var end = DateTime.UtcNow.AddSeconds(95);
            int opened = 0, active = 0, samples = 0;
            long next = 0;
            while (DateTime.UtcNow < end) {
                if (waiting == null && opened < 8) {
                    waiting = new TcpClient { NoDelay = true };
                    waiting.Connect(peer);
                }
                if (waiting != null && waiting.Client.Poll(0, SelectMode.SelectRead)) {
                    Check(waiting.GetStream().ReadByte() == 1, "ready byte");
                    Forward(waiting, hub, finished);
                    opened++; waiting = null;
                }
                if (Clock.Nanos() > next) {
                    int count = Thread.VolatileRead(ref streams);
                    string state = Request(hub, "/api/state", 200);
                    Check(state.Contains("\"targets\":{\"speaker\":false,\"pod\":false}") &&
                          !state.Contains("\"activeReceivers\":2"), "unexpected outputs");
                    if (state.Contains("\"phase\":\"on\"") && state.Contains("\"activeReceivers\":1") &&
                            count > 0 && count == Thread.VolatileRead(ref streams)) {
                        active |= 1 << (count - 1); samples++;
                    }
                    if (finished.IsSet && Receivers.Snapshot().Count == 0 && state.Contains("\"phase\":\"off\"")) {
                        Check(count == 2 && active == 3 && !busy.Pending(), "missing browser observation");
                        Console.WriteLine("PASS shared listener, native channels={0} streams={1} web samples={2} remaining=0", opened, count, samples);
                        return;
                    }
                    next = Clock.Nanos() + 200000000;
                }
                Thread.Sleep(10);
            }
            throw new Exception("test room timeout");
        } finally { if (waiting != null) waiting.Close(); busy.Stop(); }
    }
    [STAThread] static int Main(string[] args) {
        Store.UseTestProfile(); Words.Use("en");
        Remote.Box = new FakeBox();
        var busy = new TcpListener(Here, 0);
        try {
            if (args.Length == 1 && args[0] == "normal") {
                using (var panel = new Window(true)) panel.TestSpeakerPage();
                Normal(); return 0;
            }
            if (args.Length == 1 && args[0] == "source-room") { Replay((FakeBox)Remote.Box); return 0; }
            if (args.Length != 0) return 2;
            busy.Start();
            int port = ((IPEndPoint)busy.LocalEndpoint).Port;
            SocketError error;
            Check(!Web.TryPrimary(Here, port, out error) && error == SocketError.AddressAlreadyInUse, "collision");
            Check(!Web.Open && Web.Near() == "" && Web.Tail() == "", "closed addresses");
            using (var page = new Window(true)) {
                page.OpenTestRemote();
                page.CheckRemote(0, false, "Retrying automatically");
                Check(!busy.Pending(), "unexpected request before sharing");
                Console.WriteLine("PASS both closed, no local or secondary URL, QR or key");
                int hub = Hub.Listen(Here, 0, delegate(NetSource n) { throw new Exception("no audio allowed"); });
                Check(!Web.Open, "sharing without confirmed collision");
                page.TestAddress(true, false);
                using (var client = Open(hub)) {
                    var wire = client.GetStream();
                    Write(wire, "OSCSYNC 2 0 " + Guid.NewGuid().ToString("N") + " Observer\n");
                    var observer = new StreamReader(wire);
                    const string both = "\"targets\":{\"speaker\":true,\"pod\":true}";
                    const string pod = "\"targets\":{\"speaker\":false,\"pod\":true}";
                    const string local = "\"targets\":{\"speaker\":true,\"pod\":false}";
                    AwaitPair(observer, both);
                    Check(!Web.TryPrimary(Here, port, out error) && Web.Sharing && Web.Bound == hub, "sharing");
                    CheckAddresses(hub);
                    var original = page.CheckRemote(hub, true, null);
                    for (int i = 0; i < 8; i++)
                        Check(original == page.CheckRemote(hub, true, null), "QR changed on ordinary poll");
                    string html = Request(hub, "/", 200);
                    Check(html.Contains("<title>ZoscSync</title>") && html.Contains("frame-ancestors 'none'"), "page assets or policy");
                    Request(hub, "/icon.png", 200);
                    Request(hub, "/state", 404);
                    Request(hub, "/api/state", 421, null, true, port);
                    Admission(hub);
                    Console.WriteLine("PASS shared page, icon, host check, permissions, legacy path excluded");
                    Check(Request(hub, "/api/do", 200, "targets 0 1").Contains(pod), "web command");
                    AwaitPair(observer, pod);
                    using (var second = Open(hub)) {
                        var secondWire = second.GetStream();
                        Write(secondWire, "OSCSYNC 2 0 " + Guid.NewGuid().ToString("N") + " Controller\n");
                        var native = new StreamReader(secondWire);
                        AwaitPair(native, pod);
                        Change(secondWire, "targets 1 0");
                        AwaitPair(native, local);
                    }
                    AwaitPair(observer, local);
                    Check(Request(hub, "/api/state", 200).Contains(local), "native change not visible in web remote");
                    Check(!busy.Pending(), "foreign socket received a request");
                    Console.WriteLine("PASS shared web and native controllers, original observer retained, foreign requests=0");
                    page.TestAddress(false, true); page.TestNetworkChange();
                    page.CheckRemote(hub, false, null);
                    page.TestAddress(false, false); page.TestNetworkChange();
                    page.CheckRemote(0, false, null);
                    page.TestAddress(true, false); page.TestNetworkChange();
                    page.CheckRemote(hub, false, Words.CodeInactive);
                    page.RefreshTestRemote();
                    var restored = page.CheckRemote(hub, true, null);
                    Check(original != restored, "stale code after network change");
                    Check(!Web.TryPrimary(Here, port, out error), "occupied on retry");
                    Check(restored == page.CheckRemote(hub, true, null), "retry changed code");
                    Console.WriteLine("PASS secondary-only, offline, return, stable code on retry");
                    busy.Stop();
                    Check(Web.TryPrimary(Here, port, out error) && !Web.Sharing && Web.Bound == port, "rebind");
                    CheckAddresses(port);
                    var primary = page.CheckRemote(port, true, null);
                    Check(primary != restored && primary == page.CheckRemote(port, true, null), "refresh on rebind");
                    Check(Request(port, "/", 200) == html, "page mismatch");
                    Check(Request(port, "/api/do", 200, "targets 1 1").Contains(both), "restored controls");
                    AwaitPair(observer, both);
                    Check(Request(hub, "/api/state", 200).Contains(both), "previous browser orphaned");
                    Gate.Skip += 301;
                    page.CheckRemote(port, false, Words.CodeInactive);
                    page.CheckRemote(port, false, Words.CodeInactive);
                    page.RefreshTestRemote();
                    Check(primary != page.CheckRemote(port, true, null), "expired code reused");
                    Console.WriteLine("PASS expired code removed, manual refresh only");
                    page.CloseTestRemote();
                    Check(!Gate.KeyGood && Gate.Allowed().Count == 0, "exit did not retire key");
                    Console.WriteLine("PASS primary restored, open page refreshed, existing controllers retained, key cleared");
                }
            }
            return 0;
        } catch (Exception e) {
            Console.WriteLine("FAIL " + (e.GetType() == typeof(Exception) ? e.Message : e.GetType().Name)); return 1;
        } finally { busy.Stop(); }
    }
}
