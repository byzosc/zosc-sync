// 谁能连这台电脑。本机和自己 Tailscale 里的设备直接放行；局域网里的，第一次要有人在这台电脑上点「允许」；别的一律不理。
using System;
using System.Collections.Generic;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

/// 等着被点「允许」的一台设备。Sound：想放声音；只遥控的是 false
class Visitor { public string Id, Name, Ip, Code; public bool Sound; public volatile int Answer; /* 0 还没点，1 允许，-1 不允许或者作废了 */ public volatile string End = ""; /* 没点就完了是为什么：late 90 秒没人点，left 对方走了，in 它扫码进来了 */ internal long Born, Seen; }

static class Gate {
    /// 弹窗去问，不等结果；点了调 Reply。Answer 变了就把窗收掉
    public static Action<Visitor> Ask = delegate { };
    /// 现在弹窗有没有人看得见：locked 锁着屏，full_screen 有东西占满了屏幕（放片、游戏、投影），都不是就是空的。不是空的就先不弹，对方知道为什么在等
    public static Func<string> Away = delegate { return ""; };
    /// 测试用：本机来的也按局域网设备对待
    public static bool Strict;

    /// 这台电脑的编号：随机的，第一次生成后不变。对方靠它认出局域网地址和 Tailscale 地址是同一台
    public static string HostId { get { lock (lk) { string s = Store.Get("hostid", ""); if (!GoodId(s)) { s = Random(16); Store.Set("hostid", s); } return s; } } }

    static readonly object lk = new object(); static Visitor now;
    // 没等到「允许」的弹窗各是什么时候。十分钟里有三次就先不弹了：换着地址、换着名字来，也刷不了屏
    static readonly List<long> vain = new List<long>(); static long nextAsk;
    class Strike { public int Times; public long Until; public bool Vain; /* 不是点了不允许，是没人点 */ }
    static readonly Dictionary<string, Strike> refused = new Dictionary<string, Strike>();
    static long Sec { get { return Clock.Nanos() / 1000000000L + Skip; } }
    /// 测试用：把表往后拨几秒
    public static long Skip;

    static bool Tail(byte[] b) { return b[0] == 100 && b[1] >= 64 && b[1] <= 127; }
    /// 光看地址：3 本机（从自己的局域网地址连自己也算，见 Trust），2 可能是 Tailscale，1 局域网，0 不理
    public static int Kind(IPAddress a) {
        byte[] b = a.GetAddressBytes(); if (IPAddress.IsLoopback(a)) return 3; if (b.Length != 4) return 0; if (Tail(b)) return 2;
        return b[0] == 10 || (b[0] == 172 && b[1] >= 16 && b[1] <= 31) || (b[0] == 192 && b[1] == 168) ? 1 : 0;
    }

    /// 2 = 直接放行，1 = 要点允许，0 = 不理
    public static int Trust(EndPoint remote, EndPoint local) {
        IPAddress r = ((IPEndPoint)remote).Address, l = ((IPEndPoint)local).Address; int a = r.Equals(l) ? 3 : Kind(r), b = Kind(l), t; if (a == 0 || b == 0) t = 0; else if (a == 3) t = 2; else if (b == 2) t = OnTailscale(l) ? a : 0; else t = 1;
        return Strict ? Math.Min(1, t) : t;
    }

    /// 100.64 开头的地址运营商也在用（手机热点、直接拨号的宽带），得是 Tailscale 那块网卡上的才算自己人
    public static bool OnTailscale(IPAddress local) {
        try {
            foreach (NetworkInterface n in NetworkInterface.GetAllNetworkInterfaces())
                if ((n.Name + " " + n.Description).IndexOf("tailscale", StringComparison.OrdinalIgnoreCase) >= 0)
                    foreach (UnicastIPAddressInformation u in n.GetIPProperties().UnicastAddresses) if (u.Address.Equals(local)) return true;
        } catch (Exception e) { Store.Log("查网卡失败：" + e.Message); }
        return false;
    }

    // ---- 名单 ----

