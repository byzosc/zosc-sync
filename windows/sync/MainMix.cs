// 本机环回和网络声源共用的主混音。电脑音箱和附加音箱取同一份左右声道，后环绕只在另一路处理。
using System;
using System.Threading;

// Immutable snapshots at the two edges of a shortage. No per-block logging.
sealed class InputGap {
    public readonly long Index, PaddedFrames;
    public readonly double SinceAudioMs, LateMs, ReadyMs, TargetMs, ResumeMs;
    readonly long before;

    public InputGap(NetworkBuffer buffer, long lastAudio, long deadline, long now) {
        Index = buffer.Gaps;
        before = buffer.PaddedFrames - MainMix.Frames;
        SinceAudioMs = lastAudio == 0 ? double.NaN : Math.Max(0, now - lastAudio) / 1e6;
        LateMs = Math.Max(0, now - deadline) / 1e6;
        ReadyMs = buffer.LagMs;
        TargetMs = buffer.TargetMs;
        PaddedFrames = -1;
    }

    public InputGap(InputGap gap, NetworkBuffer buffer) {
        Index = gap.Index;
        SinceAudioMs = gap.SinceAudioMs; LateMs = gap.LateMs;
        ReadyMs = gap.ReadyMs; TargetMs = gap.TargetMs;
        PaddedFrames = buffer.PaddedFrames - gap.before;
        ResumeMs = buffer.LagMs;
    }
}

sealed class MainMix {
    public const int Rate = 44100, Frames = 352;
    public readonly float[] Left = new float[Frames], Right = new float[Frames];
    readonly Ring input;
    readonly int inputRate;
    readonly NetworkBuffer network;
    readonly NetSource source;
    public InputGap LastInputGap { get; private set; }
    double position = -1, error;
    long firstFrame;
    public double LagMs { get; private set; }
    public long InputGaps { get { return network == null ? 0 : network.Gaps; } }
    public long InputPadFrames { get { return network == null ? 0 : network.PaddedFrames; } }

    public MainMix(Ring capture, int rate) { input = capture; inputRate = rate; }

    public MainMix(NetSource source) : this(source.Ring, source.Rate) {
        this.source = source;
        // 插值核左边的历史也必须是本轮收到的，不能混进改选前的采样。
        firstFrame = input.Written;
        position = firstFrame;
        network = new NetworkBuffer(inputRate, Rate, Frames);
    }

    public static double Alignment(double offsetMs, bool rear) { return offsetMs - (rear ? 12 : 0); }
    public bool CanWait(long lateNs, int latency, double alignmentMs) {
        return source != null && source.Alive &&
            network.CanWait(input.Written, position, lateNs, latency, alignmentMs);
    }
    public static long HeardUs(long originNs, long frame, int latency, double alignmentMs) {
        return originNs / 1000 + (frame + latency) * 1000000L / Rate + (long)Math.Round(alignmentMs * 1000);
    }

    // 本机环回沿用 45 ms 和原来的时钟修正，网络声源才自适应。
    double LocalStep() {
        const double target = 0.045;
        long written = input.Written;
        double lag = written - position;
        if (position < 0 || lag < 40 || lag > inputRate * 0.4) {
            position = Math.Max(0, written - inputRate * target);
            lag = written - position; error = 0;
        }
        error += (lag / inputRate - target - error) * 0.01;
        LagMs = lag * 1000 / inputRate;
        return (double)inputRate / Rate * (1 + Math.Max(-0.003, Math.Min(0.003, error / 4)));
    }

    static short Sample(float v) { return (short)Math.Max(-32768, Math.Min(32767, (int)Math.Round(v * 32768))); }

    public void Read(object owner, long originNs, long frame, int latency, double alignmentMs) {
        Receivers.Bus output = owner == null ? null : Receivers.For(owner);
        short[] pcm = output == null ? null : new short[Frames * 2];
        double step;
        bool play = true;
        if (network == null) step = LocalStep();
        else {
            play = network.PrepareOutput(input.Written, ref position, out step);
            LagMs = network.LagMs;
            if (!play && network.Gaps > 0 && (LastInputGap == null || LastInputGap.Index != network.Gaps)) {
                long deadline = originNs + (frame + Frames) * 1000000000L / Rate;
                LastInputGap = new InputGap(network, source.LastAudioNs, deadline, Clock.Nanos());
            } else if (play && LastInputGap != null && LastInputGap.PaddedFrames < 0) {
                LastInputGap = new InputGap(LastInputGap, network);
            }
        }
        long end = network == null ? 0 : network.DrainEnd;
        for (int i = 0; i < Frames; i++) {
            float l = 0, r = 0;
            if (play && (end == 0 || position < end)) {
                if (network == null) input.At(position, out l, out r);
                else input.AtNetwork(position, firstFrame, end, out l, out r);
                position += step;
            }
            Left[i] = l; Right[i] = r;
            if (pcm != null) { pcm[i * 2] = Sample(l); pcm[i * 2 + 1] = Sample(r); }
        }
        if (end != 0 && position >= end) {
            firstFrame = end;
            position = end; // zero padding must not advance through a future write
        }
        if (output != null) output.Send(frame, HeardUs(originNs, frame, latency, alignmentMs), pcm, originNs);
    }

    // 只给无声测试主机用。网络走收到的原始 PCM，本机模拟 48 kHz 环回，左右标记不同。
    public static MainMix Simulated(NetSource source) {
        return source == null ? new MainMix(new Ring(), 48000) : new MainMix(source);
    }

    public void Simulate(NetSource source, Func<bool> running, Action<MainMix, long, long> read) {
        new Thread(delegate() {
            long origin = Clock.Nanos() + 60000000L;
            for (long frame = 0; (source == null || source.Alive) && running(); frame += Frames) {
                long due = origin + (frame + Frames) * 1000000000L / Rate;
                long wait = due - Clock.Nanos();
                if (wait > 0) Thread.Sleep((int)(wait / 1000000) + 1);
                if ((source != null && !source.Alive) || !running()) break;
                if (source == null) {
                    long end = inputRate * 60 / 1000 + (frame + Frames) * inputRate / Rate;
                    for (long i = input.Written; i < end; i++) input.Add(0.25f, -0.125f);
                    input.Commit();
                }
                read(this, origin, frame);
            }
        }) { IsBackground = true, Name = "test-pacer" }.Start();
    }
}
