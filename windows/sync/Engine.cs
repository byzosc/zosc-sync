// 本机环回或网络声源共用一条时间线。电脑音箱、HomePod、TCP 音箱可以各自启停。
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Threading;

/// 放不下去的原因：给程序看的短码（见 docs/protocol.md 的 trouble），给人看的话
class Snag : Exception { public readonly string Code; public Snag(string code, string why) : base(why) { Code = code; } public static string Of(Exception e) { Snag s = e as Snag; return s != null ? s.Code : e is AudioException ? "speaker_lost" : "other"; } }

class Engine {
    const int R = AirPlaySender.Rate, F = AirPlaySender.Frames;

    // 设置，运行中改也生效（Latency 除外，要重连）
    public volatile bool Rear;          // HomePod 当后环绕
    public double OffsetMs = 250;       // HomePod 比约定时刻晚响多少，校准出来的。design: 不是动效
    public int Latency = 22050;
    public double PodVolume = 30;
    public volatile bool Quiet;         // 静音：两边马上没声，声音照样往前走，取消时还对得齐
    public float SpeakerGain = 1; // 测试时设 0，走全套但不出声
    public float SpeakerPeak;
    /// 电脑音箱比约定的时刻晚了多少毫秒，负的是早。刚开始、刚跳过的头一秒还没量稳，报 NaN
    public double Error { get { if (speaker == null || air == null) return double.NaN; long t = Interlocked.Read(ref steady); return t == 0 || Clock.Nanos() - t < 1000000000L ? double.NaN : SyncErrorMs; } }
    public Action<string> Log = delegate { };
    public Action<string, string> Stopped = delegate { }; // 短码，话

    // 给界面看
    public string SpeakerName = "";
    public volatile float Level;
    public long InputGaps, InputPadFrames;
    public volatile InputGap LastInputGap;
    public double SyncErrorMs, CaptureLagMs; long steady; /* 从什么时候起没再跳过，0 = 还没开始 */ public long Jumps; public int LostAsked { get { AirPlaySender a = air; return a == null ? 0 : a.LostAsked; } }

    readonly NetSource net; readonly Ring cap, mix = new Ring(); // cap = 来的原始声音；mix = 44.1k 总线，下标就是发给 HomePod 的采样号
    MainMix main;
    Endpoint virt, speaker; volatile AirPlaySender air; volatile bool running, cancelled; int stopOnce; long t0; int capRate;
    readonly List<Thread> threads = new List<Thread>();
    readonly object shutdown = new object();
    bool closed;
    double hx, hy, lx; // 后环绕的高低通
    public double[] Probe; public long ProbeSpeakerAt = -1, ProbePodAt = -1; volatile bool probing; // 校准用的测试音

    /// source = null 截电脑自己的声音；否则放手机、Mac 传来的
    public Engine(NetSource source) { net = source; cap = source == null ? new Ring() : source.Ring; }

    // null 表示未选。准备期间只允许接入选中的设备，Sync 确认这一轮还有效后才送出声音。
    public void Start(Endpoint virtualDev, Endpoint speakerDev, string host, int port) {
        virt = virtualDev; speaker = speakerDev; SpeakerName = speaker == null ? "" : speaker.Name;
        if (host != null) {
            air = new AirPlaySender(host, port, Latency); air.Log = Log;
            air.Dead = delegate(string w) { Fail("homepod_lost", Words.W("HomePod 断了：", "The HomePod is gone: ") + w); };
            if (cancelled) return;
            try { air.Connect(); } catch (Snag) { throw; } catch (Exception e) { throw new Snag("homepod_lost", Words.W("连不上 HomePod：", "Can’t reach the HomePod: ") + e.Message); }
        }
        if (cancelled) return;
        running = true;
        if (net == null) {
            ManualResetEvent ready = new ManualResetEvent(false);
            Spawn("capture", delegate { Capture(ready); });
            if (!ready.WaitOne(4000) || !running) throw new Snag("no_capture", Words.W("截不到电脑的声音", "Can’t get at the computer’s sound"));
        }
    }

    public void CancelStart() {
        cancelled = true; running = false;
        AirPlaySender a = air;
        if (a != null) a.CancelConnect();
    }

