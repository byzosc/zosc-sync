// 远程桌面一断开，这个登录就「悬空」了：没有声卡，什么都放不出来。要出声之前先把它接回本机屏幕，再马上锁屏。
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading;

static class Desk {
    [DllImport("user32.dll")] static extern bool LockWorkStation();
    [DllImport("wtsapi32.dll")] static extern bool WTSQuerySessionInformationW(IntPtr server, int session, int cls, out IntPtr buf, out int len);
    [DllImport("wtsapi32.dll")] static extern void WTSFreeMemory(IntPtr p);
    public static bool Redirected() {
        if (Environment.OSVersion.Platform != PlatformID.Win32NT) return false;
        IntPtr p; int len;
        if (!WTSQuerySessionInformationW(IntPtr.Zero, -1, 16, out p, out len)) return false;
        bool remote;
        try { remote = len >= 2 && Marshal.ReadInt16(p) == 2; }
        finally { WTSFreeMemory(p); }
        return remote || (Process.GetCurrentProcess().SessionId != 0 && Detached());
    }

    public static bool Detached() {
        if (Environment.OSVersion.Platform != PlatformID.Win32NT) return false; IntPtr p; int len; if (!WTSQuerySessionInformationW(IntPtr.Zero, -1, 8, out p, out len)) return false;
        int state = Marshal.ReadInt32(p); WTSFreeMemory(p); return state == 4; // WTSDisconnected
    }

    /// 悬空就接回来、锁上，等声卡回来。返回这次有没有动过
    public static bool Attach() {
        if (!Detached()) return false;
        int id = Process.GetCurrentProcess().SessionId;
        using (Process p = Process.Start(new ProcessStartInfo(Environment.SystemDirectory + "\\tscon.exe", id + " /dest:console") { UseShellExecute = false, CreateNoWindow = true })) p.WaitForExit(5000);
        for (int i = 0; i < 30 && Detached(); i++) Thread.Sleep(100);
        if (Detached()) return false;
        for (int i = 0; i < 20 && !LockWorkStation(); i++) Thread.Sleep(50); // 先锁屏再等声卡：不让没锁的桌面亮在屏幕上
        Thread.Sleep(1200); return true;
    }

    /// 返回现在能不能出声；悬空就先接回来
    public static bool Ready() { return Attach() || !Detached(); }
}
