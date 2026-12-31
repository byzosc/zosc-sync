// 设置和日志，在 %APPDATA%\OscSync。
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text;

static class Store {
    static readonly string Dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "OscSync"), F = Path.Combine(Dir, "sync.ini"), L = Path.Combine(Dir, "sync.log");
    static readonly Dictionary<string, string> d = Load(); public static bool Keep = true; // 测试时设 false：只在内存里，不碰真设置
    // 离屏界面测试在独立进程运行。已配对的设备也不能混进模拟名单。
    public static void UseTestProfile() { lock (d) { Keep = false; d.Clear(); } }
    static Dictionary<string, string> Load() { Dictionary<string, string> o = new Dictionary<string, string>(); try { foreach (string x in File.ReadAllLines(F, Encoding.UTF8)) { int i = x.IndexOf('='); if (i > 0) o[x.Substring(0, i)] = x.Substring(i + 1); } } catch { } return o; }
    public static string Get(string k, string def) { lock (d) { string v; return d.TryGetValue(k, out v) ? v : def; } }
    public static double Num(string k, double def) { double v; return double.TryParse(Get(k, ""), NumberStyles.Float, CultureInfo.InvariantCulture, out v) ? v : def; }
    public static void Set(string k, object v) { lock (d) { d[k] = Convert.ToString(v, CultureInfo.InvariantCulture).Replace("\r", " ").Replace("\n", " "); Save(); } }
    public static void Remove(string k) { lock (d) if (d.Remove(k)) Save(); }
    /// 所有以 head 开头的：去掉 head 的名字 → 值
    public static List<KeyValuePair<string, string>> Under(string head) { List<KeyValuePair<string, string>> o = new List<KeyValuePair<string, string>>(); lock (d) foreach (KeyValuePair<string, string> e in d) if (e.Key.StartsWith(head, StringComparison.Ordinal)) o.Add(new KeyValuePair<string, string>(e.Key.Substring(head.Length), e.Value)); return o; }
    // 先写到旁边再换过去：写到一半断电，也不会把设置和允许过的设备全丢了
    static void Save() { if (!Keep) return; try { Directory.CreateDirectory(Dir); List<string> o = new List<string>(); foreach (KeyValuePair<string, string> e in d) o.Add(e.Key + "=" + e.Value); File.WriteAllLines(F + ".new", o.ToArray(), new UTF8Encoding(false)); if (File.Exists(F)) File.Replace(F + ".new", F, null); else File.Move(F + ".new", F); } catch (Exception e) { Log("设置没存上：" + e.Message); } }
    public static void Log(string s) { if (!Keep) { Console.WriteLine("日志 " + s); return; } lock (L) try { Directory.CreateDirectory(Dir); if (File.Exists(L) && new FileInfo(L).Length > 300000) File.Delete(L); File.AppendAllText(L, DateTime.Now.ToString("MM-dd HH:mm:ss.fff ") + s + "\r\n", new UTF8Encoding(false)); } catch { } }
}
