// AirPlay 2 要用的加密和打包：ChaCha20-Poly1305、HKDF、SRP 配对、TLV8、bplist。照手机端 AirplayCrypto.kt 移植，只留用得到的。
using System;
using System.Collections.Generic;
using System.IO;
using System.Numerics;
using System.Security.Cryptography;
using System.Text;

static class Aead {
    static uint Rot(uint v, int c) { return (v << c) | (v >> (32 - c)); }
    static uint Le(byte[] b, int i) { return (uint)(b[i] | b[i + 1] << 8 | b[i + 2] << 16 | b[i + 3] << 24); }

    static void Quarter(uint[] x, int a, int b, int c, int d) {
        unchecked {
            x[a] += x[b]; x[d] = Rot(x[d] ^ x[a], 16); x[c] += x[d]; x[b] = Rot(x[b] ^ x[c], 12);
            x[a] += x[b]; x[d] = Rot(x[d] ^ x[a], 8); x[c] += x[d]; x[b] = Rot(x[b] ^ x[c], 7);
        }
    }

    static byte[] Block(byte[] key, uint counter, byte[] n8) {
        uint[] s = new uint[16];
        s[0] = 0x61707865; s[1] = 0x3320646e; s[2] = 0x79622d32; s[3] = 0x6b206574;
        for (int i = 0; i < 8; i++) s[4 + i] = Le(key, i * 4);
        s[12] = counter; s[13] = 0; s[14] = Le(n8, 0); s[15] = Le(n8, 4);
        uint[] x = (uint[])s.Clone();
        for (int i = 0; i < 10; i++) {
            Quarter(x, 0, 4, 8, 12); Quarter(x, 1, 5, 9, 13); Quarter(x, 2, 6, 10, 14); Quarter(x, 3, 7, 11, 15);
            Quarter(x, 0, 5, 10, 15); Quarter(x, 1, 6, 11, 12); Quarter(x, 2, 7, 8, 13); Quarter(x, 3, 4, 9, 14);
        }
        byte[] o = new byte[64];
        for (int i = 0; i < 16; i++) { uint v = unchecked(x[i] + s[i]); o[i * 4] = (byte)v; o[i * 4 + 1] = (byte)(v >> 8); o[i * 4 + 2] = (byte)(v >> 16); o[i * 4 + 3] = (byte)(v >> 24); }
        return o;
    }

    static byte[] Crypt(byte[] key, byte[] n8, byte[] data, int off, int len) {
        byte[] o = new byte[len];
        for (int p = 0; p < len; p += 64) {
            byte[] ks = Block(key, (uint)(1 + p / 64), n8);
            int m = Math.Min(64, len - p);
            for (int i = 0; i < m; i++) o[p + i] = (byte)(data[off + p + i] ^ ks[i]);
        }
        return o;
    }

