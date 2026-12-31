// Opt-in desktop interop. A private test runner supplies four connected
// streams, then the real desktop protocol takes over. No hardware outputs.
using System;
using System.Collections.Generic;
using System.Net;
using System.Net.Sockets;
using System.Threading;

static class GroupBroadcast {
    sealed class Room : FakeBox {
        public volatile bool Active;
        public override Snap Read() {
            return new Snap { Phase = Active ? "on" : "off", UseSpeaker = false, UsePod = false };
        }
    }

    static NetSource Next(IPEndPoint coordinator) {
        var c = new TcpClient { NoDelay = true, ReceiveTimeout = 150000 };
        try {
            c.Connect(coordinator);
            // The coordinator waits for a local test client before handing off the stream.
            if (c.GetStream().ReadByte() != 1) throw new InvalidOperationException();
            NetSource peer = NetSource.Greet(c);
            if (peer == null) throw new InvalidOperationException();
            return peer;
        } catch { c.Close(); throw; }
    }
    static void Await(Func<bool> done, int seconds) {
        long end = Clock.Nanos() + seconds * 1000000000L;
        while (!done()) {
            if (Clock.Nanos() > end) throw new TimeoutException();
            Thread.Sleep(10);
        }
    }
    static void Choose(Receivers.Entry r, bool on) {
        if (Receivers.Local("rvol " + r.Id + " 50") != null ||
            Receivers.Local("receiver " + r.Id + (on ? " 1" : " 0")) != null)
            throw new InvalidOperationException();
    }

    static void SendGroup(object owner) {
        var rows = Receivers.Snapshot();
        if (rows.Count != 3 || rows.Exists(r => r.On)) throw new InvalidOperationException();
        var middle = rows.Find(r => r.Name == "SinkA");
        foreach (var r in rows) Choose(r, true);
        Thread.Sleep(800);
        long start = Clock.Nanos() / 1000;
        for (int i = 0; i < 960; i++) {
            long frame = 352L * i, when = start + frame * 1000000 / 44100;
            while (Clock.Nanos() / 1000 < when) Thread.Sleep(1);
            if (i == 320 || i == 640) Choose(middle, i == 640);
            int group = i / 320;
            var samples = new short[704];
            for (int j = 0; j < samples.Length; j += 2) {
                samples[j] = (short)(group == 1 ? -12000 : 12000);
                samples[j + 1] = (short)(group == 0 ? -8000 : 8000);
            }
            Receivers.For(owner).Send(frame, when + 350000, samples, 0);
            if (i % 320 == 319) {
                int selected = Receivers.Snapshot().FindAll(r => r.On).Count;
                if (selected != (group == 1 ? 2 : 3)) throw new InvalidOperationException();
                Console.WriteLine("segment=" + group + " selected=" + selected + " blocks=320");
            }
        }
        Thread.Sleep(500);
        Receivers.Stop(owner);
        Receivers.Source(null);
        if (Receivers.Snapshot().Exists(r => r.On)) throw new InvalidOperationException();
    }

    [MTAThread]
    static int Main(string[] args) {
        if (args.Length != 1 || args[0] != "test-room") return 2;
        Store.UseTestProfile();
        Store.Set("hostid", "homesound-test-room");
        var room = new Room();
        Remote.Box = room;
        var links = new List<NetSource>();
        object owner = new object();
        Engine engine = null;
        try {
            string[] target = Console.ReadLine().Split(' ');
            var channel = new IPEndPoint(IPAddress.Parse(target[0]), int.Parse(target[1]));
            var names = new HashSet<string> { "Desk", "SinkA", "SinkB" };
            foreach (int slot in new[] { 0, 1, 2 }) {
                var peer = Next(channel);
                links.Add(peer);
                if (peer.Rate != 0 || !names.Remove(peer.Name)) return 3;
                new Thread(peer.Pump) { IsBackground = true }.Start();
                Console.WriteLine("listening=" + (slot + 1));
            }
            Await(delegate { return Receivers.Snapshot().Count == 3; }, 8);
            Thread.Sleep(1600);
            Receivers.Source(null);
            Receivers.Start(null, owner, false);
            room.Active = true;
            SendGroup(owner);
            room.Active = false;
            Console.WriteLine("selection cleared");

            var source = Next(channel);
            links.Add(source);
            if (source.Rate != 44100 || source.Name != "SourceB") return 4;
            Await(delegate { return Receivers.Snapshot().Count == 2; }, 5);
            Receivers.Source(source);
            engine = new Engine(source);
            engine.Start(null, null, null, 0);
            Receivers.Start(source, engine, false);
            engine.Activate();
            room.Active = true;
            new Thread(source.Pump) { IsBackground = true }.Start();
            Await(delegate { return Receivers.Snapshot().FindAll(r => r.On && r.Volume == 50).Count == 2; }, 8);
            Console.WriteLine("mobile selected=2");
            Await(delegate { return !source.Alive; }, 15);
            room.Active = false;
            Await(delegate { return Receivers.Snapshot().Count == 0; }, 15);
            Console.WriteLine("unregistered=all");
            return 0;
        } catch (Exception e) {
            Console.WriteLine("test failed " + e.GetType().Name);
            return 5;
        } finally {
            Receivers.Stop(owner);
            foreach (var peer in links) peer.Close("");
            if (engine != null) engine.Stop();
        }
    }
}
