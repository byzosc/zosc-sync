// Separate test entry point. Never included in the installed app.
// A phone or Mac sends synthetic stereo through an SSH loopback forward.
// The production decoder, network buffer, engine and fan-out run on the PC.
// Local selection and the playback clock are test fixtures. No audio APIs.
using System;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

static class MobileRoom {
    sealed class RoomBox : FakeBox {
        public override Snap Read() {
            return new Snap { Phase = "on", UseSpeaker = false, UsePod = false };
        }
    }

    static readonly Regex block = new Regex("^\\{\"stream\":([0-9]+),\"frame\":([0-9]+),\"at\":([0-9]+),\"pcm\":\"([a-zA-Z0-9+/=]+)\"\\}$");

    static int Check(NetSource source) {
        var loop = new TcpListener(IPAddress.Loopback, 0);
        Engine engine = new Engine(source);
        NetSource output = null;
        var timeline = new TimedSpeaker();
        using (var socket = new TcpClient()) try {
            loop.Start();
            socket.Connect((IPEndPoint)loop.LocalEndpoint);
            socket.ReceiveTimeout = 2500;
            var hello = Encoding.ASCII.GetBytes("OSCSYNC 2 0 " + Guid.NewGuid().ToString("N") + " Memory\n");
            socket.GetStream().Write(hello, 0, hello.Length);
            output = NetSource.Greet(loop.AcceptTcpClient());
            Receivers.Source(source);
            if (Receivers.Command(output, new[] { "listen" }) != null) return -1;
            engine.Start(null, null, null, 0);
            Receivers.Start(source, engine, false);
            string id = Receivers.Snapshot()[0].Id;
            if (Receivers.Local("rvol " + id + " 50") != null ||
                Receivers.Local("receiver " + id + " 1") != null) return -2;
            var link = Receivers.Pending(output);
            link.Sink.Announced(link);
            engine.Activate();
            new Thread(source.Pump) { IsBackground = true }.Start();
            int matches = 0;
            var reader = new StreamReader(socket.GetStream(), Encoding.UTF8);
            var data = new float[704];
            long start = Clock.Nanos() / 1000;
            long lastSync = start;
            // Both clocks are QPC in this process. No claim of remote clock precision.
            timeline.Probe(start - 2, start - 2, start - 2, start - 2);
            timeline.Probe(start - 1, start - 1, start - 1, start - 1);
            while (source.Alive && Clock.Nanos() / 1000 - start < 12000000) {
                string line;
                try { line = reader.ReadLine(); }
                catch (IOException) { if (!source.Alive) break; throw; }
                if (line == null || line.Contains("\"flush\"")) break;
                var m = block.Match(line);
                if (!m.Success) return -3;
                long at = long.Parse(m.Groups[3].Value);
                long now = Clock.Nanos() / 1000;
                if (now - lastSync > 2000000) {
                    lastSync = now;
                    timeline.Probe(now, now, now, now);
                }
                if (!timeline.Push(long.Parse(m.Groups[1].Value), long.Parse(m.Groups[2].Value),
                    at, Convert.FromBase64String(m.Groups[4].Value), now)) return -4;
                if (!timeline.Fill(at * 1000.0, 44100, 2, 352, data)) continue;
                int sign = source.Name == "FileA" ? -1 : 1;
                if (data[200] * sign > 0.08f && data[201] * sign < -0.04f) matches++;
                if (data[200] * sign < -0.08f && data[201] * sign > 0.04f) return -5;
            }
            return matches;
        } finally {
            source.Close("");
            engine.Stop();
            if (output != null) output.Close("");
            loop.Stop();
        }
    }

    [MTAThread]
    static int Main(string[] args) {
        if (args.Length != 1 || File.Exists(args[0])) return 2;
        Store.UseTestProfile();
        Store.Set("hostid", "homesound-test-room");
        Remote.Box = new RoomBox();
        var server = new TcpListener(IPAddress.Loopback, 0);
        try {
            server.Start();
            File.WriteAllText(args[0], ((IPEndPoint)server.LocalEndpoint).Port.ToString());
            long stop = Clock.Nanos() + 210000000000L;
            foreach (var name in new[] { "SourceB", "FileA", "DeskC" }) {
                while (!server.Pending() && Clock.Nanos() < stop) Thread.Sleep(20);
                if (!server.Pending()) return 3;
                using (var client = server.AcceptTcpClient()) {
                    var input = NetSource.Greet(client);
                    if (input == null || input.Rate != 44100 || input.Name != name) return 4;
                    int hits = Check(input);
                    Console.WriteLine(name + " blocks=" + hits);
                    if (hits < 20 || Receivers.Snapshot().Count != 0) return 5;
                }
            }
            return 0;
        } catch (Exception e) {
            Console.WriteLine("test failed " + e.GetType().Name);
            return 6;
        } finally { server.Stop(); }
    }
}
