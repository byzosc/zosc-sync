// 按发送包推进时间，直接跑引擎用的 NetworkBuffer。不等真实时钟，不用声卡。
using System;

static class NetworkBufferTest {
    const int Rate = 44100, Frames = 352;
    const double BlockMs = Frames * 1000.0 / Rate;

    static void Check(bool ok, string what) {
        if (!ok) throw new Exception("网络缓冲：" + what);
    }

    sealed class Stream {
        public readonly NetworkBuffer Buffer;
        public readonly double SamplesPerMs;
        public double Position;
        public long Written;

        public Stream(int rate) {
            Buffer = new NetworkBuffer(rate, Rate, Frames);
            SamplesPerMs = rate / 1000.0;
        }

        public bool Tick(long written, bool allowSkip = false) {
            Check(written >= Written, "模拟输入倒退");
            Written = written;
            double before = Position, step;
            bool play = Buffer.Prepare(Written, ref Position, out step);
            Check(Buffer.TargetMs >= 40 && Buffer.TargetMs <= 200, "目标越界");
            Check(Position == before || (play && allowSkip && Position > before), "读头跳动");
            Check(Math.Abs(Buffer.LagMs - (Written - Position) / SamplesPerMs) < 0.001, "积压量不符");
            if (!play) return false;
            Check(Math.Abs(step * Rate / (SamplesPerMs * 1000) - 1) <= 0.003001, "调速过大");
            long last = (long)Math.Floor(Position + step * (Frames - 1));
            Check(last + Ring.LookAhead < Written, "包尾不够插值");
            Position += step * Frames;
            return true;
        }
    }

    // 按输入采样率每 10 或 20 ms 到一包。用最后两秒的实际积压检查恢复速度。
    static double Steady(Stream s, int seconds, int packetMs, bool starting, int ppm = 0) {
        long start = s.Written;
        double sum = 0; int count = 0;
        bool playing = !starting;
        for (int i = 1; i * BlockMs <= seconds * 1000; i++) {
            double ms = i * BlockMs;
            int packets = (int)(ms * (1 + ppm / 1000000.0) / packetMs);
            bool play = s.Tick(start + (long)Math.Round(packets * packetMs * s.SamplesPerMs));
            if (!playing && play) {
                Check(s.Buffer.LagMs >= 40 && s.Buffer.LagMs <= 60, "起播水位");
                playing = true;
            }
            Check(play || (!playing && ms < 70), "平稳时断粮或起播太晚");
            if (ms >= 20000) Check(s.Buffer.TargetMs <= 60, "平稳 20 秒后目标仍过高");
            if (ms > (seconds - 2) * 1000) { sum += s.Buffer.LagMs; count++; }
        }
        double mean = sum / count;
        Check(s.Buffer.TargetMs <= 60 && mean >= 40 && mean <= 60, "平稳后仍积压 " + mean + " ms");
        return mean;
    }

    static double Jitter() {
        Stream s = new Stream(48000);
        Check(s.Tick(2400), "抖动前起播");
        // 每 100 ms 的头三包等到第四包一起到，间隔从 10 ms 变成 40 ms，平均速率不变。
        double peak = 0, sum = 0; int count = 0;
        for (int i = 1; i * BlockMs < 15000; i++) {
            int packets = (int)(i * BlockMs / 10);
            if (packets % 10 < 4) packets -= packets % 10;
            Check(s.Tick(2400 + packets * 480), "短时抖动触发了断粮");
            peak = Math.Max(peak, s.Buffer.TargetMs);
            if (i * BlockMs > 13000) { sum += s.Buffer.LagMs; count++; }
        }
        Check(peak > 60 && peak < 100 && sum / count > 60, "抖动时没有适量增加缓冲");
        Steady(s, 20, 10, false);
        return peak;
    }

    static double Refill(int rounds, int seconds) {
        Stream s = new Stream(48000);
        Check(s.Tick(2400), "断粮前起播");
        for (int round = 0; round < rounds; round++) {
            double old = s.Buffer.TargetMs;
            int blocks = 0;
            while (s.Tick(s.Written)) Check(++blocks < 30, "输入停了还在读");
            double target = s.Buffer.TargetMs;
            Check(target > old || old == 200, "断粮后目标没升");
            for (int i = 0; i < 500; i++)
                Check(!s.Tick(s.Written) && s.Buffer.TargetMs == target, "一次断粮重复调节");
            long full = (long)Math.Ceiling(s.Position + target * s.SamplesPerMs);
            Check(!s.Tick(full - 1), "差一个采样就提前恢复");
            Check(s.Tick(full), "攒够了没有恢复");
        }
        if (rounds == 1) Check(s.Buffer.TargetMs <= 120, "一次断粮就升得太高");
        else Check(s.Buffer.TargetMs == 200, "反复断粮没有封顶");
        return Steady(s, seconds, 10, false);
    }

