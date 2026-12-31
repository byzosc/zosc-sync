package android.os;
public final class Process {
    public static final int THREAD_PRIORITY_URGENT_AUDIO = -19;
    public static final int THREAD_PRIORITY_AUDIO = -16;
    public static void setThreadPriority(int p) { Thread.currentThread().setPriority(Thread.MAX_PRIORITY); }
}
