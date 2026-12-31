// Windows 声音接口（WASAPI）最小封装
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Threading;

[StructLayout(LayoutKind.Sequential)] struct PropKey { public Guid Id; public int Pid; }
[StructLayout(LayoutKind.Sequential)] struct PropVar { public short Vt, A, B, C; public IntPtr P, Q; }
[Guid("886d8eeb-8cf2-4446-8d02-cdba1dbdcf99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IPropertyStore { [PreserveSig] int GetCount(out int n); [PreserveSig] int GetAt(int i, out PropKey k); [PreserveSig] int GetValue(ref PropKey k, out PropVar v); }
[Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDevice {
    [PreserveSig] int Activate(ref Guid iid, int ctx, IntPtr p, [MarshalAs(UnmanagedType.IUnknown)] out object o);
    [PreserveSig] int OpenPropertyStore(int access, out IPropertyStore s);
    [PreserveSig] int GetId([MarshalAs(UnmanagedType.LPWStr)] out string id);
    [PreserveSig] int GetState(out int state);
}
[Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDeviceCollection { [PreserveSig] int GetCount(out int n); [PreserveSig] int Item(int i, out IMMDevice d); }
[Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDeviceEnumerator {
    [PreserveSig] int EnumAudioEndpoints(int flow, int mask, out IMMDeviceCollection c);
    [PreserveSig] int GetDefaultAudioEndpoint(int flow, int role, out IMMDevice d);
    [PreserveSig] int GetDevice([MarshalAs(UnmanagedType.LPWStr)] string id, out IMMDevice d);
}
[ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] class MMDeviceEnumerator { }

[Guid("1CB9AD4C-DBFA-4c32-B178-C2F568A703B2"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IAudioClient {
    [PreserveSig] int Initialize(int mode, int flags, long buffer, long period, IntPtr format, IntPtr session);
    [PreserveSig] int GetBufferSize(out int frames);
    [PreserveSig] int GetStreamLatency(out long hns);
    [PreserveSig] int GetCurrentPadding(out int frames);
    [PreserveSig] int IsFormatSupported(int mode, IntPtr format, out IntPtr closest);
    [PreserveSig] int GetMixFormat(out IntPtr format);
    [PreserveSig] int GetDevicePeriod(out long def, out long min);
    [PreserveSig] int Start();
    [PreserveSig] int Stop();
    [PreserveSig] int Reset();
    [PreserveSig] int SetEventHandle(IntPtr h);
    [PreserveSig] int GetService(ref Guid iid, [MarshalAs(UnmanagedType.IUnknown)] out object o);
}
[Guid("C8ADBD64-E71E-48a0-A4DE-185C395CD317"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IAudioCaptureClient { [PreserveSig] int GetBuffer(out IntPtr data, out int frames, out int flags, out long pos, out long qpc); [PreserveSig] int ReleaseBuffer(int frames); [PreserveSig] int GetNextPacketSize(out int frames); }
[Guid("F294ACFC-3146-4483-A7BF-ADDCA7C260E2"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IAudioRenderClient { [PreserveSig] int GetBuffer(int frames, out IntPtr data); [PreserveSig] int ReleaseBuffer(int frames, int flags); }
[Guid("CD63314F-3FBA-4a1b-812C-EF96358728E7"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IAudioClock { [PreserveSig] int GetFrequency(out long f); [PreserveSig] int GetPosition(out long pos, out long qpc); }
[Guid("5CDF2C82-841E-4546-9722-0CF74078229A"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IAudioEndpointVolume {
    [PreserveSig] int A(); [PreserveSig] int B(); [PreserveSig] int C(out int n); [PreserveSig] int D(float f, ref Guid g);
    [PreserveSig] int SetMasterVolumeLevelScalar(float f, ref Guid g); [PreserveSig] int E(out float f); [PreserveSig] int GetMasterVolumeLevelScalar(out float f);
    [PreserveSig] int F(uint n, float f, ref Guid g); [PreserveSig] int G(uint n, float f, ref Guid g); [PreserveSig] int H(uint n, out float f); [PreserveSig] int I(uint n, out float f);
    [PreserveSig] int SetMute(int m, ref Guid g); [PreserveSig] int GetMute(out int m);
}
[Guid("C02216F6-8C67-4B5B-9D00-D008E73E0064"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IAudioMeterInformation { [PreserveSig] int GetPeakValue(out float p); }
[Guid("f8679f50-850a-41cf-9c72-430f290290c8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IPolicyConfig {
    [PreserveSig] int A(); [PreserveSig] int B(); [PreserveSig] int C(); [PreserveSig] int D(); [PreserveSig] int E(); [PreserveSig] int F(); [PreserveSig] int G(); [PreserveSig] int H(); [PreserveSig] int I(); [PreserveSig] int J();
    [PreserveSig] int SetDefaultEndpoint([MarshalAs(UnmanagedType.LPWStr)] string id, int role);
}
[ComImport, Guid("870af99c-171d-4f9e-af0d-e63df40c2bc9")] class PolicyConfigClient { }

class AudioException : Exception { public AudioException(string what, int hr) : base(what + " 0x" + hr.ToString("x8")) { } }

/// 一个声音设备
class Endpoint {
    public string Id, Name;
    public IMMDevice Dev;
    public bool Background;

    public static void Ok(int hr, string what) { if (hr < 0) throw new AudioException(what, hr); }
    static IMMDeviceEnumerator Enum() { return (IMMDeviceEnumerator)(object)new MMDeviceEnumerator(); }

    static Endpoint Wrap(IMMDevice d) {
        Endpoint e = new Endpoint { Dev = d, Name = "" }; d.GetId(out e.Id); IPropertyStore s;
        if (d.OpenPropertyStore(0, out s) == 0) { PropKey k = new PropKey { Id = new Guid("a45c254e-df1c-4efd-8020-67d146a850e0"), Pid = 14 }; PropVar v; if (s.GetValue(ref k, out v) == 0 && v.Vt == 31) e.Name = Marshal.PtrToStringUni(v.P); }
        return e;
    }

    /// 插着、开着、能出声。拔掉的、关掉的按编号照样找得到，只是用不了
    public bool Active { get { int s; return Background || Dev.GetState(out s) == 0 && s == 1; } }

    public static List<Endpoint> All(int flow) {
        List<Endpoint> l = new List<Endpoint>(); IMMDeviceCollection c; int n; Ok(Enum().EnumAudioEndpoints(flow, 1, out c), Words.W("列设备", "list devices")); c.GetCount(out n);
        for (int i = 0; i < n; i++) { IMMDevice d; if (c.Item(i, out d) == 0) l.Add(Wrap(d)); } return l;
    }

    public static Endpoint Default(int flow) { IMMDevice d; return Enum().GetDefaultAudioEndpoint(flow, 0, out d) == 0 ? Wrap(d) : null; }
    public static Endpoint ById(string id) { IMMDevice d; return Enum().GetDevice(id, out d) == 0 ? Wrap(d) : null; }
    public void MakeDefault() { IPolicyConfig p = (IPolicyConfig)(object)new PolicyConfigClient(); for (int r = 0; r < 3; r++) Ok(p.SetDefaultEndpoint(Id, r), Words.W("换默认声卡", "change the default speaker")); }

    public T Get<T>() { Guid g = typeof(T).GUID; object o; Ok(Dev.Activate(ref g, 23, IntPtr.Zero, out o), Words.W("打开 ", "open ") + Name); return (T)o; }

    /// 播放器没接媒体控件时，靠「现在有没有声音」判断在不在放
    public static bool Sounding() {
        try { Endpoint d = Default(0); if (d == null) return false; IAudioMeterInformation m = d.Get<IAudioMeterInformation>(); for (int i = 0; i < 12; i++) { float p; if (m.GetPeakValue(out p) == 0 && p > 0.0001f) return true; Thread.Sleep(20); } } catch (AudioException) { }
        return false;
    }

    public void ReadVolume(out float v, out int mute) {
        if (Background) { SpeakerPipe.ReadVolume(Id, out v, out mute); return; }
        IAudioEndpointVolume e = Get<IAudioEndpointVolume>(); Ok(e.GetMasterVolumeLevelScalar(out v), Words.W("读音量", "read the volume")); e.GetMute(out mute);
    }
    public void WriteVolume(float v, int mute) {
        if (Background) { SpeakerPipe.WriteVolume(Id, v, mute); return; }
        Guid g = Guid.Empty; IAudioEndpointVolume e = Get<IAudioEndpointVolume>(); e.SetMasterVolumeLevelScalar(v, ref g); e.SetMute(mute, ref g);
    }

    // 只有播放端可以跨会话。采集、系统默认设备和麦克风仍属于当前桌面。
    public static Endpoint Speaker(string id) {
        Endpoint here = id == "" ? Default(0) : ById(id);
        if (id != "" && here != null && here.Active) return here;
        return SpeakerPipe.Find(id) ?? here;
    }
    public static List<Endpoint> Speakers() {
        List<Endpoint> list = All(0);
        foreach (Endpoint d in SpeakerPipe.Devices())
            if (!list.Exists(delegate(Endpoint other) { return other.Id == d.Id; })) list.Add(d);
        return list;
    }
}

/// 打开的一路声音：格式 + 读写浮点
class Stream2 {
    public IAudioClient Client; public int Rate, Channels, Bits, Buffer; public bool Float;
    float[] tmp = new float[0]; int[] itmp = new int[0]; short[] stmp = new short[0];

    public Stream2(Endpoint e, int flags, long hns) {
        Client = e.Get<IAudioClient>(); IntPtr w; Endpoint.Ok(Client.GetMixFormat(out w), Words.W("读格式", "read the format"));
        int tag = (ushort)Marshal.ReadInt16(w, 0); Channels = Marshal.ReadInt16(w, 2); Rate = Marshal.ReadInt32(w, 4); Bits = Marshal.ReadInt16(w, 14);
        Float = tag == 3 || (tag == 0xFFFE && Marshal.ReadInt32(w, 24) == 3);
        int hr = Client.Initialize(0, flags, hns, 0, w, IntPtr.Zero); Marshal.FreeCoTaskMem(w); Endpoint.Ok(hr, Words.W("启动 ", "start ") + e.Name);
        Endpoint.Ok(Client.GetBufferSize(out Buffer), Words.W("缓冲", "buffer"));
        if (!(Float && Bits == 32) && Bits != 16 && Bits != 32) throw new Exception(e.Name + Words.Format(" 的格式不认识：{0} 位", " has an unknown format: {0} bits", Bits));
    }

    public T Service<T>() { Guid g = typeof(T).GUID; object o; Endpoint.Ok(Client.GetService(ref g, out o), Words.W("声音服务", "sound service")); return (T)o; }

    /// 读成浮点（交错）
    public float[] Read(IntPtr p, int frames, bool silent) {
        int n = frames * Channels; if (tmp.Length < n) tmp = new float[n];
        if (silent) Array.Clear(tmp, 0, n);
        else if (Float) Marshal.Copy(p, tmp, 0, n);
        else if (Bits == 16) { if (stmp.Length < n) stmp = new short[n]; Marshal.Copy(p, stmp, 0, n); for (int i = 0; i < n; i++) tmp[i] = stmp[i] / 32768f; }
        else { if (itmp.Length < n) itmp = new int[n]; Marshal.Copy(p, itmp, 0, n); for (int i = 0; i < n; i++) tmp[i] = itmp[i] / 2147483648f; }
        return tmp;
    }

    public void Write(IntPtr p, float[] d, int frames) {
        int n = frames * Channels;
        if (Float) Marshal.Copy(d, 0, p, n);
        else if (Bits == 16) { if (stmp.Length < n) stmp = new short[n]; for (int i = 0; i < n; i++) stmp[i] = (short)(Math.Max(-1f, Math.Min(1f, d[i])) * 32767); Marshal.Copy(stmp, 0, p, n); }
        else { if (itmp.Length < n) itmp = new int[n]; for (int i = 0; i < n; i++) itmp[i] = (int)(Math.Max(-1.0, Math.Min(1.0, d[i])) * 2147483647.0); Marshal.Copy(itmp, 0, p, n); }
    }
}