    public static bool GoodId(string id) { return id != null && Regex.IsMatch(id, @"\A[A-Za-z0-9._-]{16,64}\z"); }
    public static bool Known(string id) { return GoodId(id) && Store.Get("trust." + id, "") != ""; }
    public static List<KeyValuePair<string, string>> Allowed() { return Store.Under("trust."); }
    /// 不再允许这台设备；正连着的由 Forgotten 去断开
    public static void Forget(string id) { Store.Remove("trust." + id); lock (lk) Refuse("id " + id, 600, false); Store.Log("不再允许一台设备"); Forgotten(id); } // 它要是还开着，别马上又来弹窗
    public static Action<string> Forgotten = delegate { };
    public static bool Newcomers { get { return Store.Get("newcomers", "1") != "0"; } set { Store.Set("newcomers", value ? 1 : 0); if (value) lock (lk) { refused.Clear(); vain.Clear(); } } }
    /// 扫码进来了一台：说一声，免得被别人先扫了都不知道
    public static Action<string, string> Welcomed = delegate { };

    /// 名字是对方自己报的：去掉控制符、看不见的字符、会把文字方向倒过来的字符，还有我们拿来框名字的引号，免得在弹窗里装成别的话
    public static string Clean(string s) {
        StringBuilder b = new StringBuilder(); foreach (char c in s ?? "") { System.Globalization.UnicodeCategory k = char.GetUnicodeCategory(c); if (!char.IsControl(c) && "\"\\|\u201C\u201D\u300C\u300D\u300E\u300F".IndexOf(c) < 0 && k != System.Globalization.UnicodeCategory.Format && k != System.Globalization.UnicodeCategory.LineSeparator && k != System.Globalization.UnicodeCategory.ParagraphSeparator && b.Length < 40) b.Append(c); }
        string o = b.ToString().Trim(); return o == "" ? Words.W("未命名设备", "Unnamed device") : o;
    }

    // ---- 第一次来的 ----

    static string key = ""; static long keyEnds;
    /// 二维码里的一次性钥匙：能看到这台电脑屏幕的人扫了就进，不用再点。用一次就作废，不用的话 5 分钟作废
    public static string NewKey() { lock (lk) { key = Random(16); keyEnds = Sec + 300; vain.Clear(); return key; } } // 人就在电脑前，弹窗又可以弹了
    static string Random(int n) { byte[] b = new byte[n]; using (RandomNumberGenerator r = RandomNumberGenerator.Create()) r.GetBytes(b); StringBuilder s = new StringBuilder(); foreach (byte x in b) s.Append("abcdefghijklmnopqrstuvwxyz234567"[x & 31]); return s.ToString(); }
    public static void DropKey() { lock (lk) key = ""; }
    public static bool KeyGood { get { lock (lk) return key != "" && keyEnds > Sec; } }

    /// 1 = 可以进，0 = 等着，-1 = 不行：say 给人看，why 给程序看（不行：refused 点了不允许，expired 没人点，many 这阵子不问了，closed 不接新设备；等着：queue 在问别的设备，locked、full_screen 见 Away）。
    /// 等着的隔一两秒来问一次。没来问也先给它留着窗：手机一锁屏就问不了，而人正往电脑这边走
    public static int Check(string id, string name, bool sound, string ip, string with, out string say, out string why) {
        lock (lk) {
            say = why = ""; if (!GoodId(id)) { say = Words.W("设备暗号的格式不对", "That is not a device id"); why = "bad_value"; return -1; }
            bool scanned = with != "" && KeyGood && with == key; if (scanned) key = ""; // 先作废：已经允许过的又扫一遍，钥匙也在网上露过面了
            if (Known(id)) return 1;
            if (scanned) { Store.Set("trust." + id, Clean(name)); refused.Remove(ip); refused.Remove("id " + id); if (now != null && now.Id == id) { now.End = "in"; now.Answer = 1; now = null; } Store.Log("扫码允许 " + Clean(name) + " " + ip); Welcomed(Clean(name), ip); return 1; }
            if (!Newcomers) { say = Words.W("这台电脑现在不接受新设备", "This computer takes no new devices"); why = "closed"; return -1; }
            if (now != null && now.Id != id && Sec - now.Seen > 6) { now.End = "left"; now.Answer = -1; Done(now, false); } // 前一台没在等了，后面有人排着：让位
            Strike s; if (now != null) Over(now); if (refused.TryGetValue(ip, out s) && s.Until > Sec || refused.TryGetValue("id " + id, out s) && s.Until > Sec) { say = s.Vain ? Words.W("电脑上没人点允许，过一会儿再试", "Nobody clicked Allow, try again in a while") : Words.W("电脑上没点允许，过一会儿再试", "The computer did not allow it, try again in a while"); why = s.Vain ? "expired" : "refused"; return -1; }
            if (now == null) {
                vain.RemoveAll(delegate(long t) { return Sec - t > 600; }); if (vain.Count >= 3) { say = Words.W("电脑上先不问新设备了，扫电脑上的二维码可以直接连", "The computer has stopped asking about new devices. The QR code on its screen lets you in"); why = "many"; return -1; }
                if (Sec < nextAsk) { say = Words.W("电脑上刚问过另一台设备，等一下", "The computer has just asked about another device, wait a moment"); why = "queue"; return 0; } // 隔几秒再弹：刚点完「允许」又点一下，不会把下一台也放进来
                why = Away(); if (why != "") { say = why == "locked" ? Words.W("电脑锁着，解锁以后就会问", "The computer is locked. It asks once somebody unlocks it") : Words.W("电脑正在全屏，退出全屏以后就会问", "Something fills the computer\u2019s screen. It asks once that is over"); return 0; }
                now = new Visitor { Id = id, Name = Clean(name), Sound = sound, Ip = ip, Code = Code(), Born = Sec, Seen = Sec }; Store.Log("有新设备想连：" + now.Name + " " + ip); Ask(now);
            }
            if (now.Id != id) { say = Words.W("电脑上正在问另一台设备，等一下", "The computer is asking about another device, wait a moment"); why = "queue"; return 0; }
            now.Seen = Sec; say = Words.W("去电脑上点「允许」，号码 ", "Click Allow on the computer, number ") + now.Code; return 0;
        }
    }

