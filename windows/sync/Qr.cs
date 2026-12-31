// 二维码：只做网址用得到的那一小块（字节模式、纠错 M、版本 3 到 6，最多 106 个字节）。照 ISO/IEC 18004。
using System;
using System.Collections.Generic;
using System.Text;

static class Qr {
    static readonly byte[] Exp = new byte[512], Log = new byte[256];
    static Qr() { int x = 1; for (int i = 0; i < 255; i++) { Exp[i] = Exp[i + 255] = (byte)x; Log[x] = (byte)i; x <<= 1; if (x > 255) x ^= 0x11D; } }
    static byte Mul(int a, int b) { return a == 0 || b == 0 ? (byte)0 : Exp[Log[a] + Log[b]]; }

    // 版本 3–6、纠错 M：每块多少数据、多少纠错、几块
    static readonly int[,] Size = { { 44, 26, 1 }, { 32, 18, 2 }, { 43, 24, 2 }, { 27, 16, 4 } };

    static byte[] Check(byte[] d, int n) {
        byte[] g = new byte[n + 1]; g[0] = 1; for (int i = 0; i < n; i++) for (int j = i + 1; j > 0; j--) g[j] ^= Mul(g[j - 1], Exp[i]);
        byte[] r = new byte[d.Length + n]; d.CopyTo(r, 0); for (int i = 0; i < d.Length; i++) { byte f = r[i]; if (f != 0) for (int j = 0; j <= n; j++) r[i + j] ^= Mul(g[j], f); }
        byte[] o = new byte[n]; Array.Copy(r, d.Length, o, 0, n); return o;
    }

    /// true = 黑。四周的白边由画的人留，要 4 格
    public static bool[,] Encode(string text) {
        byte[] t = Encoding.UTF8.GetBytes(text); int v = 0; while (v < 4 && t.Length + 2 > Size[v, 0] * Size[v, 2]) v++; if (v == 4) throw new ArgumentException("太长，放不进二维码");
        int per = Size[v, 0], ec = Size[v, 1], blocks = Size[v, 2], total = per * blocks; v += 3;
        List<int> bits = new List<int>(); Action<int, int> put = delegate(int x, int n) { for (int i = n - 1; i >= 0; i--) bits.Add(x >> i & 1); };
        put(4, 4); put(t.Length, 8); foreach (byte b in t) put(b, 8); put(0, Math.Min(4, total * 8 - bits.Count)); while (bits.Count % 8 != 0) bits.Add(0); for (int i = 0; bits.Count < total * 8; i++) put(i % 2 == 0 ? 0xEC : 0x11, 8);
        byte[][] data = new byte[blocks][], sum = new byte[blocks][]; for (int b = 0; b < blocks; b++) { data[b] = new byte[per]; for (int i = 0; i < per * 8; i++) data[b][i / 8] |= (byte)(bits[(b * per) * 8 + i] << (7 - i % 8)); sum[b] = Check(data[b], ec); }
        bits.Clear(); for (int i = 0; i < per; i++) for (int b = 0; b < blocks; b++) put(data[b][i], 8); for (int i = 0; i < ec; i++) for (int b = 0; b < blocks; b++) put(sum[b][i], 8);

        int s = v * 4 + 17; bool[,] m = new bool[s, s], used = new bool[s, s]; Action<int, int, bool> set = delegate(int y, int x, bool on) { m[y, x] = on; used[y, x] = true; };
        foreach (int[] c in new[] { new[] { 3, 3 }, new[] { 3, s - 4 }, new[] { s - 4, 3 } }) for (int y = -4; y <= 4; y++) for (int x = -4; x <= 4; x++) { int a = c[0] + y, b = c[1] + x, k = Math.Max(Math.Abs(x), Math.Abs(y)); if (a >= 0 && b >= 0 && a < s && b < s) set(a, b, k != 2 && k != 4); }
        for (int i = 8; i < s - 8; i++) { set(6, i, i % 2 == 0); set(i, 6, i % 2 == 0); }
        for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++) set(s - 7 + y, s - 7 + x, Math.Max(Math.Abs(x), Math.Abs(y)) != 1);
        for (int i = 0; i < 9; i++) { used[8, i] = used[i, 8] = true; if (i < 8) used[8, s - 1 - i] = used[s - 1 - i, 8] = true; }
        int at = 0; for (int right = s - 1; right > 0; right -= 2) { if (right == 6) right = 5; bool up = ((right + 1) & 2) == 0; for (int i = 0; i < s; i++) for (int j = 0; j < 2; j++) { int y = up ? s - 1 - i : i, x = right - j; if (!used[y, x]) m[y, x] = at < bits.Count && bits[at++] == 1; } }

        bool[,] best = null; int low = int.MaxValue;
        for (int k = 0; k < 8; k++) { bool[,] o = (bool[,])m.Clone(); for (int y = 0; y < s; y++) for (int x = 0; x < s; x++) if (!used[y, x] && Flip(k, y, x)) o[y, x] = !o[y, x]; Format(o, k, s); int p = Penalty(o, s); if (p < low) { low = p; best = o; } }
        return best;
    }

    static bool Flip(int k, int y, int x) {
        switch (k) { case 0: return (y + x) % 2 == 0; case 1: return y % 2 == 0; case 2: return x % 3 == 0; case 3: return (y + x) % 3 == 0; case 4: return (y / 2 + x / 3) % 2 == 0; case 5: return y * x % 2 + y * x % 3 == 0; case 6: return (y * x % 2 + y * x % 3) % 2 == 0; default: return ((y + x) % 2 + y * x % 3) % 2 == 0; }
    }

    static void Format(bool[,] m, int mask, int s) {
        int r = mask; for (int i = 0; i < 10; i++) r = r << 1 ^ (r >> 9) * 0x537; int f = (mask << 10 | r) ^ 0x5412; // 纠错 M 的两位是 00
        for (int i = 0; i < 15; i++) {
            bool on = (f >> i & 1) == 1; if (i < 6) m[i, 8] = on; else if (i < 8) m[i + 1, 8] = on; else if (i == 8) m[8, 7] = on; else m[8, 14 - i] = on;
            if (i < 8) m[8, s - 1 - i] = on; else m[s - 15 + i, 8] = on;
        }
        m[s - 8, 8] = true;
    }

    /// 哪种花纹最好认：分越低越好，规则照标准
    static int Penalty(bool[,] m, int s) {
        int p = 0, dark = 0;
        for (int d = 0; d < 2; d++) for (int a = 0; a < s; a++) {
            int run = 0; bool last = false;
            for (int b = 0; b < s; b++) {
                bool c = d == 0 ? m[a, b] : m[b, a]; if (b > 0 && c == last) run++; else run = 1; last = c; if (run == 5) p += 3; else if (run > 5) p++;
                if (b + 11 <= s) { int w = 0; for (int i = 0; i < 11; i++) w = w << 1 | ((d == 0 ? m[a, b + i] : m[b + i, a]) ? 1 : 0); if (w == 0x5D0 || w == 0x05D) p += 40; }
            }
        }
        for (int y = 0; y < s; y++) for (int x = 0; x < s; x++) { if (m[y, x]) dark++; if (y > 0 && x > 0 && m[y, x] == m[y - 1, x] && m[y, x] == m[y, x - 1] && m[y, x] == m[y - 1, x - 1]) p += 3; }
        return p + Math.Abs(dark * 20 - s * s * 10) / (s * s) * 10;
    }
}
