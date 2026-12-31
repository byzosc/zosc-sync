// 注册归 TCP 连接，选择归当前声源，音频只认当前引擎。
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Threading;

static partial class Receivers {
    static readonly object gate = new object();
    static readonly List<Listener> listeners = new List<Listener>();
    static NetSource source;
    // Session-scoped freshness hint only. It never grants or selects a route.
    static string layoutOwner, layoutEpoch;
    static void SetLayoutOwner(string id) {
        if (string.IsNullOrEmpty(id)) { layoutOwner = layoutEpoch = null; return; }
        if (id == layoutOwner) return;
        layoutOwner = id;
        layoutEpoch = Guid.NewGuid().ToString("N");
    }

    public static void Forget(string id) {
        lock (roomDisk) ForgetLevels(id);
    }
    static void ForgetLevels(string id) {
        string key = Tag(id);
        lock (gate) {
            if (layoutOwner == id) SetLayoutOwner(null);
            foreach (Listener l in listeners) if (l.Peer.Id == id) l.Previous = 0;
            foreach (string k in new List<string>(pending.Keys))
                if (Uses(k, key)) pending.Remove(k);
        }
        // Under returns suffixes. Match and remove the full key for either role.
        foreach (var item in Store.Under("room.")) {
            string fullKey = "room." + item.Key;
            if (Uses(fullKey, key)) Store.Remove(fullKey);
        }
    }
    static object engine;
    static bool suspended;
    static long stream;
    static volatile Bus bus;

    public sealed class Entry {
        public string Id, Name;
        public bool On;
        public int Volume;
        // For the host window only. Not a listener ID, permission or wire field.
        public int RecallLevel;
        internal object Session;
    }

    // Keep the last levels of explicitly selected, individually trusted peers.
    // Names, temporary registrations and network addresses never identify a room.
    static string Tag(string id) {
        using (var hash = SHA256.Create())
            return BitConverter.ToString(hash.ComputeHash(Encoding.UTF8.GetBytes(id))).Replace("-", "");
    }
    static bool Uses(string key, string tag) {
        return key.StartsWith("room." + tag + ".", StringComparison.Ordinal) ||
            key.EndsWith("." + tag, StringComparison.Ordinal);
    }
    static string ownerTag;
    static string Preference(Listener l) {
        if (!l.Peer.Alive || !Gate.Known(l.Peer.Id) ||
            source != null && (!source.Alive || !Gate.Known(source.Id) || source.Id == l.Peer.Id)) return null;
        foreach (var p in listeners)
            if (p != l && p.Peer.Alive && p.Peer.Id == l.Peer.Id) return null;
        return "room." + (source == null ? "local" : ownerTag) + "." + l.Tag;
    }
    static readonly Dictionary<string, int> pending = new Dictionary<string, int>();
    static readonly object roomDisk = new object();
    static bool saving;
    static void Remember(Listener l) {
        string key = Preference(l);
        if (key == null) return;
        pending[key] = l.On ? l.Volume : 0;
        if (saving) return;
        saving = true;
        Work.Post(SaveLevels);
    }
    static void SaveLevels() {
        lock (roomDisk) WriteLevels();
    }
    static void WriteLevels() {
        // Keep file I/O off the mixer thread and outside its registration lock.
        KeyValuePair<string, int>[] batch;
        lock (gate) batch = new List<KeyValuePair<string,int>>(pending).ToArray();
        foreach (var item in batch) {
            if (item.Value == 0) Store.Remove(item.Key);
            else Store.Set(item.Key, item.Value);
        }
        // A preview must see a pending deselection even while the file is being
        // replaced. Keep any newer changes for the next pass.
        lock (gate) {
            foreach (var item in batch) {
                int current;
                if (pending.TryGetValue(item.Key, out current) && current == item.Value)
                    pending.Remove(item.Key);
            }
            saving = pending.Count != 0;
            if (saving) Work.Post(SaveLevels);
        }
    }
    static int Suggest(Listener l) {
        if (engine == null) return l.Previous > 0 && Preference(l) != null ? l.Previous : 0;
        if (suspended || l.On) return 0;
        string key = Preference(l);
        int v;
        if (key == null || (!pending.TryGetValue(key, out v) &&
            !int.TryParse(Store.Get(key, ""), NumberStyles.None, CultureInfo.InvariantCulture, out v))) return 0;
        return v > 0 && v <= 100 ? v : 0;
    }
    // The local user must click the preview. Match this exact engine, level
    // and live registration again, even if a device just rejoined by name.
    public static int Recall(List<Entry> visible) {
        lock (gate) {
            if (engine == null || suspended) return 0;
            int added = 0;
            foreach (var item in visible) {
                if (item.Session != engine || item.RecallLevel < 1) continue;
                Listener l = listeners.Find(x => x.Id == item.Id);
                if (l == null || Suggest(l) != item.RecallLevel) continue;
                l.Volume = item.RecallLevel;
                l.On = true;
                l.Peer.Notify();
                added++;
            }
            if (added != 0) Publish();
            return added;
        }
    }

