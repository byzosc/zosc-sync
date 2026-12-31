// 远端主机已经算好每一帧的播放时间和音量。当地声卡报告的是 QPC 纳秒。
using System;
using System.Collections.Generic;

sealed class TimedSpeaker {
    const int Frames = 352;
    const double Hz = 44100.0 / 1000000;
    sealed class Part {
        public long At;
        public byte[] Bytes;
        public float Read(int i) { return (short)(Bytes[i * 2] | Bytes[i * 2 + 1] << 8) / 32768f; }
    }
    readonly Queue<Part> blocks = new Queue<Part>();
    readonly object gate = new object();
    long sequence, frame, at, last, bestRoundTrip;
    int probes;
    double offset;

    public void Flush() { lock (gate) { blocks.Clear(); sequence = 0; } }
    public void Reset() {
        lock (gate) {
            Flush();
            probes = 0; last = 0; bestRoundTrip = 0; offset = 0;
        }
    }
    public bool Probe(long t1, long t2, long t3, long t4) {
        if (t1 <= 0 || t2 <= 0 || t3 < t2 || t4 < t1 || t4 - t1 > 160000 || t3 - t2 > t4 - t1) return false;
        double sample = ((double)t2 - t1 + ((double)t3 - t4)) * 0.5;
        long roundTrip = (t4 - t1) - (t3 - t2);
        lock (gate) {
            // A one-sided delay can look like a jump of half the round trip.
            // Keep a valid schedule if the current estimate still fits the bounds.
            if (probes >= 2 && t4 - last <= 4000000 && roundTrip > bestRoundTrip + 1000 &&
                Math.Abs(sample - offset) <= roundTrip * 0.5 + 1000) {
                last = t4;
                return true;
            }
            if (probes > 0 && (Math.Abs(sample - offset) > 20000 || t4 - last > 4000000)) { Flush(); probes = 0; }
            if (probes == 0 || roundTrip < bestRoundTrip) bestRoundTrip = roundTrip;
            offset = probes == 0 ? sample : offset + (sample - offset) * (probes < 3 ? 0.5 : 0.08);
            probes++; last = t4; return true;
        }
    }
    public bool Push(long stream, long index, long when, byte[] pcm, long now) {
        lock (gate) {
            if (stream <= 0 || index < 0 || when <= 0 || pcm == null || pcm.Length != 4 * Frames ||
                probes < 2 || now - last > 4000000 || when < now + offset - 8000 || when > now + offset + 3400000) return false;
            if (sequence != stream) Flush();
            else {
                if (index <= frame) return false;
                if (Math.Abs((when - at) - (index - frame) / Hz) > 5000) Flush();
            }
            sequence = stream; frame = index; at = when;
            while (blocks.Count >= 448) blocks.Dequeue();
            blocks.Enqueue(new Part { At = when, Bytes = pcm }); return true;
        }
    }
    public bool Fill(double heard, int rate, int channels, int count, float[] data) {
        Array.Clear(data, 0, count * channels);
        bool sound = false;
        lock (gate) {
            double start = heard / 1000;
            if (probes < 2 || start - last > 4000000) { Flush(); return false; }
            start += offset;
            for (int i = 0; i < count && blocks.Count != 0; ++i) {
                double t = start + i * 1000000.0 / rate;
                while (blocks.Count > 0 && (t - blocks.Peek().At) * Hz >= Frames) blocks.Dequeue();
                if (blocks.Count == 0) break;
                Part p = blocks.Peek();
                double x = (t - p.At) * Hz;
                if (x < 0) continue;
                int a = (int)x, b = Math.Min(a + 1, Frames - 1);
                float f = (float)(x - a);
                float left = p.Read(2 * a) * (1-f) + p.Read(2 * b) * f;
                float right = p.Read(2 * a + 1) * (1-f) + p.Read(2 * b + 1) * f;
                if (channels == 1) data[i] = (left + right) / 2;
                else { data[i * channels] = left; data[i * channels + 1] = right; }
                sound = true;
            }
        }
        return sound;
    }
}
