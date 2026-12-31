// 在局域网里找 AirPlay 音箱和同响主机（多播 DNS）。
using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;

static class Finder {
    public class Found { public string Name, Host, Model, HostId; public int Port; }

    // 只信本轮扫到的记录。DNS 名称不区分大小写，主机编号仍逐字比较。
    const int Most = 64;
    static readonly StringComparer Names = StringComparer.OrdinalIgnoreCase;
    sealed class Instance {
        public readonly Found Device = new Found();
        public string Target;
        public string[] HostLabels;
        public bool Text;
    }

    public static List<Found> Scan(int ms) { return Scan(ms, "_airplay"); }
    public static List<Found> Computers(int ms) { return Scan(ms, "_oscsync"); }

    static List<Found> Scan(int ms, string service) {
        return Scan(ms, service, Dns.GetHostAddresses(Dns.GetHostName()), new IPEndPoint(IPAddress.Parse("224.0.0.251"), 5353));
    }

    // The private test room uses the same scan loop on a temporary unicast endpoint.
    internal static List<Found> Scan(int ms, string service, IPAddress[] local, IPEndPoint all) {
        var h = new Browse(service, local);
        var us = new List<UdpClient>();
        byte[] q = Query(12, service, "_tcp", "local");
        try {
            foreach (IPAddress a in local) {
                byte[] b = a.GetAddressBytes(); if (b.Length != 4 || b[0] == 169 || (b[0] == 100 && b[1] >= 64 && b[1] < 128)) continue;
                UdpClient u = null;
                try { u = new UdpClient(new IPEndPoint(a, 0)); u.Send(q, q.Length, all); us.Add(u); }
                catch { if (u != null) u.Close(); }
            }
            long start = Clock.Nanos(); bool again = false; double next = 60;
            Func<double> t = delegate { return (Clock.Nanos() - start) / 1e6; };
            while (t() < ms) {
                foreach (UdpClient u in us) while (u.Available > 0 && t() < ms) {
                    IPEndPoint p = null;
                    try { byte[] d = u.Receive(ref p); if (p.Port == all.Port) h.Read(d); } catch (SocketException) { break; }
                }
                if (!again && t() > ms * 0.4) { again = true; foreach (UdpClient u in us) try { u.Send(q, q.Length, all); } catch (SocketException) { } }
                // 有些设备只回 PTR，或单独回服务、编号、地址。在原扫描窗口内补问缺的项。
                if (t() >= next && t() < ms) {
                    double elapsed = t();
                    next = elapsed + 60;
                    foreach (byte[] missing in h.Missing(elapsed))
                        foreach (UdpClient u in us) try { u.Send(missing, missing.Length, all); } catch (SocketException) { }
                }
                Thread.Sleep(20);
            }
        } finally { foreach (UdpClient u in us) u.Close(); }
        return h.Results();
    }

    public static void Remember(Found f) { if (Store.Get("podip." + f.Name, "") != f.Host) Store.Set("podip." + f.Name, f.Host); }
    public static List<Found> Digest(IEnumerable<byte[]> packets, string service = "_airplay") {
        var h = new Browse(service, null); foreach (byte[] d in packets) h.Read(d); return h.Results();
    }
    static bool Pod(Found f) { return (f.Model ?? "").StartsWith("AudioAccessory"); }

    static byte[] Query(byte type, params string[] labels) {
        MemoryStream m = new MemoryStream(); m.Write(new byte[] { 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0 }, 0, 12);
        foreach (string l in labels) { byte[] b = Encoding.UTF8.GetBytes(l); m.WriteByte((byte)b.Length); m.Write(b, 0, b.Length); }
        m.Write(new byte[] { 0, 0, type, 0x80, 1 }, 0, 5); return m.ToArray();
    }

    // 保留标签边界，音箱显示名中的句点不能拆成两个 DNS 标签。
    static readonly UTF8Encoding Utf8 = new UTF8Encoding(false, true);
    static string[] Name(byte[] d, ref int p) {
        var labels = new List<string>(); int q = p, end = -1, size = 1;
        for (int i = 0; i < 64; i++) {
            int n = d[q++];
            if (n == 0) { p = end >= 0 ? end : q; return labels.ToArray(); }
            if ((n & 0xC0) == 0xC0) {
                if (end < 0) end = q + 1;
                int target = (n & 0x3F) << 8 | d[q];
                if (target >= q - 1) throw new InvalidDataException();
                q = target; continue;
            }
            if (n > 63 || (size += n + 1) > 255) throw new InvalidDataException();
            labels.Add(Utf8.GetString(d, q, n)); q += n;
        }
        throw new InvalidDataException();
    }

