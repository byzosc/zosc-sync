// 全程序用的一只钟。
using System.Diagnostics;

static class Clock {
    static readonly long F = Stopwatch.Frequency;
    /// 纳秒，跟 WASAPI 给的 QPC 时间是同一只钟
    public static long Nanos() { long t = Stopwatch.GetTimestamp(); return t / F * 1000000000L + t % F * 1000000000L / F; }
}