    public void Activate() {
        if (!running || cancelled) throw new OperationCanceledException();
        main = net == null ? new MainMix(cap, capRate) : new MainMix(net);
        t0 = Clock.Nanos() + 60000000L;
        Spawn("pacer", Pacer);
        if (speaker != null) Spawn("speaker", Speaker);
    }

    public void SetPodVolume(double v) { PodVolume = v; Tell(); }
    public void SetQuiet(bool v) { if (Quiet == v) return; Quiet = v; Tell(); }
    void Tell() { AirPlaySender a = air; if (a != null && running) ThreadPool.QueueUserWorkItem(delegate { a.SetVolume(Quiet ? 0 : PodVolume); }); }

    public void Stop() {
        // 正常改选和连接的失败回调有可能同时到达，只收尾一次。
        lock (shutdown) {
            if (closed) return;
            running = false; Receivers.Stop(this);
            if (air != null) air.Close();
            Thread[] started;
            lock (threads) started = threads.ToArray();
            foreach (Thread t in started) if (t != Thread.CurrentThread) t.Join(1500);
            closed = true;
        }
    }

    void Fail(string code, string why) { if (running && Interlocked.Exchange(ref stopOnce, 1) == 0) { Log(why); ThreadPool.QueueUserWorkItem(delegate { Stop(); Stopped(code, why); }); } }

    void Spawn(string name, Action f) {
        Thread t = new Thread(delegate() { try { f(); } catch (Exception e) { Fail(Snag.Of(e), e.Message); } }) { IsBackground = true, Name = name, Priority = ThreadPriority.Highest };
        t.SetApartmentState(ApartmentState.MTA);
        lock (threads) {
            if (!running || cancelled) throw new OperationCanceledException();
            t.Start(); threads.Add(t);
        }
    }

    void Capture(ManualResetEvent ready) {
        // 没有程序出声时环回不给数据，所以自己往虚拟声卡垫一路静音
        Stream2 hush = new Stream2(virt, 0, 2000000); IAudioRenderClient hr = hush.Service<IAudioRenderClient>();
        Stream2 s = new Stream2(virt, 0x20000, 2000000); IAudioCaptureClient c = s.Service<IAudioCaptureClient>(); capRate = s.Rate;
        Log("截声音：" + s.Rate + "Hz " + s.Channels + " 声道");
        Endpoint.Ok(hush.Client.Start(), Words.W("静音垫底", "silence")); Endpoint.Ok(s.Client.Start(), Words.W("截声音", "capture"));
        try {
            while (running) {
                int pad; Endpoint.Ok(hush.Client.GetCurrentPadding(out pad), Words.W("静音垫底", "silence")); int room = hush.Buffer - pad; IntPtr p;
                if (room > 0 && hr.GetBuffer(room, out p) == 0) hr.ReleaseBuffer(room, 2);
                int n, fl; long a, b; int next; Endpoint.Ok(c.GetNextPacketSize(out next), Words.W("截声音", "capture")); float peak = 0;
                while (next > 0) {
                    Endpoint.Ok(c.GetBuffer(out p, out n, out fl, out a, out b), Words.W("截声音", "capture")); float[] d = s.Read(p, n, (fl & 2) != 0); int ch = s.Channels;
                    for (int i = 0; i < n; i++) {
                        float l = d[i * ch], r = ch > 1 ? d[i * ch + 1] : l;
                        if (ch >= 6) { float m = d[i * ch + 2] * 0.707f + d[i * ch + 3] * 0.5f; l += m + d[i * ch + 4] * 0.5f; r += m + d[i * ch + 5] * 0.5f; }
                        cap.Add(l, r); if (l > peak) peak = l; else if (-l > peak) peak = -l;
                    }
                    cap.Commit(); c.ReleaseBuffer(n); Endpoint.Ok(c.GetNextPacketSize(out next), Words.W("截声音", "capture")); ready.Set();
                }
                Level = Math.Max(peak, Level * 0.8f); Thread.Sleep(4);
            }
        } finally { s.Client.Stop(); hush.Client.Stop(); }
    }

