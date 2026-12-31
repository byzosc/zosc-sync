// Standalone encoder fixture. Capture the actual TCP output of three Windows
// listeners, without connecting to the installed program or any audio device.
using System;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;

static class DesktopTrace {
    sealed class Tap : IDisposable {
        readonly TcpClient client = new TcpClient();
        readonly StreamReader lines;
        readonly NetSource peer;
        public readonly string Id;
        public Tap(TcpListener server) {
            client.Connect((IPEndPoint)server.LocalEndpoint);
            client.ReceiveTimeout = 3000;
            var hello = Encoding.ASCII.GetBytes("OSCSYNC 2 0 " + Guid.NewGuid().ToString("N") + " Sink\n");
            client.GetStream().Write(hello, 0, hello.Length);
            lines = new StreamReader(client.GetStream(), Encoding.UTF8);
            peer = NetSource.Greet(server.AcceptTcpClient());
            if (peer == null || Receivers.Command(peer, new[] { "listen" }) != null)
                throw new InvalidOperationException();
            var rows = Receivers.Snapshot();
            Id = rows[rows.Count - 1].Id;
            if (rows[rows.Count - 1].On) throw new InvalidOperationException();
        }
        public void Enable(int gain) {
            if (Receivers.Local("rvol " + Id + " " + gain) != null ||
                Receivers.Local("receiver " + Id + " 1") != null) throw new InvalidOperationException();
        }
        public void Announce() {
            var link = Receivers.Pending(peer);
            link.Sink.Announced(link);
        }
        public string Next(bool active, bool flush) {
            if (!active) {
                if (client.Available != 0 || Receivers.Pending(peer) != null) throw new InvalidOperationException();
                return "null";
            }
            var s = lines.ReadLine();
            if (s == null || (flush ? s != "{\"flush\":true}" : !s.StartsWith("{\"stream\":")))
                throw new InvalidDataException();
            return s;
        }
        public void Dispose() { peer.Close(""); client.Close(); }
    }

    static void Record(Tap[] taps, TextWriter output, object owner, int part) {
        bool middle = part != 1;
        if (part != 0) Receivers.Pause(owner, false);
        for (int i = 0; i < taps.Length; i++) if (i != 1 || middle) taps[i].Announce();
        var bus = Receivers.For(owner);
        long start = Clock.Nanos() / 1000 + 700000;
        for (int i = 0; i <= 24; i++) {
            if (i == 24) {
                Receivers.Pause(owner, true);
                if (Receivers.For(owner) != null) throw new InvalidOperationException();
            } else {
                var pcm = new short[704];
                int sign = part == 1 ? -1 : 1;
                for (int k = 0; k < pcm.Length; k += 2) {
                    pcm[k] = (short)(sign * (12000 + i * 100));
                    pcm[k + 1] = (short)(-sign * (8000 + part * 1000));
                }
                long frame = i * 352L;
                bus.Send(frame, start + frame * 1000000 / 44100, pcm, 0);
            }
            output.WriteLine("[{0},{1},{2}]", taps[0].Next(true, i == 24),
                taps[1].Next(middle, i == 24), taps[2].Next(true, i == 24));
        }
        Console.WriteLine("group=" + part + " selected=" + (middle ? 3 : 2) + " blocks=24 flush=ok");
    }

    [MTAThread]
    static int Main(string[] args) {
        if (args.Length != 1) return 2;
        Store.UseTestProfile();
        var owner = new object();
        var server = new TcpListener(IPAddress.Loopback, 0);
        var taps = new Tap[3];
        try {
            server.Start();
            Receivers.Source(null);
            Receivers.Start(null, owner, false);
            for (int i = 0; i < 3; i++) {
                taps[i] = new Tap(server);
                taps[i].Enable((i + 1) * 25);
            }
            using (var output = new StreamWriter(File.Open(args[0], FileMode.CreateNew), new UTF8Encoding(false))) {
                Record(taps, output, owner, 0);
                var old = taps[1].Id;
                taps[1].Dispose();
                taps[1] = new Tap(server);
                if (old == taps[1].Id || Receivers.Local("receiver " + old + " 1") == null) return 3;
                Record(taps, output, owner, 1);
                taps[1].Enable(50);
                Record(taps, output, owner, 2);
            }
            return 0;
        } catch (Exception e) {
            Console.WriteLine("trace failed " + e.GetType().Name);
            return 4;
        } finally {
            Receivers.Stop(owner);
            foreach (var t in taps) if (t != null) t.Dispose();
            server.Stop();
        }
    }
}