    public static List<Entry> Snapshot() {
        List<Entry> copy = new List<Entry>();
        lock (gate) {
            foreach (Listener l in listeners) if (l.Peer.Alive)
                copy.Add(new Entry { Id = l.Id, Name = l.Name, On = l.On, Volume = l.Volume,
                    RecallLevel = Suggest(l), Session = engine });
            foreach (Pod p in pods)
                copy.Add(new Entry { Id = p.Row.Id, Name = p.Row.Name, On = p.Row.On, Volume = p.Row.Volume,
                    RecallLevel = engine == null ? p.Row.RecallLevel : 0 });
        }
        return copy;
    }

    // 仅供本机窗口在 Work 上调用。远程入口没有本机身份，不能用空连接代替。
    public static Fault Local(string command) {
        string[] a = (command ?? "").Trim().Split(' ');
        if (a[0] != "receiver" && a[0] != "rvol") return Bad();
        lock (gate) {
            if (engine == null || (source != null && !source.Alive))
                return new Fault("not_allowed", Words.W("先打开一起响", "Start playing together first"));
            return Change(a);
        }
    }

    // 以下状态和命令都在 gate 内核对连接。HTTP 没有连接身份。
    static bool CanRoute(NetSource n) {
        return source != null && source.Alive && n != null && n.Alive && !n.Listening &&
            (n == source || (n.Rate == 0 && n.Id != "" && n.Id == source.Id));
    }

    public static string State(NetSource n) {
        lock (gate) {
            StringBuilder b = new StringBuilder(",\"receivers\":[");
            string own = null;
            foreach (Listener l in listeners) {
                if (!l.Peer.Alive) continue;
                if (l.Peer == n) own = l.Id;
                b.Append("{\"id\":").Append(Remote.Q(l.Id)).Append(",\"name\":").Append(Remote.Q(l.Name))
                    .Append(",\"on\":").Append(l.On ? "true" : "false").Append(",\"volume\":").Append(l.Volume).Append("},");
            }
            foreach (Pod p in pods) {
                Entry r = p.Row;
                b.Append("{\"id\":").Append(Remote.Q(r.Id)).Append(",\"name\":").Append(Remote.Q(r.Name))
                    .Append(",\"on\":").Append(r.On ? "true" : "false").Append(",\"volume\":").Append(r.Volume).Append("},");
            }
            if (b[b.Length - 1] == ',') b.Length--;
            b.Append("],\"canRoute\":").Append(CanRoute(n) ? "true" : "false");
            if (layoutEpoch != null && n != null && n.Alive && !n.Listening &&
                n.Id == layoutOwner && (n == source || n.Rate == 0))
                b.Append(",\"layoutEpoch\":").Append(Remote.Q(layoutEpoch));
            if (own != null) b.Append(",\"listener\":").Append(Remote.Q(own));
            return b.ToString();
        }
    }

    // 报状态之前取本次订阅。状态发完才能放行它，期间的停播、重选都使它作废。
    public static Link Pending(NetSource n) {
        if (!n.Listening) return null;
        lock (gate) {
            foreach (Listener l in listeners) if (l.Peer == n && l.Active != null && !l.Active.Ready) return l.Active;
            return null;
        }
    }

    static Fault Denied() { return new Fault("not_allowed", Words.W("这条连接不能选择音箱", "This connection cannot choose speakers")); }
    static Fault Bad() { return new Fault("bad_value", Words.W("音箱命令的参数不对", "Invalid speaker command")); }

    public static Fault Command(NetSource n, string[] a) {
        lock (gate) {
            if (n == null || !n.Alive) return Denied();
            if (a[0] == "listen") {
                if (n.Rate != 0 || n.Id == "") return Denied();
                if (a.Length != 1) return Bad();
                if (!n.Listening) {
                    Listener l = new Listener(n);
                    l.Start();
                    listeners.Add(l);
                    n.Listening = true;
                    NetSource.RefreshPanels(includeSources: true);
                }
                return null;
            }
            if (!CanRoute(n)) return Denied();
            return Change(a);
        }
    }