    void Pacer() {
        if (!running) return;
        if (air != null) air.Begin(t0, Quiet ? 0 : PodVolume);
        short[] pcm = air == null ? null : new short[F * 2]; long n = 0;
        while (running) {
            long due = t0 + (n + F) * 1000000000L / R, wait = due - Clock.Nanos();
            if (wait > 1500000) { Thread.Sleep((int)Math.Min(8, wait / 1000000)); continue; }
            if (wait > 0) { Thread.SpinWait(200); continue; }
            if (wait < -400000000L) { Fail("late", Words.W("电脑卡了一下，重新对齐", "The computer was too busy for a moment, getting in step again")); return; }
            bool pr = probing; double[] probe = Probe;
            double alignment = MainMix.Alignment(OffsetMs, Rear);
            if (!pr && !Quiet && main.CanWait(-wait, Latency, alignment)) {
                // Recheck cancellation and the original deadline, without
                // advancing any output's sample number or presentation time.
                Thread.Sleep(1);
                continue;
            }
            main.Read(pr || Quiet ? null : this, t0, n, Latency, alignment);
            if (net != null) Level = net.Level;
            CaptureLagMs = main.LagMs;
            Interlocked.Exchange(ref InputGaps, main.InputGaps);
            Interlocked.Exchange(ref InputPadFrames, main.InputPadFrames);
            LastInputGap = main.LastInputGap;
            for (int i = 0; i < F; i++, n++) {
                float l = main.Left[i], r = main.Right[i];
                double pl = l, pd = r;
                if (pr) {
                    long k = n - ProbeSpeakerAt, q = n - ProbePodAt;
                    float a = k >= 0 && k < probe.Length ? (float)probe[k] : 0; mix.Add(a, a);
                    pl = pd = q >= 0 && q < probe.Length ? probe[q] : 0;
                } else {
                    if (speaker != null) mix.Add(l, r);
                    if (air != null && Rear) Surround(ref pl, ref pd);
                }
                if (pcm != null) { pcm[i * 2] = Clip(pl); pcm[i * 2 + 1] = Clip(pd); }
            }
            if (speaker != null) mix.Commit();
            if (air != null && running) air.SendFrames(pcm);
        }
    }

    static short Clip(double v) { return (short)(Math.Max(-1, Math.Min(1, v)) * 32767); }

    /// 老式矩阵环绕：左右声道的差（空间感、混响、伴奏宽度）放到后面，人声留在前面，垫一点中间声免得太空
    void Surround(ref double l, ref double r) {
        double s = (l - r) * 0.75 + (l + r) * 0.16;
        hy = 0.983 * (hy + s - hx); hx = s;          // 120Hz 以下不要
        lx += (hy - lx) * 0.63;                      // 7kHz 以上压掉
        l = r = lx;
    }

    void Speaker() {
        if (!running) return;
        double pos = double.NaN, err = 0; int fade = 0;
        // 同一台电脑的会话共用性能计数器。按真实声卡给出的播放时刻取样，远程桌面传输耗时不参与对齐。
        SpeakerOutput.Fill fill = delegate(double heard, bool started, int rate, int channels, int n, float[] d) {
            if (!running) return SpeakerOutput.End;
            double off = MainMix.Alignment(OffsetMs, Rear && !probing); // 后环绕晚 12 毫秒，方向感留在前面
            double want = (heard - t0) * R / 1e9 - Latency - off * R / 1000;
            double e = double.IsNaN(pos) || !started ? 0 : want - pos;
            if (double.IsNaN(pos) && started) { pos = want; Interlocked.Exchange(ref steady, Clock.Nanos()); }
            if (Math.Abs(e) > R * 0.03) { pos = want; err = 0; Jumps++; fade = 0; Interlocked.Exchange(ref steady, Clock.Nanos()); } else err += (e - err) * 0.05;
            SyncErrorMs = err * 1000 / R;
            double step = (double)R / rate * (1 + Math.Max(-0.004, Math.Min(0.004, err / R / 1.5)));
            Array.Clear(d, 0, n * channels);
            if (!double.IsNaN(pos)) for (int i = 0; i < n; i++) {
                float a, b; mix.At(pos, out a, out b); pos += step; float g = fade < 400 ? fade++ / 400f : 1; if (a > SpeakerPeak) SpeakerPeak = a; g *= Quiet ? 0 : SpeakerGain; d[i * channels] = a * g; if (channels > 1) d[i * channels + 1] = b * g;
            }
            return !running ? SpeakerOutput.End : Quiet ? SpeakerOutput.Silence : SpeakerOutput.Audio;
        };
        if (speaker.Background) SpeakerPipe.Play(speaker.Id, fill, false);
        else SpeakerOutput.Play(speaker, fill);
    }