    internal sealed class Browse {
        readonly string service;
        readonly IPAddress[] local;
        readonly Dictionary<string, Instance> entries = new Dictionary<string, Instance>(Names);
        readonly Dictionary<string, List<string>> addresses = new Dictionary<string, List<string>>(Names);
        const int RetryDelayMs = 300, QueryBudget = Most * 3, BatchLimit = 8;
        readonly Dictionary<string, double> retryAt = new Dictionary<string, double>(Names);
        int questions;
        public Browse(string service, IPAddress[] local) { this.service = service; this.local = local; }

        bool IsService(string[] labels, int offset) {
            return labels.Length == offset + 3 && Names.Equals(labels[offset], service) &&
                Names.Equals(labels[offset + 1], "_tcp") && Names.Equals(labels[offset + 2], "local");
        }
        Instance Get(string name) {
            Instance e;
            if (!entries.TryGetValue(name, out e)) {
                if (entries.Count >= Most) return null;
                entries[name] = e = new Instance();
            }
            return e;
        }

        // 分批回复中有一个包丢失，重发 PTR 也未必能补齐。给尚缺的记录一次重问机会。
        // 沿用当前扫描窗口、每批八个和每次扫描的总预算，优先问还没问过的记录。
        bool Due(string key, double elapsed, bool retry) {
            double when;
            bool asked = retryAt.TryGetValue(key, out when);
            if (asked != retry || elapsed < when) return false;
            retryAt[key] = retry ? double.PositiveInfinity : elapsed + RetryDelayMs;
            questions++;
            return true;
        }

        public List<byte[]> Missing(double elapsed = 0) {
            var batch = new List<byte[]>();
            AddMissing(batch, elapsed, false);
            if (elapsed >= RetryDelayMs) AddMissing(batch, elapsed, true);
            return batch;
        }
        void AddMissing(List<byte[]> batch, double elapsed, bool retry) {
            foreach (var pair in entries) {
                if (batch.Count == BatchLimit || questions >= QueryBudget) break;
                string key = pair.Key; Instance e = pair.Value;
                if (e.Device.HostId == "") continue;
                if (e.Target == null && Due("S" + key, elapsed, retry)) batch.Add(Query(33, key, service, "_tcp", "local"));
                if (batch.Count == BatchLimit || questions >= QueryBudget) break;
                if (!e.Text && Due("T" + key, elapsed, retry)) batch.Add(Query(16, key, service, "_tcp", "local"));
                if (batch.Count == BatchLimit || questions >= QueryBudget) break;
                if (e.Target != null && !addresses.ContainsKey(e.Target) && e.HostLabels.Length > 1 &&
                    Names.Equals(e.HostLabels[e.HostLabels.Length - 1], "local") && Due("A" + e.Target, elapsed, retry))
                    batch.Add(Query(1, e.HostLabels));
            }
        }

        public List<Found> Results() {
            var list = new List<Found>();
            foreach (var pair in entries) {
                Instance e = pair.Value; List<string> ips;
                if (e.Target == null || !addresses.TryGetValue(e.Target, out ips)) continue;
                Found f = e.Device;
                f.Name = Gate.Clean(pair.Key);
                if (service == "_oscsync") {
                    // 旧主机可手选。无效或矛盾的编号不参与连接。
                    if (f.HostId == "" || f.Port != 8791) continue;
                    f.Host = ips[0];
                } else {
                    string last = Store.Get("podip." + f.Name, "");
                    f.Host = ips.Contains(last) ? last : ips[0];
                    if (ips.Count > 1) Store.Log("音箱有 " + ips.Count + " 个地址，" + (ips.Contains(last) ? "沿用上次地址" : "选用首个地址"));
                }
                list.Add(f);
            }
            list.Sort(delegate(Found x, Found y) { int a = Pod(x) ? 0 : 1, b = Pod(y) ? 0 : 1; return a != b ? a - b : string.Compare(x.Name, y.Name); });
            return list;
        }

