// 在局域网里报到（_oscsync._tcp），手机、Mac 不用填地址就能找到这台电脑。用 Windows 自带的 DNS-SD。
using System;
using System.Runtime.InteropServices;

static class Beacon {
    [StructLayout(LayoutKind.Sequential)] struct Request { public uint Version, Interface; public IntPtr Instance; public Done Callback; public IntPtr Context, Credentials; public int Unicast; }
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate void Done(uint status, IntPtr context, IntPtr instance);
    [DllImport("dnsapi.dll", CharSet = CharSet.Unicode)] static extern IntPtr DnsServiceConstructInstance(string service, string host, IntPtr ip4, IntPtr ip6, ushort port, ushort priority, ushort weight, uint count, string[] keys, string[] values);
    [DllImport("dnsapi.dll")] static extern int DnsServiceRegister(ref Request r, IntPtr cancel);
    static Request request; // 要一直活着，回调里还用

    public static void Start(string name, int port, Action<string> log) {
        try {
            IntPtr i = DnsServiceConstructInstance(name.Replace(".", " ") + "._oscsync._tcp.local", Environment.MachineName + ".local", IntPtr.Zero, IntPtr.Zero, (ushort)port, 0, 0, 3, new[] { "v", "os", "id" }, new[] { "2", "windows", Gate.HostId });
            if (i == IntPtr.Zero) { log("局域网报到失败"); return; }
            request = new Request { Version = 1, Instance = i, Callback = delegate(uint s, IntPtr c, IntPtr x) { log(s == 0 ? "局域网报到好了：" + name : "局域网报到失败 " + s); } };
            int r = DnsServiceRegister(ref request, IntPtr.Zero); if (r != 9506) log("局域网报到失败 " + r); // 9506 = 正在办
        } catch (Exception e) { log("局域网报到失败：" + e.Message); }
    }
}
