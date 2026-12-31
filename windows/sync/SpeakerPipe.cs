// 远程桌面把音频带走时，通过同一用户的本机进程访问电脑音箱。只开放播放端，不开放采集。
using Microsoft.Win32.SafeHandles;
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using System.Threading;

static class SpeakerPipe {
    const byte ListDevices = 1, Read = 2, Write = 3, Render = 4, CheckSilent = 5;
    const int MaxSamples = 1024 * 1024;
    static readonly object catalog = new object();
    static long refresh;
    static List<Endpoint> cache = new List<Endpoint>();
    static string primary = "";
    static string PipeName { get { return "OscSync.Speakers.1." + WindowsIdentity.GetCurrent().User.Value; } }

    [DllImport("kernel32.dll")] static extern bool GetNamedPipeServerProcessId(SafePipeHandle h, out uint pid);
    [DllImport("kernel32.dll")] static extern bool GetNamedPipeClientProcessId(SafePipeHandle h, out uint pid);
    [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern bool QueryFullProcessImageName(IntPtr h, int flags, StringBuilder name, ref int size);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [StructLayout(LayoutKind.Sequential)] struct SecurityAttributes {
        public int Size; public IntPtr Descriptor; public int Inherit;
    }
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern SafePipeHandle CreateNamedPipe(string name, uint mode, uint flags, uint instances, uint output, uint input, uint timeout, ref SecurityAttributes security);
    [DllImport("winmm.dll")] static extern int timeBeginPeriod(int ms);
    [DllImport("winmm.dll")] static extern int timeEndPeriod(int ms);

    // 按实际连接来源限制在本机，避免把本机后台登录也当成远程管道访问。
    static NamedPipeServerStream LocalPipe(byte[] acl) {
        const uint duplexOverlapped = 3 | 0x40000000, rejectRemoteClients = 8;
        GCHandle pin = GCHandle.Alloc(acl, GCHandleType.Pinned);
        try {
            SecurityAttributes sa = new SecurityAttributes { Size = Marshal.SizeOf(typeof(SecurityAttributes)), Descriptor = pin.AddrOfPinnedObject() };
            SafePipeHandle h = CreateNamedPipe(@"\\.\pipe\" + PipeName, duplexOverlapped, rejectRemoteClients, 16, 65536, 65536, 0, ref sa);
            if (h.IsInvalid) { h.Dispose(); throw new IOException(); }
            try { return new NamedPipeServerStream(PipeDirection.InOut, true, false, h); }
            catch { h.Dispose(); throw; }
        } finally { pin.Free(); }
    }

    // 只和同一安装目录下的另一端通信，Windows 的管道 ACL 另行限制用户。
    static bool Peer(PipeStream pipe, bool server) {
        uint pid;
        if (!(server ? GetNamedPipeServerProcessId(pipe.SafePipeHandle, out pid) : GetNamedPipeClientProcessId(pipe.SafePipeHandle, out pid))) return false;
        IntPtr h = OpenProcess(0x1000, false, pid);
        if (h == IntPtr.Zero) return false;
        try {
            int length = 32768;
            StringBuilder path = new StringBuilder(length);
            string want = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, server ? "OscSyncSpeaker.exe" : "OscSync.exe");
            return QueryFullProcessImageName(h, 0, path, ref length) && string.Equals(path.ToString(), want, StringComparison.OrdinalIgnoreCase);
        } finally { CloseHandle(h); }
    }

    sealed class Channel : IDisposable {
        readonly PipeStream pipe;
        readonly Timer deadline;
        public readonly BinaryReader input;
        public readonly BinaryWriter output;
        public Channel(PipeStream p) {
            pipe = p;
            input = new BinaryReader(p);
            output = new BinaryWriter(p);
            deadline = new Timer(delegate { try { pipe.Dispose(); } catch (IOException) {} }, null, 2500, Timeout.Infinite);
        }
        public void Progress() { deadline.Change(1500, Timeout.Infinite); }
        public void Dispose() { deadline.Dispose(); pipe.Dispose(); }
        public void Send(string value) {
            byte[] b = Encoding.UTF8.GetBytes(value);
            if (b.Length > 4096) throw new InvalidDataException();
            output.Write((ushort)b.Length); output.Write(b);
        }
        public string Text() {
            int n = input.ReadUInt16();
            if (n > 4096) throw new InvalidDataException();
            byte[] data = input.ReadBytes(n);
            if (data.Length != n) throw new EndOfStreamException();
            return Encoding.UTF8.GetString(data);
        }
        public void Receive(byte[] data, int bytes) {
            for (int done = 0; done < bytes; ) {
                int n = pipe.Read(data, done, bytes - done);
                if (n == 0) throw new EndOfStreamException();
                done += n;
            }
        }
    }

    static Channel Connect(byte command, string id) {
        NamedPipeClientStream p = new NamedPipeClientStream(".", PipeName, PipeDirection.InOut, PipeOptions.Asynchronous, TokenImpersonationLevel.Identification);
        try {
            p.Connect(120);
            if (!Peer(p, true)) throw new UnauthorizedAccessException();
            Channel c = new Channel(p);
            c.output.Write(command);
            if (id != null) c.Send(id);
            return c;
        } catch { p.Dispose(); throw; }
    }

    static List<Endpoint> ReadCatalog(out string current) {
        List<Endpoint> next = new List<Endpoint>();
        using (Channel c = Connect(ListDevices, null)) {
            current = c.Text();
            int n = c.input.ReadUInt16();
            if (n > 256) throw new InvalidDataException();
            for (int i = 0; i < n; i++)
                next.Add(new Endpoint { Background = true, Id = c.Text(), Name = c.Text() });
        }
        return next;
    }

    // Direct post-update probe. Do not open a playback stream, switch the
    // default device or report endpoint names and identifiers.
    public static int Probe() {
        try {
            string current;
            List<Endpoint> all = ReadCatalog(out current);
            string chosen = Store.Get("speaker", "");
            bool found = all.Exists(delegate(Endpoint e) { return e.Id == chosen; });
            Console.WriteLine("Speaker helper ready, outputs {0}, saved output {1}", all.Count, found);
            return 0; // The helper also works when the speakers are unplugged.
        } catch (Exception) { Console.WriteLine("Speaker helper unavailable"); return 1; }
    }

    public static List<Endpoint> Devices() {
        if (!Desk.Redirected()) return new List<Endpoint>();
        lock (catalog) {
            if (Clock.Nanos() < refresh) return cache;
            List<Endpoint> next;
            string current;
            try { next = ReadCatalog(out current); }
            catch (Exception) { next = new List<Endpoint>(); current = ""; }
            primary = current;
            refresh = Clock.Nanos() + (next.Count > 0 ? 400000000L : 1500000000L);
            return cache = next;
        }
    }
    public static Endpoint Find(string id) {
        lock (catalog) {
            List<Endpoint> all = Devices();
            string key = id == "" ? primary : id;
            return all.Find(delegate(Endpoint d) { return d.Id == key; });
        }
    }

    public static void ReadVolume(string id, out float volume, out int mute) {
        using (Channel c = Connect(Read, id)) { volume = c.input.ReadSingle(); mute = c.input.ReadInt32(); }
    }
    public static void WriteVolume(string id, float volume, int mute) {
        using (Channel c = Connect(Write, id)) {
            c.output.Write(volume); c.output.Write(mute);
            if (c.input.ReadByte() != 1) throw new IOException();
        }
    }

    // 声卡报出下一批样本真正播放的时刻，由前台原有的同步引擎按该时刻混音。
    public static void Play(string id, SpeakerOutput.Fill fill, bool silent) {
        try {
            using (Channel c = Connect(silent ? CheckSilent : Render, id)) {
                byte[] header = new byte[21], bytes = new byte[0];
                float[] data = new float[0];
                for (;;) {
                    c.Receive(header, header.Length); c.Progress();
                    double heard = BitConverter.ToDouble(header, 0);
                    int rate = BitConverter.ToInt32(header, 9), channels = BitConverter.ToInt32(header, 13), frames = BitConverter.ToInt32(header, 17);
                    if (rate < 8000 || rate > 768000 || channels < 1 || channels > 64 || frames < 1 || frames > MaxSamples / channels) throw new InvalidDataException();
                    int count = frames * channels;
                    if (data.Length < count) { data = new float[count]; bytes = new byte[count * 4 + 1]; }
                    byte action = fill(heard, header[8] != 0, rate, channels, frames, data);
                    bytes[0] = action;
                    if (action == SpeakerOutput.Audio) Buffer.BlockCopy(data, 0, bytes, 1, count * 4);
                    c.output.Write(bytes, 0, action == SpeakerOutput.Audio ? 1 + count * 4 : 1);
                    if (action == SpeakerOutput.End) return;
                }
            }
        } catch (Exception) { throw new Snag("speaker_lost", Words.W("电脑音箱的连接断开了", "The computer speaker disconnected")); }
    }

    static List<Endpoint> Physical() {
        return Endpoint.All(0).FindAll(delegate(Endpoint d) { return d.Name.IndexOf("Steam Streaming", StringComparison.OrdinalIgnoreCase) < 0; });
    }

    static void Serve(Channel c) {
        byte command = c.input.ReadByte();
        List<Endpoint> all = Physical();
        if (command == ListDevices) {
            Endpoint current = Endpoint.Default(0);
            c.Send(current == null ? "" : current.Id);
            c.output.Write(checked((ushort)all.Count));
            foreach (Endpoint d in all) { c.Send(d.Id); c.Send(d.Name); }
            return;
        }
        string id = c.Text();
        Endpoint e = all.Find(delegate(Endpoint d) { return d.Id == id; });
        if (e == null || !e.Active) return;
        if (command == Read) {
            float v; int m; e.ReadVolume(out v, out m); c.output.Write(v); c.output.Write(m);
        } else if (command == Write) {
            float v = c.input.ReadSingle(); int m = c.input.ReadInt32();
            if (!(v >= 0 && v <= 1) || (m != 0 && m != 1)) return;
            e.WriteVolume(v, m); c.output.Write((byte)1);
        } else if (command == Render || command == CheckSilent) {
            byte[] bytes = new byte[0];
            bool fine = timeBeginPeriod(1) == 0;
            try {
            using (MemoryStream memory = new MemoryStream(21))
            using (BinaryWriter header = new BinaryWriter(memory)) {
                SpeakerOutput.Play(e, delegate(double at, bool started, int rate, int channels, int frames, float[] data) {
                    c.Progress();
                    memory.Position = 0;
                    header.Write(at); header.Write(started); header.Write(rate); header.Write(channels); header.Write(frames);
                    c.output.Write(memory.GetBuffer(), 0, 21);
                    byte action = c.input.ReadByte();
                    if (action == SpeakerOutput.End || action == SpeakerOutput.Silence) return action;
                    if (action != SpeakerOutput.Audio) throw new InvalidDataException();
                    int size = checked(frames * channels * 4);
                    if (bytes.Length < size) bytes = new byte[size];
                    c.Receive(bytes, size);
                    if (command == CheckSilent) return SpeakerOutput.Silence;
                    Buffer.BlockCopy(bytes, 0, data, 0, size);
                    return SpeakerOutput.Audio;
                });
            }
            } finally { if (fine) timeEndPeriod(1); }
        }
    }

    public static int Host() {
        if (Process.GetCurrentProcess().SessionId != 0) return 2;
        using (Mutex singleton = new Mutex(false, PipeName)) {
            if (!singleton.WaitOne(0)) return 0;
            PipeSecurity acl = new PipeSecurity();
            acl.SetAccessRuleProtection(true, false);
            acl.AddAccessRule(new PipeAccessRule(WindowsIdentity.GetCurrent().User, PipeAccessRights.FullControl, AccessControlType.Allow));
            byte[] descriptor = acl.GetSecurityDescriptorBinaryForm();
            for (;;) {
                NamedPipeServerStream server = LocalPipe(descriptor);
                server.WaitForConnection();
                ThreadPool.QueueUserWorkItem(delegate {
                    using (server) {
                        try {
                            if (!Peer(server, false)) return;
                            using (Channel c = new Channel(server)) Serve(c);
                        } catch (Exception) { /* 对端退出或设备拔掉，关闭这条管道。 */ }
                    }
                });
            }
        }
    }

    // 用保存的设备做静音回归。后台也强制把每一帧标为静音，不调用捕获、播放控制或音量写入。
    public static int Check() {
        int frames = 0, batches = 0, hz = 0;
        double first = 0, last = 0;
        string id = Store.Get("speaker", "");
        if (id == "") return 2;
        try {
            float volume; int muted; ReadVolume(id, out volume, out muted);
            Play(id, delegate(double at, bool started, int rate, int channels, int count, float[] data) {
                if (started && first == 0) first = at;
                hz = rate; frames += count; batches++; last = at;
                if (frames >= rate) return SpeakerOutput.End;
                return batches % 5 == 0 ? SpeakerOutput.Silence : SpeakerOutput.Audio;
            }, true);
            Console.WriteLine("Silent frames {0}, requests {1}, clock advanced {2} ms", frames, batches, (int)((last - first) / 1e6));
            return hz > 0 && first > 0 && last > first + 700000000 ? 0 : 3;
        } catch (Exception e) { Console.WriteLine("Speaker check failed: " + e.GetType().Name); return 1; }
    }
}