    /// 这次询问完了没有：点过了，或者 90 秒没人点，或者对方走了（45 秒没来问）
    public static bool Over(Visitor v) {
        lock (lk) {
            bool late = Sec - v.Born > 90; if (v.Answer == 0 && (late || Sec - v.Seen > 45)) { v.End = late ? "late" : "left"; v.Answer = -1; if (late) Refuse(v.Ip, 5, false).Vain = true; Done(v, false); }
            return v.Answer != 0;
        }
    }

    static void Done(Visitor v, bool ok) { if (now == v) now = null; if (!ok) vain.Add(Sec); nextAsk = Sec + 3; }

    static string Code() { byte[] b = new byte[4]; using (RandomNumberGenerator r = RandomNumberGenerator.Create()) r.GetBytes(b); return (BitConverter.ToUInt32(b, 0) % 10000).ToString("0000"); }

    /// 不允许一次停 1 分钟，再来 10 分钟，再来一天
    static Strike Refuse(string ip, int seconds, bool count) {
        Strike s; if (!refused.TryGetValue(ip, out s)) { if (refused.Count > 1000) refused.Clear(); refused[ip] = s = new Strike(); }
        if (count) { s.Times++; seconds = s.Times == 1 ? 60 : s.Times == 2 ? 600 : 86400; } s.Until = Sec + seconds; s.Vain = false; return s;
    }

    /// 弹窗里点了
    public static void Reply(Visitor v, bool ok) {
        lock (lk) {
            if (v.Answer != 0) return; v.Answer = ok ? 1 : -1; Done(v, ok);
            if (ok) { Store.Set("trust." + v.Id, v.Name); refused.Remove(v.Ip); } else Refuse(v.Ip, 0, true); Store.Log((ok ? "允许 " : "不允许 ") + v.Name + " " + v.Ip);
        }
    }
}

/// 门厅：还没认出是谁的连接待的地方。一个地址只许几条；满了就请走待得最久的，新来的总有位置，谁也占不死
class Lobby {
    class Seat { public string Ip; public Action Close; }
    readonly int all, each; readonly LinkedList<Seat> l = new LinkedList<Seat>();
    public Lobby(int all, int each) { this.all = all; this.each = each; }
    /// 没位置返回 null
    public object Enter(string ip, Action close) {
        Seat s = new Seat { Ip = ip, Close = close }, old = null;
        lock (l) { int k = 0; foreach (Seat x in l) if (x.Ip == ip) k++; if (k >= each) return null; if (l.Count >= all) { old = l.First.Value; l.RemoveFirst(); } l.AddLast(s); }
        if (old != null) old.Close(); return s;
    }
    public void Leave(object s) { lock (l) l.Remove((Seat)s); }
}

/// 同时能连多少：总数和每个地址各有上限，免得一台设备把线程占光
class Limit {
    readonly int all, each; int n; readonly Dictionary<string, int> by = new Dictionary<string, int>();
    public Limit(int all, int each) { this.all = all; this.each = each; }
    public bool Enter(string ip) { lock (by) { int k; by.TryGetValue(ip, out k); if (n >= all || k >= each) return false; n++; by[ip] = k + 1; return true; } }
    public void Leave(string ip) { lock (by) { n--; if (--by[ip] == 0) by.Remove(ip); } }
}