    static Fault Change(string[] a) {
        int value;
        if (a.Length != 3 || a[1] == "" || !int.TryParse(a[2], NumberStyles.None, CultureInfo.InvariantCulture, out value)
            || value < 0 || value > 100 || (a[0] == "receiver" && a[2] != "0" && a[2] != "1")) return Bad();
        Pod pod = pods.Find(delegate(Pod p) { return p.Row.Id == a[1]; });
        if (pod != null) {
            if (a[0] == "rvol") pod.Row.Volume = value;
            else pod.Row.On = value == 1;
            Publish();
            return null;
        }
        Listener target = listeners.Find(delegate(Listener l) { return l.Id == a[1] && l.Peer.Alive; });
        if (target == null) return new Fault("not_found", Words.W("找不到这个音箱", "No such speaker"));
        if (a[0] == "rvol") target.Volume = value;
        else if (target.On != (value == 1)) {
            target.On = value == 1;
            if (!target.On) target.Flush();
            Publish();
        }
        if (target.On || a[0] == "receiver") Remember(target);
        target.Peer.Notify();
        return null;
    }

    // 停播、换声源、声源断开（包括撤销允许）立即作废所有选择。重连音箱也要重新选。
    public static void Source(NetSource n, bool stoppedHere = false) {
        lock (gate) {
            // Only a normal local stop may leave a preview. Its lifetime is that
            // of this exact registration, independent of the saved room levels.
            bool preview = stoppedHere && n == null && source == null && engine != null && !suspended;
            foreach (Listener l in listeners)
                l.Previous = preview && l.On && Preference(l) != null ? l.Volume : 0;
            foreach (Pod p in pods)
                p.Row.RecallLevel = preview && p.Row.On ? p.Row.Volume : 0;
            bus = null; engine = null;
            SuspendPods(true);
            foreach (Listener l in listeners) if (l.On) { l.On = false; l.Flush(); }
            source = n != null && n.Alive ? n : null;
            ownerTag = source == null ? null : Tag(source.Id);
            if (source != null) SetLayoutOwner(source.Id);
        }
    }

    public static void Disconnected(NetSource n) {
        lock (gate) {
            if (source == n) Source(null);
            if (!n.Listening) return;
            Listener l = listeners.Find(delegate(Listener x) { return x.Peer == n; });
            if (l != null) {
                listeners.Remove(l);
                l.Flush();
                Publish();
                NetSource.RefreshPanels(includeSources: true);
            }
            n.Listening = false;
        }
    }

    // 只有 Sync 核准了这一轮的引擎之后才能接入。重连同一声源保留勾选，换流号。
    public static void Start(NetSource n, object owner, bool paused, Dictionary<string, int> selected = null) {
        lock (gate) {
            if (source != n || (n != null && !n.Alive)) return;
            if (n == null) SetLayoutOwner(null);
            if (engine != null) Stop(engine);
            engine = owner; suspended = paused;
            foreach (Listener l in listeners) l.Previous = 0;
            foreach (Pod p in pods) p.Row.RecallLevel = 0;
            // 一次发布本机开始时仍在线的登记。掉线后即使重名，也不能沿用旧编号。
            if (n == null && selected != null) {
                int level;
                foreach (Listener l in listeners) {
                    if (!selected.TryGetValue(l.Id, out level) || level < 1 || level > 100 ||
                        !l.Peer.Alive || !Gate.Known(l.Peer.Id)) continue;
                    l.Volume = level;
                    l.On = true;
                    Remember(l);
                }
                foreach (Pod p in pods) {
                    if (!selected.TryGetValue(p.Row.Id, out level) || level < 1 || level > 100) continue;
                    p.Row.Volume = level;
                    p.Row.On = true;
                }
            }
            stream++; Publish();
        }
    }

    public static void Stop(object owner) {
        lock (gate) {
            if (owner == null || engine != owner) return;
            bus = null; engine = null;
            SuspendPods(false);
            foreach (Listener l in listeners) if (l.On) l.Flush();
        }
    }

    public static void Pause(object owner, bool pause) {
        lock (gate) {
            if (owner == null || engine != owner || suspended == pause) return;
            suspended = pause;
            if (pause) {
                bus = null;
                SuspendPods(false);
                foreach (Listener l in listeners) if (l.On) l.Flush();
            } else { stream++; Publish(); }
        }
    }

    static void Publish() {
        if (engine == null || suspended) { bus = null; return; }
        List<Link> links = new List<Link>();
        foreach (Listener l in listeners) if (l.On && l.Peer.Alive) {
            if (l.Active == null) { l.Active = new Link(l); l.Peer.Notify(); }
            links.Add(l.Active);
        }
        PodStream[] extra = SelectedPods();
        bus = links.Count == 0 && extra.Length == 0 ? null : new Bus(engine, stream, links.ToArray(), extra);
    }

    // 发送线程只取一次不可变快照。每次重新勾选都换 Link，旧包即使晚到也进不了新队列。
    public static Bus For(object owner) {
        Bus b = bus;
        return b != null && b.Owner == owner ? b : null;
    }

