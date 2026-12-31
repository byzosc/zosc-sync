// 声音的环形缓冲，带重采样。
using System;
using System.Threading;

/// 立体声环形缓冲，按绝对序号取
class Ring {
    const int Size = 1 << 18, Mask = Size - 1; // 44.1k 下约 6 秒
    readonly float[] l = new float[Size], r = new float[Size];
    long w;
    public long Written { get { return Interlocked.Read(ref w); } }
    public void Add(float a, float b) { l[w & Mask] = a; r[w & Mask] = b; w++; }
    public void Commit() { Thread.MemoryBarrier(); }

    const int Taps = 32, Phases = 512;
    public const int History = Taps / 2 - 1, LookAhead = Taps / 2; // At 所需的左右采样数
    static readonly float[] K = Kernel();
    static float[] Kernel() {
        float[] k = new float[(Phases + 1) * Taps];
        for (int p = 0; p <= Phases; p++) {
            double sum = 0; double f = (double)p / Phases;
            for (int t = 0; t < Taps; t++) {
                double x = t - History - f, c = 0.455 * 2, s = Math.Abs(x) < 1e-9 ? c : Math.Sin(Math.PI * c * x) / (Math.PI * x), u = x / (Taps / 2.0);
                double win = Math.Abs(u) >= 1 ? 0 : 0.42 + 0.5 * Math.Cos(Math.PI * u) + 0.08 * Math.Cos(2 * Math.PI * u);
                k[p * Taps + t] = (float)(s * win); sum += s * win;
            }
            for (int t = 0; t < Taps; t++) k[p * Taps + t] /= (float)sum;
        }
        return k;
    }

    /// 在小数位置 pos 上插值
    public void At(double pos, out float a, out float b) {
        AtNetwork(pos, -1, 0, out a, out b);
    }

    // Outside a bounded clip extend its endpoint for interpolation only.
    // Never include samples before the selection or after a committed tail.
    public void AtNetwork(double pos, long first, long end, out float a, out float b) {
        long i = (long)Math.Floor(pos); double fr = (pos - i) * Phases; int p = (int)fr; float m = (float)(fr - p); int k0 = p * Taps, k1 = k0 + Taps; long s = i - History;
        float x = 0, y = 0;
        long limit = end == 0 ? w : end;
        if (s > w - Size && i >= first && i < limit &&
            (end != 0 || s + Taps <= limit) && (first >= 0 || s >= 0)) {
            bool edge = s < first || s + Taps > limit;
            for (int t = 0; t < Taps; t++) {
                float c = K[k0 + t] + (K[k1 + t] - K[k0 + t]) * m;
                long index = edge ? Math.Max(first, Math.Min(limit - 1, s + t)) : s + t;
                long q = index & Mask;
                x += l[q] * c; y += r[q] * c;
            }
        }
        a = x; b = y;
    }
}
