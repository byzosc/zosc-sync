// 8788 端口的小 HTTP：浏览器打开就是遥控（remote.html），GET /api/state 查状态，POST /api/do 正文放一条命令。谁能连见 Gate.cs。
// 旧手机版（1.5）的遥控接口还留着：GET /state，POST /volume?v=、/mute?m=、/media/…、/sync/…，只给自己 Tailscale 里的设备，要带 X-OscSync 头。
using System;
using System.IO;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

static class Web {
    public const int Port = 8788;
    static readonly Limit own = new Limit(64, 64); static readonly Lobby lobby = new Lobby(96, 12);

    class Ask { public string Method = "", Path = "", Head = "", Body = ""; public string Get(string k) { Match m = Regex.Match(Head, "\r\n" + Regex.Escape(k) + ":[ \t]*([^\r\n]*)", RegexOptions.IgnoreCase); return m.Success ? m.Groups[1].Value.Trim() : ""; } }
    class Answer { public int Code = 200; public string Type = "application/json; charset=utf-8", Body = "{}"; public string More = ""; public byte[] Raw; public static Answer No(int code, string why, string word = "") { return new Answer { Code = code, Body = "{\"error\":" + Remote.Q(why) + (word == "" ? "" : ",\"errorCode\":\"" + word + "\"") + "}" }; } }

    // 只有实际监听的端口能出现在扫码页。主端口恢复后，已扫码的浏览器仍用原来的来源。
    static volatile int primary, shared;
    public static int Bound { get { int port = primary; return port != 0 ? port : shared; } }
    public static bool Open { get { return Bound != 0; } }
    public static bool Sharing { get { return primary == 0 && shared != 0; } }

