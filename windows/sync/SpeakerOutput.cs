// 驱动真实声卡的线程。传给引擎的时间来自声卡的 QPC，和网络音源共用时基。
using System;
using System.Threading;

static class SpeakerOutput {
    public const byte End = 0, Silence = 1, Audio = 2;
    public delegate byte Fill(double heard, bool started, int rate, int channels, int frames, float[] samples);

    public static void Play(Endpoint device, Fill fill) {
        Stream2 s = new Stream2(device, 0, 2000000);
        IAudioRenderClient rc = s.Service<IAudioRenderClient>();
        IAudioClock clock = s.Service<IAudioClock>();
        long frequency;
        Endpoint.Ok(clock.GetFrequency(out frequency), "IAudioClock.GetFrequency");
        int target = Math.Min(s.Buffer, s.Rate * 45 / 1000);
        if (frequency <= 0 || target <= 0 || s.Channels <= 0) throw new InvalidOperationException();
        float[] samples = new float[checked(target * s.Channels)];
        long written = target;
        IntPtr p;
        Endpoint.Ok(rc.GetBuffer(target, out p), "GetBuffer");
        Endpoint.Ok(rc.ReleaseBuffer(target, 2), "ReleaseBuffer");
        Endpoint.Ok(s.Client.Start(), "IAudioClient.Start");
        try {
            while (true) {
                int pad;
                Endpoint.Ok(s.Client.GetCurrentPadding(out pad), "GetCurrentPadding");
                int frames = target - pad;
                if (frames < Math.Max(1, Math.Min(target, s.Rate / 400))) { Thread.Sleep(3); continue; }
                long pos, qpc;
                Endpoint.Ok(clock.GetPosition(out pos, out qpc), "IAudioClock.GetPosition");
                double heard = qpc * 100.0 + (written - (double)pos * s.Rate / frequency) * 1e9 / s.Rate;
                byte action = fill(heard, pos > 0, s.Rate, s.Channels, frames, samples);
                if (action == End) return;
                Endpoint.Ok(rc.GetBuffer(frames, out p), "GetBuffer");
                if (action == Audio) s.Write(p, samples, frames);
                Endpoint.Ok(rc.ReleaseBuffer(frames, action == Audio ? 0 : 2), "ReleaseBuffer");
                written += frames;
            }
        } finally { s.Client.Stop(); s.Client.Reset(); }
    }
}