    static byte[] Tag(byte[] k, byte[] aad, byte[] ct, int ctLen) {
        int a = (aad.Length + 15) / 16 * 16, c = (ctLen + 15) / 16 * 16;
        byte[] m = new byte[a + c + 16];
        Buffer.BlockCopy(aad, 0, m, 0, aad.Length); Buffer.BlockCopy(ct, 0, m, a, ctLen);
        BitConverter.GetBytes((long)aad.Length).CopyTo(m, a + c); BitConverter.GetBytes((long)ctLen).CopyTo(m, a + c + 8);
        ulong r0 = Le(k, 0) & 0x3ffffff, r1 = (Le(k, 3) >> 2) & 0x3ffff03, r2 = (Le(k, 6) >> 4) & 0x3ffc0ff, r3 = (Le(k, 9) >> 6) & 0x3f03fff, r4 = (Le(k, 12) >> 8) & 0x00fffff;
        ulong s1 = r1 * 5, s2 = r2 * 5, s3 = r3 * 5, s4 = r4 * 5, h0 = 0, h1 = 0, h2 = 0, h3 = 0, h4 = 0, d0, d1, d2, d3, d4, q;
        for (int i = 0; i < m.Length; i += 16) {
            h0 += Le(m, i) & 0x3ffffff; h1 += (Le(m, i + 3) >> 2) & 0x3ffffff; h2 += (Le(m, i + 6) >> 4) & 0x3ffffff; h3 += (Le(m, i + 9) >> 6) & 0x3ffffff; h4 += (Le(m, i + 12) >> 8) | (1u << 24);
            d0 = h0 * r0 + h1 * s4 + h2 * s3 + h3 * s2 + h4 * s1;
            d1 = h0 * r1 + h1 * r0 + h2 * s4 + h3 * s3 + h4 * s2;
            d2 = h0 * r2 + h1 * r1 + h2 * r0 + h3 * s4 + h4 * s3;
            d3 = h0 * r3 + h1 * r2 + h2 * r1 + h3 * r0 + h4 * s4;
            d4 = h0 * r4 + h1 * r3 + h2 * r2 + h3 * r1 + h4 * r0;
            q = d0 >> 26; h0 = d0 & 0x3ffffff; d1 += q; q = d1 >> 26; h1 = d1 & 0x3ffffff; d2 += q; q = d2 >> 26; h2 = d2 & 0x3ffffff;
            d3 += q; q = d3 >> 26; h3 = d3 & 0x3ffffff; d4 += q; q = d4 >> 26; h4 = d4 & 0x3ffffff; h0 += q * 5; q = h0 >> 26; h0 &= 0x3ffffff; h1 += q;
        }
        q = h1 >> 26; h1 &= 0x3ffffff; h2 += q; q = h2 >> 26; h2 &= 0x3ffffff; h3 += q; q = h3 >> 26; h3 &= 0x3ffffff; h4 += q; q = h4 >> 26; h4 &= 0x3ffffff; h0 += q * 5; q = h0 >> 26; h0 &= 0x3ffffff; h1 += q;
        BigInteger h = h0 + ((BigInteger)h1 << 26) + ((BigInteger)h2 << 52) + ((BigInteger)h3 << 78) + ((BigInteger)h4 << 104);
        BigInteger p1305 = (BigInteger.One << 130) - 5;
        h = h % p1305;
        BigInteger pad = 0; for (int i = 15; i >= 0; i--) pad = (pad << 8) + k[16 + i];
        h = (h + pad) % (BigInteger.One << 128);
        byte[] t = new byte[16], hb = h.ToByteArray();
        Array.Copy(hb, t, Math.Min(16, hb.Length));
        return t;
    }

    static byte[] Otk(byte[] key, byte[] n8) { byte[] o = new byte[32]; Array.Copy(Block(key, 0, n8), o, 32); return o; }

    /// 返回密文 + 16 字节校验
    public static byte[] Seal(byte[] key, byte[] n8, byte[] data, int off, int len, byte[] aad) {
        byte[] ct = Crypt(key, n8, data, off, len), o = new byte[len + 16];
        Buffer.BlockCopy(ct, 0, o, 0, len); Tag(Otk(key, n8), aad, ct, len).CopyTo(o, len);
        return o;
    }

    public static byte[] Open(byte[] key, byte[] n8, byte[] ctTag, byte[] aad) {
        int len = ctTag.Length - 16; if (len < 0) return null;
        byte[] t = Tag(Otk(key, n8), aad, ctTag, len); int diff = 0;
        for (int i = 0; i < 16; i++) diff |= t[i] ^ ctTag[len + i];
        return diff == 0 ? Crypt(key, n8, ctTag, 0, len) : null;
    }

    public static byte[] Nonce(long counter) { return BitConverter.GetBytes(counter); }
}

static class Kdf {
    public static byte[] Hkdf(string salt, string info, byte[] ikm) {
        byte[] prk = new HMACSHA512(Encoding.ASCII.GetBytes(salt)).ComputeHash(ikm), i = Encoding.ASCII.GetBytes(info), m = new byte[i.Length + 1];
        i.CopyTo(m, 0); m[i.Length] = 1;
        byte[] o = new byte[32]; Array.Copy(new HMACSHA512(prk).ComputeHash(m), o, 32); return o;
    }
}

/// HomeKit 的 SRP-6a（3072 位、SHA-512），固定口令 3939 的临时配对
class Srp {
    static readonly BigInteger N = Big(Hex(
        "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B302B0A6DF25F1437" +
        "4FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7EDEE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF05" +
        "98DA48361C55D39A69163FA8FD24CF5F83655D23DCA3AD961C62F356208552BB9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B" +
        "E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF6955817183995497CEA956AE515D2261898FA051015728E5A8AAAC42DAD33170D04507A33A" +
        "85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7DB3970F85A6E1E4C7ABF5AE8CDB0933D71E8C94E04A25619DCEE3D2261AD2EE6BF12FFA06D98A0864D" +
        "87602733EC86A64521F2B18177B200CBBE117577A615D6C770988C0BAD946E208E24FA074E5AB3143DB5BFCE0FD108E4B82D120A93AD2CAFFFFFFFFFFFFFFFF"));
    static readonly BigInteger G = 5;
    BigInteger a, A, B;
    public byte[] Key, Proof;