    public sealed class Bus {
        public readonly object Owner;
        readonly long streamId;
        readonly Link[] links;
        readonly PodStream[] extra;
        public Bus(object owner, long id, Link[] targets, PodStream[] speakers) { Owner = owner; streamId = id; links = targets; extra = speakers; }
        public void Send(long frame, long at, short[] samples, long originNs) {
            Packet p = new Packet { Stream = streamId, Frame = frame, At = at, Samples = samples, OriginNs = originNs };
            foreach (Link l in links) l.Sink.Offer(l, p);
            foreach (PodStream p1 in extra) p1.Offer(p);
        }
    }

    public sealed class Link {
        public readonly Listener Sink;
        public readonly Outbox Audio = new Outbox();
        public volatile bool Ready;
        public Link(Listener l) { Sink = l; }
    }

    // 一次订阅只有一个引擎写、一条连接读。多留一格给正在写的包，写完才发布序号。
    // 读端短暂没调度到时保留各包原来的播放时刻，只有真正溢出才跳到最新一包。
    public sealed class Outbox {
        // Leave enough room for a short write stall. Take still sends each
        // packet immediately and never forwards a missed playback deadline.
        public const int Capacity = 64; // about 510 ms at 44.1 kHz
        readonly Packet[] slots = new Packet[Capacity + 1];
        long posted, next;

        public void Offer(Packet p) {
            long n = Interlocked.Read(ref posted);
            slots[n % slots.Length] = p;
            Interlocked.Exchange(ref posted, n + 1);
        }

        public Packet Take(long now) {
            while (true) {
                long end = Interlocked.Read(ref posted);
                if (next == end) return null;
                if (end - next > Capacity) next = end - 1;
                Packet p = slots[next % slots.Length];
                // 取包期间若又被绕了一圈，不交出已被覆盖的格子。
                if (Interlocked.Read(ref posted) - next > Capacity) continue;
                next++;
                if (p.At > now) return p;
            }
        }
    }

    public sealed class Packet {
        public long Stream, Frame, At, OriginNs;
        public short[] Samples;
        public string Line(int volume, byte[] bytes) {
            for (int i = 0; i < Samples.Length; i++) {
                int x = Samples[i] * volume / 100;
                bytes[i * 2] = (byte)x; bytes[i * 2 + 1] = (byte)(x >> 8);
            }
            return "{\"stream\":" + Stream + ",\"frame\":" + Frame + ",\"at\":" + At + ",\"pcm\":\"" + Convert.ToBase64String(bytes) + "\"}";
        }
    }

    public sealed class Listener {
        public readonly NetSource Peer;
        public readonly string Tag;
        public readonly string Id = Guid.NewGuid().ToString("N"), Name;
        public bool On;
        internal int Previous;
        public volatile int Volume = 30;
        public volatile Link Active;
        readonly AutoResetEvent wake = new AutoResetEvent(false);
        int flush;

        public Listener(NetSource peer) {
            Peer = peer;
            Tag = Receivers.Tag(peer.Id);
            // 名字来自对端。不要把误填在这里的设备暗号或网络地址转给其他连接。
            Name = peer.Name.Contains(peer.Id) || System.Text.RegularExpressions.Regex.IsMatch(peer.Name, @"(?:\d+\.){3}\d+|:.*:|://")
                ? Words.W("未命名音箱", "Unnamed speaker") : peer.Name;
        }

        public void Start() {
            new Thread(Write, 1 << 18) { IsBackground = true, Name = "receiver" }.Start();
        }

        public void Flush() {
            Active = null;
            Interlocked.Exchange(ref flush, 1);
            wake.Set();
            Peer.Notify();
        }

        public void Announced(Link link) {
            if (Active != link) return;
            link.Ready = true;
            wake.Set();
        }

        public void Offer(Link link, Packet packet) {
            if (Active != link || !Peer.Alive) return;
            link.Audio.Offer(packet);
            wake.Set();
        }

        // 每台单独一条写线程。先取订阅再检查 flush，不能让新订阅的第一包抢在清空之前。
        void Write() {
            byte[] bytes = new byte[MainMix.Frames * 4];
            try {
                Peer.LimitAudioBacklog();
                while (Peer.Alive) {
                    Link link = Active;
                    if (Interlocked.Exchange(ref flush, 0) != 0) { Peer.Say("{\"flush\":true}"); continue; }
                    Packet p = link != null && link.Ready ? link.Audio.Take(Clock.Nanos() / 1000) : null;
                    if (p == null) { wake.WaitOne(); continue; }
                    Peer.SayAudio(link, p.At, p.Line(Volume, bytes));
                }
            } catch (Exception) { Peer.Close(""); }
        }
    }
}