        public void Read(byte[] d) {
            if (d == null || d.Length < 12 || d.Length > 9000 || (d[2] & 0x80) == 0) return;
            try {
                int p = 12, qd = d[4] << 8 | d[5], n = (d[6] << 8 | d[7]) + (d[8] << 8 | d[9]) + (d[10] << 8 | d[11]);
                for (int i = 0; i < qd; i++) { Name(d, ref p); p += 4; }
                for (int i = 0; i < n; i++) {
                    string[] owner = Name(d, ref p);
                    int type = d[p] << 8 | d[p + 1], klass = (d[p + 2] & 127) << 8 | d[p + 3];
                    bool gone = (d[p + 4] | d[p + 5] | d[p + 6] | d[p + 7]) == 0;
                    int len = d[p + 8] << 8 | d[p + 9], start = p + 10; p = start + len;
                    if (klass != 1) continue;
                    if (p > d.Length) {
                        if (type == 16 && IsService(owner, 1)) InvalidText(owner[0]);
                        return;
                    }
                    if (type == 12 && IsService(owner, 0)) {
                        string[] target = Name(d, ref start);
                        if (start != p || !IsService(target, 1)) continue;
                        if (gone) entries.Remove(target[0]); else Get(target[0]);
                    } else if (type == 33 && IsService(owner, 1) && len > 6) {
                        int port = d[start + 4] << 8 | d[start + 5]; start += 6;
                        string[] labels = Name(d, ref start);
                        string at = string.Join(".", labels);
                        if (start != p || at.Length == 0 || port == 0) continue;
                        Instance e;
                        if (gone) {
                            if (entries.TryGetValue(owner[0], out e) && Names.Equals(at, e.Target) && port == e.Device.Port)
                                entries.Remove(owner[0]);
                            continue;
                        }
                        e = Get(owner[0]);
                        if (e == null) continue;
                        if (e.Target == null) { e.Target = at; e.HostLabels = labels; e.Device.Port = port; }
                        else if (service == "_oscsync" && (!Names.Equals(e.Target, at) || e.Device.Port != port))
                            e.Device.HostId = ""; // 别把一台电脑的编号拼到另一台的地址上。
                    } else if (type == 16 && IsService(owner, 1)) {
                        if (gone) { entries.Remove(owner[0]); continue; }
                        Text(owner[0], d, start, p);
                    } else if (type == 1 && len == 4) {
                        string at = string.Join(".", owner);
                        byte[] bytes = new byte[4]; Array.Copy(d, start, bytes, 0, 4);
                        Address(at, new IPAddress(bytes), gone);
                    }
                }
            } catch (InvalidDataException) { } catch (IndexOutOfRangeException) { } catch (ArgumentException) { }
        }

        void Address(string at, IPAddress ip, bool gone) {
            // 先排除本机和不支持的地址，不能因为第一条不可用就丢掉后续的局域网地址。
            if (service == "_oscsync" && local != null && (Gate.Kind(ip) != 1 || Array.IndexOf(local, ip) >= 0)) return;
            List<string> ips;
            if (!addresses.TryGetValue(at, out ips)) {
                if (gone || addresses.Count >= Most * 2) return;
                addresses[at] = ips = new List<string>();
            }
            string value = ip.ToString();
            if (gone) { ips.Remove(value); if (ips.Count == 0) addresses.Remove(at); }
            else if (!ips.Contains(value) && ips.Count < 8) ips.Add(value);
        }
        void InvalidText(string key) {
            if (service != "_oscsync") return;
            Instance e = Get(key); if (e != null) e.Device.HostId = "";
        }
        void Text(string key, byte[] d, int start, int end) {
            Instance e = Get(key); if (e == null) return;
            e.Text = true; Found f = e.Device;
            while (start < end) {
                int l = d[start++];
                if (start + l > end) { InvalidText(key); return; }
                string kv = Encoding.UTF8.GetString(d, start, l); start += l;
                if (kv.StartsWith("model=") && f.Model == null) f.Model = kv.Substring(6);
                if (service == "_oscsync" && kv.StartsWith("id=", StringComparison.OrdinalIgnoreCase)) {
                    string id = kv.Substring(3);
                    f.HostId = Gate.GoodId(id) && (f.HostId == null || f.HostId == id) ? id : "";
                }
            }
        }
    }
}