    // 用真实的环形缓冲和插值器读六包。第七包的末尾缺右侧采样，必须整包等。
    static void PacketEdge(int rate) {
        Ring ring = new Ring();
        NetworkBuffer buffer = new NetworkBuffer(rate, Rate, Frames);
        double position = Ring.History, step;
        int count = Ring.History + (int)((7 * Frames - 1) * (double)rate / Rate) + Ring.LookAhead - 1;
        for (int i = 0; i < count; i++) ring.Add(0.5f, -0.5f);
        ring.Commit();
        for (int n = 0; n < 6; n++) {
            Check(buffer.Prepare(ring.Written, ref position, out step), "完整的包没读");
            for (int i = 0; i < Frames; i++, position += step) {
                float l, r;
                ring.At(position, out l, out r);
                Check(Math.Abs(l - 0.5f) < 0.0001 && Math.Abs(r + 0.5f) < 0.0001, "插值读到空白");
            }
        }
        Check(!buffer.Prepare(ring.Written, ref position, out step), "插值右侧不够仍开始读");
    }

    static void Backlog() {
        Stream s = new Stream(44100);
        Check(s.Tick(Rate * 3, true) && s.Buffer.LagMs <= 60, "启动时积压没有跳过");
        while (s.Tick(s.Written)) { }
        Check(s.Tick(s.Written + Rate / 2, true) && s.Buffer.LagMs <= s.Buffer.TargetMs + 1, "断粮后集中补到的旧包没有跳过");
        Check(s.Tick(s.Written + Rate * 2, true) && s.Buffer.LagMs <= s.Buffer.TargetMs + 1, "播放中积压没有跳过");
    }

    // Delay complete ten- or twenty-millisecond writes, then deliver all
    // outstanding samples together. This is a timeline, not a real recording.
    static long LateBatch(int rate, int packetMs, int heldMs, int interval, int events, int offset, int maxGaps) {
        Stream s = new Stream(rate);
        int first = 2500 + offset, last = first + interval * (events - 1);
        int maxDelivery = 0, previous = 0;
        bool started = false;
        for (int i = 1; i * BlockMs < last + 2000; i++) {
            int now = (int)(i * BlockMs);
            int stamp = now / packetMs * packetMs;
            if (stamp >= first && stamp < last + heldMs) {
                int within = (stamp - first) % interval;
                if (within < heldMs) stamp -= within + packetMs;
            }
            maxDelivery = Math.Max(maxDelivery, stamp - previous);
            previous = stamp;
            bool play = s.Tick((long)Math.Round(stamp * s.SamplesPerMs));
            if (started && !play) Check(now >= first && now < last + heldMs + 250, "平稳路段补静音");
            if (play) started = true;
        }
        Check(started && maxDelivery == heldMs + packetMs, "到达时间不符");
        Check(s.Buffer.Gaps <= maxGaps, "重复迟到时过早恢复");
        Console.WriteLine("batch rate={0} packet={1} spacing={2} events={3} gaps={4} pad={5} ms={6:F2}",
            rate, packetMs, maxDelivery, events, s.Buffer.Gaps, s.Buffer.PaddedFrames, s.Buffer.PaddedFrames * 1000.0 / Rate);
        return s.Buffer.PaddedFrames;
    }

    static void Recovery() {
        long worst = 0;
        foreach (int rate in new[] { 44100, 48000 }) {
            // Two short stalls separated by stable playback. Once a full
            // reserve is back, don't wait out the entire raised target.
            long shortStalls = LateBatch(rate, 20, 40, 30000, 2, 0, 2);
            Check(shortStalls <= 14 * Frames, "已追上并留够余量，仍等到完整回填");
            foreach (int packet in new[] { 10, 20 }) {
                long frames = LateBatch(rate, packet, 60, 30000, 2, 0, 2);
                worst = Math.Max(worst, frames);
            }
        }
        Check(LateBatch(48000, 10, 20, 2000, 8, 0, 0) == 0, "缓冲仍有数据时不应停播");
        LateBatch(48000, 10, 60, 2000, 8, 0, 1);
        LateBatch(8000, 10, 70, 200, 6, 60, 1);
        Check(worst <= 17 * Frames, "较大波动不能比原先多补静音");
    }

