// Loopback v2 sender and production mixer. No capture, output or AirPlay device.
using System;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;

static class InputGapTest {
    sealed class Room : FakeBox {
        public Engine Active;
        public override Snap Read() {
            var snap = new Snap { Phase = "on", UseSpeaker = false, UsePod = false, Source = "fixture" };
            snap.ReadInput(Active);
            return snap;
        }
    }

    static void Check(bool ok, string step) {
        if (!ok) throw new Exception(step);
    }

    static void Until(Func<bool> done, string step) {
        long end = Clock.Nanos() + 2500000000L;
        while (!done()) {
            Check(Clock.Nanos() < end, step);
            Thread.Sleep(1);
        }
    }

    static void WriteSilence(Stream wire, int frames) {
        byte[] data = new byte[5 + frames * 4];
        data[0] = 1;
        BitConverter.GetBytes(frames * 4).CopyTo(data, 1);
        wire.Write(data, 0, data.Length);
    }

    static void Exercise() {
        Store.UseTestProfile();
        var server = new TcpListener(IPAddress.Loopback, 0);
        NetSource src = null;
        Engine engine = null;
        using (var socket = new TcpClient()) try {
            server.Start();
            socket.Connect((IPEndPoint)server.LocalEndpoint);
            socket.ReceiveTimeout = 2500;
            var wire = socket.GetStream();
            var input = new StreamReader(wire, Encoding.UTF8);
            byte[] hello = Encoding.ASCII.GetBytes("OSCSYNC 2 48000 " + Guid.NewGuid().ToString("N") + " fixture\n");
            wire.Write(hello, 0, hello.Length);
            src = NetSource.Greet(server.AcceptTcpClient());
            Check(src != null && src.Rate == 48000, "handshake");
            engine = new Engine(src);
            var room = new Room { Active = engine };
            Remote.Box = room;
            engine.Start(null, null, null, 0);
            engine.Activate();
            new Thread(src.Pump) { IsBackground = true }.Start();
            Thread.Sleep(130);
            Check(engine.InputGaps == 0 && engine.InputPadFrames == 0 && engine.LastInputGap == null, "startup");
            Check(!Remote.State(new Snap()).Contains("inputLastGap"), "local source");
            WriteSilence(wire, 4800);
            Until(delegate { return engine.LastInputGap != null; }, "shortage");
            var gap = engine.LastInputGap;
            Check(gap.Index == 1 && gap.PaddedFrames < 0 && gap.ReadyMs < 11 && gap.TargetMs > 50 &&
                gap.SinceAudioMs >= 0 && gap.LateMs >= 0, "first missing block");
            long writtenAt = src.LastAudioNs;
            Check(writtenAt != 0, "arrival clock");
            WriteSilence(wire, 0);
            src.Notify();
            string line = null;
            for (int i = 0; i < 6; i++) {
                line = input.ReadLine();
                if (line.Contains("\"inputLastGap\"")) break;
            }
            Check(line.Contains("\"inputLastGap\":{\"index\":1,") && line.Contains("\"sinceAudioMs\":")
                && !line.Contains("\"resumeMs\":"), "live diagnostics");
            Thread.Sleep(100);
            Check(engine.InputGaps == 1 && writtenAt == src.LastAudioNs, "empty payload");
            WriteSilence(wire, 12000);
            Until(delegate { return engine.LastInputGap.PaddedFrames >= 0; }, "resume");
            gap = engine.LastInputGap;
            Check(gap.Index == 1 && gap.ResumeMs >= gap.TargetMs && gap.PaddedFrames > 0 &&
                gap.PaddedFrames % MainMix.Frames == 0 && gap.PaddedFrames == engine.InputPadFrames, "full refill");
            line = Remote.State(room.Read());
            Check(line.Contains("\"paddedFrames\":" + gap.PaddedFrames + ",\"resumeMs\":"), "closed diagnostics");
            Until(delegate { return engine.LastInputGap.Index == 2; }, "later shortage");
            Check(engine.LastInputGap.PaddedFrames < 0 && !Remote.State(room.Read()).Contains("\"resumeMs\":"),
                "stale recovery");
            var fresh = new Snap();
            fresh.ReadInput(new Engine(src));
            Check(fresh.InputGaps == 0 && fresh.InputPadFrames == 0 && fresh.LastInputGap == null, "reset");
            Console.WriteLine("PASS v2 input diagnostics, empty payload, full refill, later shortage and reset");
        } finally {
            if (src != null) src.Close("");
            if (engine != null) engine.Stop();
            server.Stop();
        }
    }

    [MTAThread]
    static int Main() {
        try {
            NetworkBufferTest.Run();
            Exercise();
            return 0;
        } catch (Exception e) {
            Console.WriteLine("FAIL " + e.GetType().Name + " " + e.Message);
            return 1;
        }
    }
}
