// Isolated loopback-only test host. No device access, tray or production settings.
using System;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Threading;

static class ControlRoom {
    static int Main(string[] args) {
        if (args.Length != 1 || File.Exists(args[0])) return 2;
        Store.UseTestProfile();
        Store.Set("hostid", "homesound-test-room");
        var room = new FakeBox();
        Remote.Box = room;
        if (room.Targets(false, false) != null) return 3;
        var server = new TcpListener(IPAddress.Loopback, 0);
        try {
            server.Start();
            using (var port = new StreamWriter(new FileStream(args[0], FileMode.CreateNew, FileAccess.Write)))
                port.Write(((IPEndPoint)server.LocalEndpoint).Port);
            foreach (bool first in new[] { true, false }) {
                var end = DateTime.UtcNow.AddSeconds(90);
                while (!server.Pending() && DateTime.UtcNow < end) Thread.Sleep(25);
                if (!server.Pending()) return 4;
                using (var socket = server.AcceptTcpClient()) {
                    var remote = NetSource.Greet(socket);
                    if (remote == null || remote.Rate != 0 || remote.Name != "RoomControl") return 5;
                    socket.ReceiveTimeout = 15000;
                    remote.Pump();
                }
                var state = room.Read();
                if (state.Phase != "off" || state.UseSpeaker || state.UsePod != first) return 6;
                Console.WriteLine(first ? "first control disconnected, wireless only" : "reconnected, both off");
            }
            return 0;
        } finally { server.Stop(); }
    }
}