    static void ClipBoundary(int rate) {
        Ring ring = new Ring();
        for (int i = 0; i < 64; i++) ring.Add(-1f, 1f);
        ring.Commit();
        long start = ring.Written;
        for (int i = 0; i < rate / 50; i++) ring.Add(0.5f, -0.25f);
        ring.Commit();
        long end = ring.Written;
        NetworkBuffer buffer = new NetworkBuffer(rate, Rate, Frames);
        double pos = start, step;
        for (int i = 0; i < 25; i++)
            Check(!buffer.PrepareOutput(end, ref pos, out step) && pos == start, "short clip read too soon");
        int waits = 0;
        while (!buffer.PrepareOutput(end, ref pos, out step)) Check(++waits < 5, "clip stuck");
        // New data arrives during the drain. It must not extend the fixed limit
        // or contribute to the interpolation window of this clip.
        for (int i = 0; i < rate / 50; i++) ring.Add(-0.75f, 0.25f);
        ring.Commit();
        int played = 0;
        while (pos < end) {
            Check(buffer.DrainEnd == end && step > 0, "changed clip end");
            for (int i = 0; i < Frames && pos < end; i++, pos += step) {
                float l, r;
                ring.AtNetwork(pos, start, end, out l, out r);
                Check(Math.Abs(l - 0.5f) < 0.0001 && Math.Abs(r + 0.25f) < 0.0001, "mixed neighboring clip");
                played++;
            }
            if (pos < end) Check(buffer.PrepareOutput(ring.Written, ref pos, out step), "drain interrupted");
        }
        Check(Math.Abs(played - 882) <= 1, "wrong clip length");
        pos = end;
        Check(!buffer.PrepareOutput(ring.Written, ref pos, out step) && pos == end, "next clip skipped");
        float a, b;
        ring.AtNetwork(pos, end, ring.Written, out a, out b);
        Check(Math.Abs(a + 0.75f) < 0.0001 && Math.Abs(b - 0.25f) < 0.0001, "old tail in next clip");
    }

    static void LateBlock(int latency) {
        var b = new NetworkBuffer(48000, Rate, Frames);
        double pos = 0, step;
        Check(!b.CanWait(0, pos, 0, latency, 0), "must not delay startup");
        long maxWait = 0, clock = 0;
        for (long frame = 0; frame < Rate * 6; frame += Frames) {
            long due = (frame + Frames) * 1000000000L / Rate;
            clock = Math.Max(due, clock);
            long written;
            while (true) {
                long ms = clock / 1000000;
                written = (ms >= 2500 && ms < 2560 ? 249 : ms / 10) * 480;
                if (!b.CanWait(written, pos, clock - due, latency, 0)) break;
                Check(!b.CanWait(written, pos, 31000001, latency, 0), "retry exceeds block budget");
                Check(!b.CanWait(written, pos, 0, 11025, -200), "too close to speaker deadline");
                clock += 1000000;
                maxWait = Math.Max(maxWait, clock - due);
            }
            if (b.PrepareOutput(written, ref pos, out step)) pos += step * Frames;
        }
        Check(maxWait > 0 && maxWait <= 32000000 && b.Gaps == 0 && b.PaddedFrames == 0 &&
              b.DrainEnd == 0, "late batch inserted silence or drained early");
        Console.WriteLine("PASS late input latency={0} maxWaitMs={1} gaps=0 pad=0", latency, maxWait / 1000000);
    }

    public static void Run() {
        foreach (int latency in new[] { 11025, 22050, 66150 }) LateBlock(latency);
        foreach (int rate in new[] { 8000, 44100, 48000, 96000, 192000 }) ClipBoundary(rate);
        Console.WriteLine("PASS clip boundary, adjacent write and restart at five rates");
        var test = new Stream(44100);
        Check(!test.Tick(0) && test.Buffer.PaddedFrames == 0, "启动缓冲不算断音");
        Check(test.Tick(2600), "首段已就绪");
        while (test.Tick(2600)) { }
        Check(!test.Tick(2600) && test.Buffer.Gaps == 1 && test.Buffer.PaddedFrames == Frames * 2,
            "同一次断粮应只计一次，补静音须逐包累计");
        long full = (long)Math.Ceiling(test.Position + test.Buffer.TargetMs * test.SamplesPerMs);
        Check(test.Tick(full), "水位恢复后能继续播放");
        while (test.Tick(full)) { }
        Check(test.Buffer.Gaps == 2 && test.Buffer.PaddedFrames == Frames * 3, "再次断粮单独计数");
        double low = 200, high = 0;
        foreach (int rate in new[] { 8000, 44100, 48000, 192000 })
            foreach (int packet in new[] { 10, 20 }) {
                double mean = Steady(new Stream(rate), 15, packet, true);
                low = Math.Min(low, mean); high = Math.Max(high, mean);
            }
        foreach (int ppm in new[] { -200, 200 }) Steady(new Stream(48000), 60, 10, true, ppm);
        PacketEdge(8000); PacketEdge(48000); PacketEdge(192000);
        double peak = Jitter(), once = Refill(1, 25), after = Refill(5, 60);
        Backlog();
        Recovery();
        Console.WriteLine("平稳均值 {0:F2}–{1:F2} ms，抖动目标峰值 {2:F1} ms，单次和反复断粮后恢复均值 {3:F1}、{4:F1} ms", low, high, peak, once, after);
    }
}