    // ---- 用麦克风校准：先后让电脑音箱、HomePod 各响一声扫频，量谁早谁晚 ----

    public double Calibrate(Endpoint mic) {
        if (speaker == null || air == null) throw new InvalidOperationException();
        double[] chirp = Sweep();
        Probe = chirp; List<double> got = new List<double>();
        ProbeSpeakerAt = ProbePodAt = long.MaxValue / 4; probing = true; // 先安静下来，等两边对稳
        try {
            Thread.Sleep(Rear ? 5000 : 1500);
            for (int round = 0; round < 3; round++) {
                if (!running) throw new Exception(Words.W("校准到一半停了", "It stopped halfway"));
                long now = mix.Written; ProbeSpeakerAt = now + R * 3 / 10; ProbePodAt = ProbeSpeakerAt + R * 8 / 10; probing = true;
                double total = (Latency + OffsetMs * R / 1000) / R + 2.0; // 秒
                int mr; List<float> rec = new List<float>(); double recAt = Record(mic, total + 0.4, rec, out mr);
                // 约定时刻：第 n 个采样电脑音箱在 t0+(n+L)/R+off 响，HomePod 若延迟正好是 off 也是同一刻
                double baseT = t0 / 1e9 + (Latency + OffsetMs * R / 1000) / R;
                double q1, q2, a = Find(rec, mr, chirp, baseT + (double)ProbeSpeakerAt / R - recAt, out q1), b = Find(rec, mr, chirp, baseT + (double)ProbePodAt / R - recAt, out q2);
                Log("校准第 " + (round + 1) + " 次：电脑音箱 " + (a * 1000).ToString("0.0") + " ms（清晰度 " + q1.ToString("0.0") + "），HomePod " + (b * 1000).ToString("0.0") + " ms（" + q2.ToString("0.0") + "）");
                if (q1 > 6 && q2 > 6) got.Add((b - a) * 1000);
            }
        } finally { probing = false; }
        double diff = ConsistentDelay(got);
        OffsetMs = Math.Max(-200, Math.Min(1500, OffsetMs + diff)); return diff;
    }

    static double[] Sweep() {
        int len = R / 5; double[] chirp = new double[len];
        for (int i = 0; i < len; i++) { double t = (double)i / R, T = (double)len / R, env = Math.Min(1, Math.Min(i, len - i) / (R * 0.01)); chirp[i] = 0.35 * env * Math.Sin(2 * Math.PI * (500 * t + (5000 - 500) * t * t / (2 * T))); }
        return chirp;
    }
    static double ConsistentDelay(List<double> got) {
        got.RemoveAll(delegate(double x) { return double.IsNaN(x) || double.IsInfinity(x); });
        if (got.Count < 2) throw new InvalidOperationException(Words.W("麦克风没听清，音量调大一点、屋里安静点再试", "The microphone could not hear it. Turn the volume up a little, keep the room quiet and try again"));
        got.Sort();
        if (got[got.Count - 1] - got[0] > 8) throw new InvalidOperationException(Words.W("每次结果差太多，再试一次", "The measurements disagree. Try again."));
        return (got[(got.Count - 1) / 2] + got[got.Count / 2]) / 2;
    }