    /// 手机该打开的网址：家里的网；没有就是空的。有好几块网卡时，有网关的（真上网的那块）优先
    public static string Near() { return Url(1); }
    public static string Tail() { return Url(2); }
    static string Url(int kind) {
        int port = Bound;
        if (port == 0) return "";
        string best = ""; int top = -1;
        try {
            foreach (NetworkInterface n in NetworkInterface.GetAllNetworkInterfaces()) {
                if (n.OperationalStatus != OperationalStatus.Up || n.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue; IPInterfaceProperties p = n.GetIPProperties(); int score = 0; foreach (GatewayIPAddressInformation g in p.GatewayAddresses) if (g.Address.AddressFamily == AddressFamily.InterNetwork && !g.Address.Equals(IPAddress.Any)) score = 2;
                if (n.NetworkInterfaceType == NetworkInterfaceType.Ethernet || n.NetworkInterfaceType == NetworkInterfaceType.Wireless80211 || n.NetworkInterfaceType == NetworkInterfaceType.GigabitEthernet) score++;
                foreach (UnicastIPAddressInformation u in p.UnicastAddresses) if (Gate.Kind(u.Address) == kind && (kind != 2 || Gate.OnTailscale(u.Address)) && score > top) { top = score; best = "http://" + u.Address + ":" + port; }
            }
        } catch (Exception e) { Store.Log("查网址失败：" + e.Message); }
        return best;
    }

    // 只在确认为地址占用时复用本进程的原生监听。权限错误等其他失败仍按原计划重试。
    internal static bool TryPrimary(IPAddress bind, int port, out SocketError error) {
        try { Listen(bind, port); error = SocketError.Success; return true; }
        catch (SocketException e) {
            error = e.SocketErrorCode;
            if (error == SocketError.AddressAlreadyInUse && Hub.Bound != 0) shared = Hub.Bound;
            return false;
        }
    }

    public static int Listen(int port) { return Listen(IPAddress.Any, port); }
    static int Listen(IPAddress bind, int port) {
        TcpListener l = new TcpListener(bind, port);
        try { l.Start(); } catch { l.Stop(); throw; }
        new Thread(delegate() {
            while (true) {
                TcpClient c; int trust; string ip; try { c = l.AcceptTcpClient(); } catch (Exception) { Thread.Sleep(300); continue; }
                try { trust = Gate.Trust(c.Client.RemoteEndPoint, c.Client.LocalEndPoint); ip = ((IPEndPoint)c.Client.RemoteEndPoint).Address.ToString(); } catch (Exception) { c.Close(); continue; }
                object seat = null; if (trust == 0 || (trust == 2 ? !own.Enter(ip) : (seat = lobby.Enter(ip, delegate { c.Close(); })) == null)) { c.Close(); continue; }
                Thread w = new Thread(delegate() { try { Serve(c, trust, ip); } catch (IOException) { } catch (Exception e) { Store.Log("网页接口出错：" + e.Message); } finally { if (seat == null) own.Leave(ip); else lobby.Leave(seat); c.Close(); } }, 1 << 18) { IsBackground = true };
                w.SetApartmentState(ApartmentState.MTA); w.Start();
            }
        }) { IsBackground = true }.Start();
        primary = ((IPEndPoint)l.LocalEndpoint).Port;
        return primary;
    }

    // 应用握手以 O 开头。只看首字节，不消耗它。两条路径共用原来的 5 秒首包期限。
    internal static bool TryServeShared(TcpClient c, int trust, string ip, long end) {
        int port = shared;
        if (port == 0 || ((IPEndPoint)c.Client.LocalEndPoint).Port != port) return false;
        int left = (int)(end - Clock.Nanos() / 1000000);
        if (left <= 0) return true;
        c.ReceiveTimeout = left;
        var first = new byte[1];
        if (c.Client.Receive(first, SocketFlags.Peek) != 1) return true;
        if (first[0] != 'G' && first[0] != 'P') return false;
        object seat = null;
        if (trust == 0 || (trust == 2 ? !own.Enter(ip) : (seat = lobby.Enter(ip, delegate { c.Close(); })) == null)) return true;
        try { Serve(c, trust, ip, end); }
        finally { if (seat == null) own.Leave(ip); else lobby.Leave(seat); }
        return true;
    }

    /// 读一个请求：头最多 8K，正文最多 1K，总共只等 5 秒
    static Ask Read(TcpClient c, NetworkStream n, long end) {
        byte[] b = new byte[9216]; int k = 0, at = -1; Ask q = new Ask(); int body = 0;
        while (true) {
            if (at < 0) {
                string s = Encoding.ASCII.GetString(b, 0, k); at = s.IndexOf("\r\n\r\n", StringComparison.Ordinal);
                if (at >= 0) { string[] first = s.Substring(0, s.IndexOf("\r\n", StringComparison.Ordinal)).Split(' '); if (first.Length != 3) return null; q.Method = first[0]; q.Path = first[1]; q.Head = s.Substring(0, at); string len = q.Get("Content-Length"); if (len != "" && (!int.TryParse(len, System.Globalization.NumberStyles.None, null, out body) || body > 1024)) return null; at += 4; }
                else if (k > 8192) return null;
            }
            if (at >= 0 && k >= at + body) { q.Body = Encoding.UTF8.GetString(b, at, body); return q; }
            int left = (int)(end - Clock.Nanos() / 1000000); if (left <= 0 || k == b.Length) return null; c.ReceiveTimeout = left; int r = n.Read(b, k, b.Length - k); if (r <= 0) return null; k += r;
        }
    }

    static void Serve(TcpClient c, int trust, string ip, long sharedDeadline = 0) {
        bool onHub = sharedDeadline != 0;
        c.SendTimeout = 3000; NetworkStream n = c.GetStream();
        Ask q = Read(c, n, onHub ? sharedDeadline : Clock.Nanos() / 1000000 + 5000);
        if (q == null) return;
        Answer a;
        // 前面隔着转发程序时，看到的本机地址是转发程序的，不是真来的人的
        foreach (string k in new[] { "X-Forwarded-For", "X-Real-IP", "Forwarded", "Via" }) if (q.Get(k) != "") { string[] w = q.Get(k).Split(','); ip = Words.W("经转发 ", "through ") + Gate.Clean(w[w.Length - 1]); trust = 1; break; } // 最后一个是离这台最近的转发程序亲眼看到的，前面的谁都能编
        try {
            string host = q.Get("Host");
            if (!Named(host, c.Client.LocalEndPoint) || (onHub && !host.EndsWith(":" + shared, StringComparison.Ordinal)))
                a = Answer.No(421, Words.W("用这台电脑的地址打开", "Open it under the address of this computer"));
            else if (onHub && q.Method != "GET" && q.Method != "POST") a = Answer.No(405, "?");
            else if (q.Path == "/" || q.Path == "/icon.png" || q.Path == "/icon-512.png" || q.Path == "/favicon.ico") a = Page(q);
            else if (q.Path.StartsWith("/api/", StringComparison.Ordinal)) a = Api(q, trust, ip);
            else a = onHub ? Answer.No(404, "?") : Old(q, trust);
        } catch (Exception e) { Store.Log("网页接口出错：" + e.Message); a = Answer.No(500, e.Message); }
        byte[] b = a.Raw ?? Encoding.UTF8.GetBytes(a.Body), h = Encoding.ASCII.GetBytes("HTTP/1.1 " + a.Code + " X\r\nContent-Type: " + a.Type + "\r\nContent-Length: " + b.Length + "\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n" + a.More + "Connection: close\r\n\r\n");
        n.Write(h, 0, h.Length); n.Write(b, 0, b.Length); n.Flush();
    }

    /// 排进 Work 队做一条命令，返回没做成的原因
    static string BrowserState() {
        string state = Remote.State();
        int active = 0;
        foreach (Receivers.Entry item in Receivers.Snapshot()) if (item.On) active++;
        return state.Substring(0, state.Length - 1) + ",\"activeReceivers\":" + active + "}";
    }
    static Fault Do(string cmd) { Fault f = null; return Work.Do(delegate { f = Remote.Do(cmd); }, 12000) ? f : new Fault("busy", Words.W("电脑忙，等一下再看", "The computer is busy, look again in a moment")); }

    // ---- 浏览器 ----

    /// 只认用这台电脑的地址或名字打开的。别的网站能让自己的域名指到这台电脑来冒充同一个网站，靠这条挡住
    public static bool Named(string host, EndPoint local) {
        Match m = Regex.Match(host, @"\A([A-Za-z0-9._-]{1,200})(:[0-9]{1,5})?\z"); if (!m.Success) return false; string h = m.Groups[1].Value.TrimEnd('.').ToLowerInvariant(), me = Environment.MachineName.ToLowerInvariant(); IPAddress a;
        if (IPAddress.TryParse(h, out a) && a.ToString() == h) return a.Equals(((IPEndPoint)local).Address); if (h == "localhost" || h == me) return true;
        if (!h.StartsWith(me + ".", StringComparison.Ordinal)) return false; string rest = h.Substring(me.Length + 1); return rest == "local" || rest == "lan" || rest == "home" || rest == "home.arpa" || rest == "internal" || Regex.IsMatch(rest, @"\A[a-z0-9-]+\.ts\.net\z");
    }

    static string Text(string name) { return Encoding.UTF8.GetString(Asset(name)); }
    static byte[] Asset(string name) { using (Stream s = typeof(Web).Assembly.GetManifestResourceStream(name)) { MemoryStream m = new MemoryStream(); s.CopyTo(m); return m.ToArray(); } }

    static Answer Page(Ask q) {
        if (q.Method != "GET") return Answer.No(405, "?"); if (q.Path != "/") return new Answer { Type = "image/png", Raw = Asset(q.Path == "/icon-512.png" ? "icon-512.png" : "icon-180.png") };
        return new Answer { Type = "text/html; charset=utf-8", Raw = page.Value, More = rules }; // 先拼页面，规矩是跟着算出来的
    }

    // 页面 = remote.html + design/ 里的样式、圆盘、图标，拼成一份。只有这一段脚本、这一段样式能跑，按内容的指纹认：就算哪天漏了一处把歌名当成网页，也跑不起来
    static string rules; static readonly Lazy<byte[]> page = new Lazy<byte[]>(Compose);
    static byte[] Compose() {
        string h = Text("remote.html").Replace("\r\n", "\n").Replace("/*{design css}*/", Text("osc-tokens.css") + Text("osc-font.css") + Text("osc-kit.css")).Replace("/*{design js}*/", Text("osc-tokens.js") + Text("osc-icons.js") + Text("osc-name.js") + Text("sync-disc.js") + Text("osc-kit.js")).Replace("\r\n", "\n");
        rules = "Content-Security-Policy: default-src 'none'; script-src '" + Print(h, "<script>", "</script>") + "'; style-src '" + Print(h, "<style>", "</style>") + "'; font-src data:; img-src 'self'; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'\r\nX-Frame-Options: DENY\r\nReferrer-Policy: no-referrer\r\n"; return Encoding.UTF8.GetBytes(h);
    }
    static string Print(string h, string a, string b) { int i = h.IndexOf(a, StringComparison.Ordinal) + a.Length; using (System.Security.Cryptography.SHA256 s = System.Security.Cryptography.SHA256.Create()) return "sha256-" + Convert.ToBase64String(s.ComputeHash(Encoding.UTF8.GetBytes(h.Substring(i, h.IndexOf(b, i, StringComparison.Ordinal) - i)))); }

    /// 一定要带 X-OscSync-Id：别的网站的网页发不出自己加的头，也就借不了你的浏览器来按
    static Answer Api(Ask q, int trust, string ip) {
        string id = q.Get("X-OscSync-Id"), say, why; if (!Gate.GoodId(id)) return Answer.No(400, Words.W("要带 X-OscSync-Id，16 到 64 个字母数字", "The header X-OscSync-Id is missing, 16 to 64 letters and digits"));
        if (trust < 2) { int v = Gate.Check(id, Uri.UnescapeDataString(q.Get("X-OscSync-Name")), false, ip, q.Get("X-OscSync-Key"), out say, out why); if (v < 0) return Answer.No(403, say, why); if (v == 0) return new Answer { Code = 202, Body = Remote.Waiting(say, why) }; }
        if (q.Path == "/api/state" && q.Method == "GET") return new Answer { Body = BrowserState() };
        if (q.Path != "/api/do" || q.Method != "POST") return Answer.No(404, "?");
        Fault f = Do(q.Body); string j = BrowserState(); return new Answer { Body = f == null ? j : j.Substring(0, j.Length - 1) + "," + f.Json + "}" };
    }

    // ---- 旧手机版 ----

    static Answer Old(Ask q, int trust) {
        if (trust < 2 || q.Get("X-OscSync") == "") return Answer.No(403, "no");
        if (q.Method == "GET" && q.Path == "/state") return OldState(); if (q.Method != "POST") return Answer.No(404, "?");
        Match m = Regex.Match(q.Path, @"\A(?:/volume\?v=([0-9]{1,3})|/mute\?m=([01])|/media/(toggle|next|prev)|/sync/(on|off|calibrate)|/sync/(podvol|offset|rear|latency|speaker)/(-?[0-9]{1,5}))\z"); if (!m.Success) return Answer.No(404, "?");
        if (m.Groups[1].Success && int.Parse(m.Groups[1].Value) > 100) return Answer.No(404, "?");
        Do(m.Groups[1].Success ? "speaker " + m.Groups[1].Value : m.Groups[2].Success ? "mute " + m.Groups[2].Value : m.Groups[3].Success ? m.Groups[3].Value : m.Groups[4].Success ? m.Groups[4].Value : m.Groups[5].Value + " " + Fit(m.Groups[5].Value, int.Parse(m.Groups[6].Value)));
        return OldState(); // 没做成也照样报状态：旧手机版见到别的回答，会说电脑没开机
    }

    /// 旧手机版靠主机把超出去的值夹回来
    static int Fit(string k, int v) { return k == "offset" ? Math.Max(-200, Math.Min(1500, v)) : k == "rear" ? (v > 0 ? 1 : 0) : k == "latency" ? v : Math.Max(0, Math.Min(100, v)); }

    static Answer OldState() {
        Snap s = Remote.Box.Read(); string m = Remote.Media(s.Media); if (s.Media != null) m = m.Substring(0, m.Length - 1) + ",\"detached\":" + (Desk.Detached() ? "true" : "false") + "}";
        return new Answer { Body = "{\"device\":" + Remote.Q(s.Speaker) + ",\"volume\":" + Math.Max(0, s.Volume) + ",\"mute\":" + (s.Mute ? "true" : "false") + ",\"media\":" + m + ",\"sync\":" + Remote.State(s) + "}" };
    }
}
