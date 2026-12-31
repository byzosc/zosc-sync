package android.os;
/** Unit tests run on a computer, where Android's clock does not exist. This takes its place. */
public final class SystemClock {
    private static volatile long skipped = 0;
    public static long elapsedRealtimeNanos() { return System.nanoTime() + skipped; }
    public static long elapsedRealtime() { return elapsedRealtimeNanos() / 1_000_000L; }

    /** Puts the clock forward. To the app it looks as if it had been held up for so long. */
    public static void skip(long ms) { skipped += ms * 1_000_000L; }
}