    static byte[] Hex(string s) { byte[] b = new byte[s.Length / 2]; for (int i = 0; i < b.Length; i++) b[i] = Convert.ToByte(s.Substring(i * 2, 2), 16); return b; }
    static BigInteger Big(byte[] be) { byte[] le = new byte[be.Length + 1]; for (int i = 0; i < be.Length; i++) le[i] = be[be.Length - 1 - i]; return new BigInteger(le); }
    static byte[] Nat(BigInteger v) { byte[] le = v.ToByteArray(); int n = le.Length; while (n > 1 && le[n - 1] == 0) n--; byte[] o = new byte[n]; for (int i = 0; i < n; i++) o[i] = le[n - 1 - i]; return o; }
    static byte[] Pad(BigInteger v) { byte[] b = Nat(v), o = new byte[384]; b.CopyTo(o, 384 - b.Length); return o; }
    static byte[] H(params byte[][] parts) { using (SHA512 h = SHA512.Create()) { MemoryStream m = new MemoryStream(); foreach (byte[] p in parts) m.Write(p, 0, p.Length); return h.ComputeHash(m.ToArray()); } }

    public byte[] Start() { byte[] r = new byte[32]; new RNGCryptoServiceProvider().GetBytes(r); a = Big(r); A = BigInteger.ModPow(G, a, N); return Nat(A); }

    public void Process(byte[] salt, byte[] serverB) {
        B = Big(serverB); if (B % N == 0) throw new Exception(Words.W("配对参数不对", "Bad pairing values"));
        BigInteger k = Big(H(Pad(N), Pad(G))), u = Big(H(Pad(A), Pad(B)));
        BigInteger x = Big(H(salt, H(Encoding.ASCII.GetBytes("Pair-Setup:3939"))));
        BigInteger b = (B - k * BigInteger.ModPow(G, x, N)) % N; if (b.Sign < 0) b += N;
        Key = H(Nat(BigInteger.ModPow(b, a + u * x, N)));
        byte[] hn = H(Nat(N)), hg = H(Nat(G)); for (int i = 0; i < 64; i++) hn[i] ^= hg[i];
        Proof = H(hn, H(Encoding.ASCII.GetBytes("Pair-Setup")), salt, Nat(A), Nat(B), Key);
    }

    public bool Check(byte[] m2) { byte[] e = H(Nat(A), Proof, Key); if (m2 == null || m2.Length != e.Length) return false; int d = 0; for (int i = 0; i < e.Length; i++) d |= e[i] ^ m2[i]; return d == 0; }
}

static class Tlv {
    public static byte[] Encode(params object[] kv) {
        MemoryStream m = new MemoryStream();
        for (int i = 0; i < kv.Length; i += 2) { byte[] v = (byte[])kv[i + 1]; int p = 0; do { int n = Math.Min(255, v.Length - p); m.WriteByte((byte)(int)kv[i]); m.WriteByte((byte)n); m.Write(v, p, n); p += n; } while (p < v.Length); }
        return m.ToArray();
    }
    public static Dictionary<int, byte[]> Decode(byte[] d) {
        Dictionary<int, byte[]> o = new Dictionary<int, byte[]>(); int i = 0;
        while (i + 2 <= d.Length) {
            int t = d[i], n = d[i + 1]; if (i + 2 + n > d.Length) break;
            byte[] old; if (!o.TryGetValue(t, out old)) old = new byte[0];
            byte[] v = new byte[old.Length + n]; old.CopyTo(v, 0); Array.Copy(d, i + 2, v, old.Length, n); o[t] = v; i += 2 + n;
        }
        return o;
    }
}

/// 只认 bool、long、string、byte[]、object[]、Dict（保持顺序）
class Dict : List<KeyValuePair<string, object>> {
    public Dict Put(string k, object v) { Add(new KeyValuePair<string, object>(k, v)); return this; }
    public object Get(string k) { foreach (KeyValuePair<string, object> e in this) if (e.Key == k) return e.Value; return null; }
}

