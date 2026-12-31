// 只在发送线程上用。每发一包看一次累计收到的采样数，空包和遥控命令都不算到货。
using System;

sealed class NetworkBuffer {
    const double MinMs = 50, MaxMs = 200, RefillBoostMs = 40, MaxCorrection = 0.003;
    readonly double samplesPerMs, blockMs, nominalStep, needed;
    double low, high, elapsedMs, errorMs;
    bool filling = true, started;
    long lastWrite, beforeRefill;
    double noWriteMs, catchUpMs, recoveryFloorMs;
    readonly int framesPerBlock;
    public long Gaps { get; private set; }
    public long DrainEnd { get; private set; }
    public long PaddedFrames { get; private set; }

    public double TargetMs { get; private set; }
    public double LagMs { get; private set; } // 本包开头实际攒着的声音

    // The mix deadline precedes audible output. If one packet is almost
    // ready, allow a bounded retry before draining the tail or committing
    // silence. Never wait past the same block's original deadline + 32 ms.
    public bool CanWait(long written, double position, long lateNs, int latency, double alignmentMs) {
        // Reserve the final millisecond for the pacer's retry sleep.
        if (filling || position < DrainEnd || written - position >= needed ||
            lateNs < 0 || lateNs > 31000000L) return false;
        double earliestMs = latency * blockMs / framesPerBlock + Math.Min(0, alignmentMs) - blockMs;
        return earliestMs >= 200;
    }

    public NetworkBuffer(int inputRate, int outputRate, int frames) {
        framesPerBlock = frames;
        samplesPerMs = inputRate / 1000.0;
        blockMs = frames * 1000.0 / outputRate;
        nominalStep = (double)inputRate / outputRate;
        // 即使按最快的步子取，最后一个采样右边也要够重采样器读。
        needed = (frames - 1) * nominalStep * (1 + MaxCorrection) + 1 + Ring.LookAhead;
        TargetMs = MinMs;
    }

    void Observe() {
        // 看一秒内水位的高低差，包含成批到达和迟到的影响。留 30 ms 余量，
        // 有波动马上抬高，平稳后每秒最多回落 8 ms。时间按发出的音频算。
        low = Math.Min(low, LagMs);
        high = Math.Max(high, LagMs);
        double wanted = Math.Max(MinMs, Math.Min(MaxMs, high - low + 30));
        elapsedMs += blockMs;
        if (elapsedMs >= 1000) {
            TargetMs = Math.Max(wanted, TargetMs - 8);
            low = high = LagMs;
            elapsedMs = 0;
        } else TargetMs = Math.Max(wanted, TargetMs);
    }

    // Finish only the PCM available at the cut. A late write belongs to
    // the next clip, even if it arrives before this one finishes draining.
    public bool PrepareOutput(long written, ref double position, out double step) {
        if (position >= DrainEnd) {
            DrainEnd = 0;
            double available = written - position;
            bool settled = filling && written == lastWrite && noWriteMs + blockMs >= MaxMs;
            if (available <= 0 || (filling ? !settled : available >= needed))
                return Prepare(written, ref position, out step);
            DrainEnd = written;
        }
        LagMs = (DrainEnd - position) / samplesPerMs;
        step = nominalStep;
        return true;
    }

    // 返回 false 时整包补静音，读头不走。返回 true 后调用方按 step 取完整一包。
    public bool Prepare(long written, ref double position, out double step) {
        step = 0;
        double available = written - position;
        LagMs = Math.Max(0, available / samplesPerMs);
        // Count mixer time between PCM writes. Ignore control traffic and
        // require a full startup reserve beyond the measured delivery interval.
        if (written == lastWrite) noWriteMs += blockMs;
        else {
            if (filling && started) catchUpMs = Math.Max(catchUpMs, noWriteMs + blockMs + MinMs);
            lastWrite = written;
            noWriteMs = 0;
        }
        if (!filling && available < needed) {
            Gaps++;
            // Don't shorten recovery on an already unstable stream. Once the
            // previous target exceeds one refill boost, wait for the full target.
            catchUpMs = TargetMs <= MinMs + RefillBoostMs ? TargetMs : MaxMs;
            beforeRefill = PaddedFrames;
            TargetMs = Math.Min(MaxMs, TargetMs + RefillBoostMs);
            filling = true; // 同一次断粮只加一次，等新数据时也不往下调
        }
        if (filling) {
            // Only a burst can reach this reserve in less than the startup
            // interval. A trickle or long outage still needs the full refill.
            double waitMs = (PaddedFrames - beforeRefill) / framesPerBlock * blockMs;
            bool caughtUp = started && waitMs < MinMs && LagMs >= catchUpMs;
            if (caughtUp && LagMs < TargetMs) recoveryFloorMs = TargetMs;
            if (!caughtUp && LagMs < TargetMs) {
                if (started) PaddedFrames += framesPerBlock;
                return false;
            }
        }

        if (filling || LagMs > MaxMs + 50) {
            // 断粮后积压的旧包可能一次全到。允许多攒一个小包，太多就从近处接上。
            if (LagMs > TargetMs + 20) {
                position = written - TargetMs * samplesPerMs;
                LagMs = TargetMs;
            }
            started = true;
            filling = false;
            low = high = LagMs;
            elapsedMs = errorMs = 0;
        } else Observe();

        // After an early restart keep the reserve for repeated stalls. Release
        // it no faster than the resampler can actually take up the difference.
        recoveryFloorMs = Math.Max(0, recoveryFloorMs - MaxCorrection * blockMs);
        double clockTargetMs = Math.Max(TargetMs, recoveryFloorMs);
        // 目标降下来时用小幅调速消化积压，平时不跳读。先平滑约 0.8 秒，限速 ±0.3%。
        errorMs += (LagMs - clockTargetMs - errorMs) * 0.01;
        step = nominalStep * (1 + Math.Max(-MaxCorrection, Math.Min(MaxCorrection, errorMs / 4000)));
        return true;
    }
}
