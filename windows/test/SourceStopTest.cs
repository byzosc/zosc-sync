// Production v2 listener, Work queue and Sync, with the audio doubles in fakes.cs.
// The sender closes only its own stream. No global "off" or real devices.
using System;
using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;

static class SourceStopTest {
    static int port;
    static readonly string id = Guid.NewGuid().ToString("N");

    static void Check(bool ok, string step) {
        if (!ok) throw new Exception(step);
    }
    static void Until(Func<bool> ready, int ms, string step) {
        var timer = Stopwatch.StartNew();
        while (!ready()) {
            Check(timer.ElapsedMilliseconds < ms, step);
            Thread.Sleep(5);
        }
    }

    static TcpClient Open() {
        var client = new TcpClient();
        client.Connect(IPAddress.Loopback, port);
        byte[] hello = Encoding.ASCII.GetBytes("OSCSYNC 2 44100 " + id + " Sender\n");
        client.GetStream().Write(hello, 0, hello.Length);
        return client;
    }

    static void Stop(TcpClient client, string scenario, int deadline) {
        var timer = Stopwatch.StartNew();
        client.Client.Shutdown(SocketShutdown.Send);
        try {
            Until(delegate { return Sync.Phase == "off" && !Sync.Wanted && Sync.Source == ""; },
                  deadline, "source did not stop");
            Check(Work.Do(delegate { }, 1000), "work queue did not drain");
            Check(Sync.Current == null && Engine.Alive == 0, "engine still active");
            Console.WriteLine("PASS {0} stopped in {1} ms", scenario, timer.ElapsedMilliseconds);
        } catch {
            Console.WriteLine("FAIL {0} elapsed={1} phase={2} wanted={3} engines={4}",
                              scenario, timer.ElapsedMilliseconds, Sync.Phase, Sync.Wanted, Engine.Alive);
            throw;
        }
    }

    public static void Run() {
        Store.UseTestProfile();
        Words.Use("en");
        Remote.Box = new RealBox();
        port = Hub.Listen(IPAddress.Loopback, 0, delegate(NetSource n) {
            Work.Post(delegate { Sync.Play(n); });
        });
        Check(Sync.SetTargets(false, false) == null, "test outputs");
        Engine.StartMs = 10;
        using (var first = Open()) {
            Until(delegate { return Sync.Phase == "on"; }, 3000, "first start");
            Stop(first, "first play", 4000);
        }
        // A source can leave during a slow output handshake on replay.
        int prior = Engine.Starts;
        Engine.StartMs = 6000;
        using (var second = Open()) {
            Until(delegate { return Engine.Starts > prior; }, 3000, "replay did not enter start");
            Stop(second, "replay during start", 4000);
        }
        Engine.StartMs = 10;
        // Simulate a missing wireless speaker. The second retry sleeps two seconds.
        Check(Sync.SetTargets(false, true) == null, "test wireless output");
        using (var retry = Open()) {
            Until(delegate { return Sync.Message.Contains("try 2"); }, 4500, "second backoff");
            Stop(retry, "retry backoff", 1000);
        }
        Check(Sync.SetTargets(false, false) == null, "reset test outputs");
        using (var old = Open()) {
            Until(delegate { return Sync.Phase == "on"; }, 3000, "start before takeover");
            var original = Sync.Current;
            using (var current = Open()) {
                Until(delegate { return Sync.Phase == "on" && Sync.Current != original; }, 3000, "takeover");
                Check(Work.Do(delegate { }, 1000), "delayed departure");
                Check(!original.Src.Alive && Sync.Current != null && Sync.Current.Src.Alive &&
                      Sync.Phase == "on" && Engine.Alive == 1, "old socket stopped its replacement");
                Console.WriteLine("PASS same identity takeover kept replacement active");
                Stop(current, "replacement", 4000);
            }
        }
    }
}
