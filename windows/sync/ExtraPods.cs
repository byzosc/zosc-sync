// 额外 HomePod 与已注册的电脑共用选择和音量协议。只有明确选中才建立 AirPlay 会话。
using System;
using System.Collections.Generic;
using System.Threading;

static partial class Receivers {
    static readonly List<Pod> pods = new List<Pod>();

    internal sealed class Pod {
        public readonly Entry Row;
        public readonly Finder.Found Device;
        public PodStream Active;
        public Pod(Finder.Found f) {
            Device = f;
            Row = new Entry { Id = Guid.NewGuid().ToString("N"), Name = f.Name, Volume = 30 };
        }
        public void Detach() {
            if (Active != null) Active.Cancel();
            Active = null;
        }
    }

    static bool SameDevice(Finder.Found x, Finder.Found y) {
        return x != null && y != null && x.Host == y.Host && x.Port == y.Port;
    }

    public static void Discover(List<Finder.Found> devices, Finder.Found primary) {
        lock (gate) {
            List<Pod> next = new List<Pod>();
            foreach (Finder.Found f in devices) {
                if (!(f.Model ?? "").StartsWith("AudioAccessory", StringComparison.Ordinal) ||
                    string.IsNullOrEmpty(f.Host) || string.IsNullOrEmpty(f.Name) || f.Port <= 0 ||
                    SameDevice(f, primary) || next.Exists(delegate(Pod p) { return SameDevice(p.Device, f); })) continue;
                // 新服务绝不按名字继承另一个设备的勾选。
                Pod old = pods.Find(delegate(Pod p) { return SameDevice(p.Device, f) && p.Row.Name == f.Name; });
                next.Add(old ?? new Pod(f));
            }
            bool changed = pods.Count != next.Count;
            for (int i = 0; !changed && i < pods.Count; i++) changed = pods[i] != next[i];
            foreach (Pod p in pods) if (!next.Contains(p)) p.Detach();
            pods.Clear(); pods.AddRange(next);
            Publish();
            if (changed) NetSource.RefreshPanels(includeSources: true);
        }
    }

    static void SuspendPods(bool clear) {
        foreach (Pod p in pods) { p.Detach(); if (clear) p.Row.On = false; }
    }

    static PodStream[] SelectedPods() {
        List<PodStream> selected = new List<PodStream>();
        Engine real = engine as Engine;
        if (real != null) foreach (Pod p in pods) {
            if (!p.Row.On) { p.Detach(); continue; }
            if (p.Active == null) {
                p.Active = new PodStream(p, real.Latency);
                p.Active.Start();
            }
            p.Active.Volume = p.Row.Volume;
            selected.Add(p.Active);
        }
        return selected.ToArray();
    }

    // 每只各有一条有界队列。握手、音量、发送、关闭都不在混音线程上执行。
    internal sealed class PodStream {
        readonly Pod pod;
        readonly AirPlaySender air;
        readonly Outbox queue = new Outbox();
        volatile bool stopped, connected;
        public volatile int Volume;
        public PodStream(Pod p, int latency) {
            pod = p; Volume = p.Row.Volume;
            air = new AirPlaySender(p.Device.Host, p.Device.Port, latency);
            air.Dead = delegate { stopped = true; };
        }
        public void Start() { new Thread(Run) { IsBackground = true, Name = "extra-airplay" }.Start(); }
        public void Cancel() {
            stopped = true;
            if (!connected) ThreadPool.QueueUserWorkItem(delegate { air.CancelConnect(); });
        }
        public void Offer(Packet packet) {
            if (connected && !stopped) queue.Offer(packet);
        }
        void Run() {
            try {
                if (stopped) return;
                air.Connect();
                connected = true;
                long expected = -1;
                int level = -1;
                while (!stopped) {
                    Packet packet = queue.Take(Clock.Nanos() / 1000);
                    if (packet == null) { Thread.Sleep(2); continue; }
                    if (expected < 0) {
                        // 从当前帧起算这只音箱的第零帧。不要把本机音箱的补偿再加到 AirPlay 上。
                        level = Volume;
                        air.Begin(packet.OriginNs + packet.Frame * 1000000000L / MainMix.Rate, level);
                    } else if (packet.Frame != expected) {
                        // 发送落后超过队列时不能把新声音排进旧时间线。
                        break;
                    }
                    if (level != Volume) { level = Volume; air.SetVolume(level); }
                    if (stopped) break;
                    air.SendFrames(packet.Samples);
                    expected = packet.Frame + MainMix.Frames;
                }
            } catch (Exception) {
                // 只撤下失败的音箱，其他输出维持原来的播放进度。
            } finally {
                stopped = true;
                lock (gate) {
                    if (pod.Active == this) {
                        pod.Active = null; pod.Row.On = false; Publish();
                    }
                }
                air.Close();
            }
        }
    }
}