    // 仅内存录音，既不开麦也不播放。
    internal static int CheckAlignment() {
        double[] chirp = Sweep(); double q;
        var sound = new List<float>(new float[2 * R]);
        sound[R] = 0.8f;
        Find(sound, R, chirp, 1, out q);
        if (q >= 6) return 1;
        var random = new Random(29);
        for (int i = 0; i < sound.Count; i++) sound[i] = (float)(random.NextDouble() * 0.1 - 0.05);
        Find(sound, R, chirp, 1, out q);
        if (q >= 6) return 2;
        for (int i = 0; i < chirp.Length; i++) sound[R + 441 + i] += (float)(chirp[i] * 0.025);
        double late = Find(sound, R, chirp, 1, out q);
        if (q <= 6 || Math.Abs(late - 0.01) > 0.0005) return 3;
        try { ConsistentDelay(new List<double> { 1, double.NaN }); return 4; } catch (InvalidOperationException) { }
        try { ConsistentDelay(new List<double> { 1, 4, 9.1 }); return 5; } catch (InvalidOperationException) { }
        if (ConsistentDelay(new List<double> { 1, 9 }) != 5 || ConsistentDelay(new List<double> { -12, -14, -9 }) != -12) return 6;
        return 0;
    }

    double Record(Endpoint mic, double seconds, List<float> o, out int rate) {
        Stream2 s = new Stream2(mic, 0, 5000000); IAudioCaptureClient c = s.Service<IAudioCaptureClient>(); rate = s.Rate; double at = double.NaN; long end = Clock.Nanos() + (long)(seconds * 1e9);
        Endpoint.Ok(s.Client.Start(), Words.W("麦克风", "microphone"));
        try {
            while (Clock.Nanos() < end) {
                int next; Endpoint.Ok(c.GetNextPacketSize(out next), Words.W("麦克风", "microphone"));
                while (next > 0) { IntPtr p; int n, f; long a, b; Endpoint.Ok(c.GetBuffer(out p, out n, out f, out a, out b), Words.W("麦克风", "microphone")); if (double.IsNaN(at)) at = b * 1e-7; float[] d = s.Read(p, n, (f & 2) != 0); for (int i = 0; i < n; i++) o.Add(d[i * s.Channels]); c.ReleaseBuffer(n); c.GetNextPacketSize(out next); }
                Thread.Sleep(5);
            }
        } finally { s.Client.Stop(); }
        if (double.IsNaN(at)) throw new Exception(Words.W("麦克风没声音", "The microphone gives no sound")); return at;
    }

    /// 在预计时刻前后 0.45 秒里找扫频声，返回偏了多少秒；q = 峰值比平均高多少倍
    static double Find(List<float> rec, int rate, double[] chirp, double expect, out double q) {
        int m = (int)((long)chirp.Length * rate / R); double[] c = new double[m]; for (int i = 0; i < m; i++) { double x = (double)i * R / rate; int k = (int)x; c[i] = k + 1 < chirp.Length ? chirp[k] + (chirp[k + 1] - chirp[k]) * (x - k) : 0; }
        int lo = Math.Max(0, (int)((expect - 0.45) * rate)), hi = Math.Min(rec.Count - m, (int)((expect + 0.45) * rate)); q = 0; if (hi <= lo) return 0;
        double[] v = new double[hi - lo]; double sum = 0, best = 0; int at = 0;
        System.Threading.Tasks.Parallel.For(lo, hi, delegate(int s) { double a = 0; for (int i = 0; i < m; i += 2) a += rec[s + i] * c[i]; v[s - lo] = Math.Abs(a); });
        for (int i = 0; i < v.Length; i++) { sum += v[i]; if (v[i] > best) { best = v[i]; at = i; } }
        // 取第一个够高的峰，别被墙面反射带偏
        for (int i = 0; i < at; i++) if (v[i] > best * 0.6) { int j = i; while (j + 1 < v.Length && j < i + rate / 1000 && v[j + 1] > v[j]) j++; at = j; break; }
        // 搜索时隔点计算，确认时核对完整波形。孤立的敲击有高峰均比，但没有扫频的形状。
        double energy = 0, template = 0, dot = 0;
        for (int i = 0; i < m; i++) {
            double sample = rec[lo + at + i];
            dot += sample * c[i];
            energy += sample * sample;
            template += c[i] * c[i];
        }
        double scale = Math.Sqrt(energy * template);
        if (!(scale > 0 && Math.Abs(dot) / scale >= 0.09)) return 0;
        q = best / (sum / v.Length + 1e-12); return (double)(lo + at) / rate - expect;
    }
}
