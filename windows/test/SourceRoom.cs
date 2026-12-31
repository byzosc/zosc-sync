// Opt-in desktop fixture for MobileRoomTest.sourceReplayOnDesktop.
// Only in-memory network listeners. No audio devices or tray.
using System;
using System.Collections.Generic;
using System.Net;
using System.Net.Sockets;
using System.Threading;

static class SourceRoom {
    [MTAThread]
    static int Main(string[] args) {
        if (args.Length != 1 || args[0] != "test-room") return 2;
        Store.UseTestProfile();
        var room = new FakeBox();
        return Run(room, room.Play);
    }

    // The fakes executable can also exercise Sync.Play with only the physical
    // devices replaced. Never open a real output in the desktop replay fixture.
    internal static int Run(Box room, Action<NetSource> play, string mode = "sync-room") {
        bool three = mode == "all-room" || mode == "remove-room" || mode == "replace-room";
        bool mixed = mode != "sync-room";
        string extra = three ? "Third" : "Silent";
        Store.Set("hostid", "homesound-test-room");
        Remote.Box = room;
        if (room.Targets(false, false) != null) return 3;
        // Only the test coordinator listens. It accepts the designated peer and loopback clients.
        var target = Console.ReadLine().Split(' ');
        var channel = new IPEndPoint(IPAddress.Parse(target[0]), int.Parse(target[1]));
        var clients = new List<NetSource>();
        int channels = mode == "replace-room" ? 10 : mixed ? 9 : 8;
        TcpClient waiting = null;
        int checks = 0, streams = 0, stops = 0;
        bool selected = false;
        // Optional timing evidence for short first plays. The input counters
        // disappear from Snap when the engine goes away. Keep the last sample
        // even on a failed run, without logging audio or connection details.
        bool trace = Environment.GetEnvironmentVariable("HOMESOUND_TRACE_FLOW") == "1";
        NetSource input = null;
        long gaps = -1, pads = -1;
        Action report = delegate {
            if (input == null) return;
            Console.WriteLine("FLOW pc play={0} receivedFrames={1} lastGaps={2} lastPadFrames={3}",
                streams, input.Ring.Written, gaps, pads);
            input = null;
        };
        try {
            var end = DateTime.UtcNow.AddSeconds(100);
            while (DateTime.UtcNow < end) {
                if (waiting == null && clients.Count < channels) {
                    waiting = new TcpClient { NoDelay = true };
                    waiting.Connect(channel);
                }
                if (waiting != null && waiting.Client.Poll(0, SelectMode.SelectRead)) {
                    if (waiting.GetStream().ReadByte() != 1) return 4;
                    var socket = waiting;
                    waiting = null;
                    var client = NetSource.Greet(socket);
                    if (client == null) { socket.Close(); return 4; }
                    clients.Add(client);
                    if (client.Rate > 0) {
                        if (client.Rate != 44100 || client.Name != "Sender" || streams != stops ||
                            checks != streams + 2 || streams >= 2) return 5;
                        streams++;
                        selected = false;
                        if (trace) { input = client; gaps = pads = -1; }
                        play(client);
                    } else if (client.Name == "Sender") checks++;
                    else if (client.Name != "Observer" && client.Name != "Chosen" && client.Name != extra &&
                        !(mixed && client.Name == "Guest")) return 6;
                    new Thread(client.Pump) { IsBackground = true }.Start();
                }
                var status = room.Read();
                if (input != null && status.InputGaps >= 0) {
                    gaps = status.InputGaps;
                    pads = status.InputPadFrames;
                }
                if (status.UsePod || status.UseSpeaker) return 7;
                var rows = Receivers.Snapshot();
                bool keepChosen = !(mode == "trim-room" && streams == 2);
                bool keepThird = three && (streams == 1 || mode == "all-room");
                if (rows.Exists(r => r.On && !(keepChosen && r.Name == "Chosen") &&
                    !(keepThird && r.Name == extra) &&
                    !(mixed && r.Name == "Guest"))) return 8;
                // All expected registrations must be present in the same snapshot.
                if (rows.Count == (mixed ? 3 : 2) && rows.Exists(r => r.Name == extra &&
                    r.On == keepThird && (!r.On || r.Volume == 60)) &&
                    rows.Exists(r => r.Name == "Chosen" && r.On == keepChosen && (!r.On || r.Volume == 40)) &&
                    (!mixed || rows.Exists(r => r.Name == "Guest" && r.On && r.Volume == 24))) selected = true;
                if (streams > stops && status.Phase == "off") {
                    if (!selected || rows.Exists(row => row.On)) return 9;
                    stops++;
                    report();
                }
                if (stops == 2 && clients.Count == channels && rows.Count == 0 && clients.TrueForAll(c => !c.Alive)) {
                    Console.WriteLine("preflights={0} sources={1} stops={2} remaining=0", checks, streams, stops);
                    return 0;
                }
                Thread.Sleep(12);
            }
            return 10;
        } catch (Exception e) {
            Console.WriteLine("test failed " + e.GetType().Name);
            return 11;
        } finally {
            if (waiting != null) waiting.Close();
            foreach (var client in clients) client.Close("");
            report();
        }
    }
}