static class Plist {
    static void Be(Stream m, long v, int n) { for (int i = n - 1; i >= 0; i--) m.WriteByte((byte)(v >> (8 * i))); }
    static void Int(Stream m, long v) { if (v >= 0 && v <= 0xFF) { m.WriteByte(0x10); Be(m, v, 1); } else if (v >= 0 && v <= 0xFFFF) { m.WriteByte(0x11); Be(m, v, 2); } else if (v >= 0 && v <= 0xFFFFFFFFL) { m.WriteByte(0x12); Be(m, v, 4); } else { m.WriteByte(0x13); Be(m, v, 8); } }
    static void Mark(Stream m, int kind, int n) { if (n < 15) m.WriteByte((byte)(kind | n)); else { m.WriteByte((byte)(kind | 15)); Int(m, n); } }

    static int Add(List<byte[]> objs, object v) {
        int idx = objs.Count; objs.Add(null); MemoryStream m = new MemoryStream();
        if (v is bool) m.WriteByte((byte)((bool)v ? 9 : 8));
        else if (v is long) Int(m, (long)v);
        else if (v is string) { byte[] b = Encoding.ASCII.GetBytes((string)v); Mark(m, 0x50, b.Length); m.Write(b, 0, b.Length); }
        else if (v is byte[]) { byte[] b = (byte[])v; Mark(m, 0x40, b.Length); m.Write(b, 0, b.Length); }
        else if (v is object[]) { object[] a = (object[])v; int[] r = new int[a.Length]; for (int i = 0; i < a.Length; i++) r[i] = Add(objs, a[i]); Mark(m, 0xA0, a.Length); foreach (int x in r) Be(m, x, 4); }
        else { Dict d = (Dict)v; int[] k = new int[d.Count], r = new int[d.Count]; for (int i = 0; i < d.Count; i++) { k[i] = Add(objs, d[i].Key); r[i] = Add(objs, d[i].Value); } Mark(m, 0xD0, d.Count); foreach (int x in k) Be(m, x, 4); foreach (int x in r) Be(m, x, 4); }
        objs[idx] = m.ToArray(); return idx;
    }

    public static byte[] Encode(object root) {
        List<byte[]> objs = new List<byte[]>(); Add(objs, root);
        MemoryStream m = new MemoryStream(); m.Write(Encoding.ASCII.GetBytes("bplist00"), 0, 8); List<long> off = new List<long>();
        foreach (byte[] o in objs) { off.Add(m.Length); m.Write(o, 0, o.Length); }
        long table = m.Length; foreach (long o in off) Be(m, o, 4);
        Be(m, 0, 6); m.WriteByte(4); m.WriteByte(4); Be(m, objs.Count, 8); Be(m, 0, 8); Be(m, table, 8);
        return m.ToArray();
    }

    static long Rd(byte[] d, long at, int n) { long v = 0; for (int i = 0; i < n; i++) v = (v << 8) | d[at + i]; return v; }

    public static object Decode(byte[] d) {
        if (d.Length < 40 || Encoding.ASCII.GetString(d, 0, 8) != "bplist00") return null;
        int t = d.Length - 32; return Obj(d, d[t + 6], d[t + 7], Rd(d, t + 24, 8), Rd(d, t + 16, 8), 0);
    }

    static object Obj(byte[] d, int os, int rs, long table, long idx, int depth) {
        if (depth > 16) return null;
        long p = Rd(d, table + idx * os, os); int mk = d[p++], hi = mk & 0xF0, lo = mk & 15; long n = lo;
        if (hi >= 0x40 && lo == 15) { int w = 1 << (d[p++] & 15); n = Rd(d, p, w); p += w; }
        switch (hi) {
            case 0x00: return mk == 9;
            case 0x10: case 0x20: return Rd(d, p, Math.Min(8, 1 << lo));
            case 0x40: { byte[] b = new byte[n]; Array.Copy(d, p, b, 0, n); return b; }
            case 0x50: return Encoding.ASCII.GetString(d, (int)p, (int)n);
            case 0x60: return Encoding.BigEndianUnicode.GetString(d, (int)p, (int)n * 2);
            case 0xA0: { object[] a = new object[n]; for (int i = 0; i < n; i++) a[i] = Obj(d, os, rs, table, Rd(d, p + i * rs, rs), depth + 1); return a; }
            case 0xD0: { Dict o = new Dict(); for (int i = 0; i < n; i++) o.Put(Convert.ToString(Obj(d, os, rs, table, Rd(d, p + i * rs, rs), depth + 1)), Obj(d, os, rs, table, Rd(d, p + (n + i) * rs, rs), depth + 1)); return o; }
        }
        return null;
    }
}
