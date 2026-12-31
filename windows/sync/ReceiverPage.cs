// 主机保存电脑音箱和主 HomePod 两个开关。额外音箱只按本轮登记编号选择。
using System;
using System.Collections.Generic;
using System.Threading;

partial class Window {
    volatile bool choosing;
    int extraPlaying;
    void ShowTargets() {
        pc.Selected = now.UseSpeaker;
        pod.Selected = now.UsePod;
        pc.Enabled = pod.Enabled = !choosing && now.Calibration != "running";
        go.Enabled = first.Enabled = !choosing;
    }

    void SetTargets(bool speaker, bool pod) {
        if (choosing || now.Calibration == "running") return;
        int round = now.Round;
        choosing = true;
        ShowTargets();
        Work.Post(delegate {
            if (round != currentRound()) { choosing = false; return; }
            Fault fault = Remote.Do("targets " + (speaker ? "1" : "0") + (pod ? " 1" : " 0"));
            // 按下去后先等主机确认。只更新实际读回的选择，不自行猜测音量或开关。
            if (quiet) { choosing = false; return; }
            Later(delegate {
                choosing = false;
                if (fault != null) Say(fault.Text);
                // 等下次 Poll 带来新选择，再重新开放开关和开始按钮。
            });
        });
    }

    At receiverBack = At.Main;
    Func<List<Receivers.Entry>> readReceivers = Receivers.Snapshot;
    Func<string, Fault> changeReceiver = Receivers.Local;
    Func<int> currentRound = delegate { return Sync.Round; };
    List<Receivers.Entry> receivers = new List<Receivers.Entry>();
    readonly Dictionary<string, ReceiverRow> receiverRows = new Dictionary<string, ReceiverRow>();
    int receiverRound;
    static string MoreSpeakers { get { return Words.W("更多音箱", "More speakers"); } }
    bool CanChoose { get { return now.Phase == "on" && !choosing && now.Calibration != "running"; } }
    bool CanPreview {
        get { return now.Phase == "off" && string.IsNullOrEmpty(now.Source) && wish == "" &&
            now.Calibration != "running" && !GuestPlayback.Active && !Sync.Wanted; }
    }
    List<Receivers.Entry> Recallable() {
        if (CanPreview) return receivers.FindAll(e => {
            ReceiverRow row;
            return e.RecallLevel > 0 && receiverRows.TryGetValue(e.Id, out row) && !row.Draft.HasValue;
        });
        return receivers.FindAll(e => CanChoose && !now.Mute && !e.On && e.RecallLevel > 0);
    }
    ButtonPart RecallButton(List<Receivers.Entry> rows) {
        int round = now.Round;
        bool preview = CanPreview;
        return new ButtonPart { Kind = ButtonPart.Is.Quiet,
            Name = Words.Format("恢复上次的音箱（{0}）", "Restore previous speakers ({0})", rows.Count.ToString()),
            Click = delegate {
                if (preview) {
                    if (!CanPreview || choosing || round != now.Round || round != currentRound()) return;
                    // Recheck the roster before updating the draft. A click never
                    // joins an output or overrides a later manual choice.
                    var current = readReceivers();
                    foreach (var item in rows) {
                        ReceiverRow row;
                        if (receiverRows.TryGetValue(item.Id, out row) && !row.Draft.HasValue &&
                            current.Exists(e => e.Id == item.Id && e.RecallLevel == item.RecallLevel))
                            row.Draft = item.RecallLevel;
                    }
                    Apply(now);
                    return;
                }
                if (!CanChoose || now.Mute || round != now.Round) return;
                Work.Post(delegate {
                    if (round != currentRound()) return;
                    int added = Receivers.Recall(rows);
                    Later(delegate {
                        if (round != now.Round) return;
                        if (added != rows.Count) Say(Words.W("部分音箱已离线或状态有变", "Some speakers are no longer available"));
                        Apply(now);
                    });
                });
            }
        };
    }
    string PairTitle {
        get {
            int n = extraPlaying + (now.UseSpeaker ? 1 : 0) + (now.UsePod ? 1 : 0);
            return extraPlaying == 0 ? Words.On : n == 1 ? Words.W("已选 1 台音箱", "Speakers selected") :
                Words.Format("已选 {0} 台音箱", "{0} speakers selected", n.ToString());
        }
    }

    void OpenSpeakers() {
        if (at == At.Receivers) return;
        receiverBack = at == At.Settings ? At.Settings : At.Main;
        Go(At.Receivers);
    }
    RowPart ReceiverLink() {
        return new RowPart { Kind = RowPart.Is.Open, Name = MoreSpeakers, Icon = OscIcons.Speaker, Click = OpenSpeakers };
    }

    sealed class ReceiverRow {
        public readonly RowPart Pick = new RowPart { Kind = RowPart.Is.Switch };
        public readonly BarPart Level = new BarPart();
        public readonly BarPart Home = new BarPart();
        // null means untouched. Zero explicitly excludes this output from recall.
        public int? Draft;
        public int Revision;
        public volatile bool Waiting;
    }

    // 重名时把编号放在前面，长名字被截断仍能分辨。尾号也相同就再多显示一位。
    string ReceiverName(Receivers.Entry speaker) {
        int n = 0;
        foreach (Receivers.Entry other in receivers) {
            if (other.Name != speaker.Name || other.Id == speaker.Id) continue;
            n = Math.Max(4, n);
            while (n < speaker.Id.Length && other.Id.EndsWith(speaker.Id.Substring(speaker.Id.Length - n), StringComparison.Ordinal)) n++;
        }
        return n == 0 ? speaker.Name : speaker.Id.Substring(speaker.Id.Length - n) + " · " + speaker.Name;
    }

    void ToggleReceiver(string id, ReceiverRow row) {
        ReceiverRow active;
        if (choosing || row.Waiting || !receiverRows.TryGetValue(id, out active) || active != row) return;
        if (CanPreview) {
            if (currentRound() != now.Round) return;
            row.Draft = row.Draft > 0 ? 0 : Math.Max(1, row.Level.Volume);
            Apply(now);
        } else SendReceiver(id, row, "receiver " + id + (row.Pick.On1 ? " 0" : " 1"), false);
    }

    // 只由本窗口的开始按钮提交。预选不写入主机状态，远端开播也不能带走这份选择。
    void StartHere() {
        int round = now.Round;
        bool extrasOnly = !now.UseSpeaker && !now.UsePod;
        var selected = new Dictionary<string, int>();
        if (CanPreview) foreach (var item in receiverRows)
            if (item.Value.Draft > 0) selected.Add(item.Key, item.Value.Draft.Value);
        Pretend("connecting");
        if (selected.Count == 0) { Do("on"); return; }
        todo.AddStart(delegate {
            if (round != currentRound() || GuestPlayback.Active || Sync.Wanted) { wish = ""; Later(Redo); return; }
            if (extrasOnly && !Receivers.Snapshot().Exists(e => selected.ContainsKey(e.Id))) {
                wish = "";
                Say(Words.W("所选音箱已离线", "Some speakers are no longer available"));
                Later(Redo);
                return;
            }
            try { Remote.Box.On(selected); }
            catch (Exception e) { wish = ""; Say(e.Message); Later(Redo); }
        });
    }

    void ReadReceivers() {
        receivers = readReceivers();
        bool preview = CanPreview;
        extraPlaying = 0;
        bool changed = receiverRound != now.Round;
        if (changed) { receiverRows.Clear(); holdBars = 0; }
        receiverRound = now.Round;
        var bars = new List<BarPart> { pc, pod };
        foreach (string id in new List<string>(receiverRows.Keys))
            if (!receivers.Exists(delegate(Receivers.Entry e) { return e.Id == id; })) receiverRows.Remove(id);
        foreach (Receivers.Entry e in receivers) {
            string id = e.Id;
            ReceiverRow row;
            if (!receiverRows.TryGetValue(id, out row)) {
                row = new ReceiverRow();
                receiverRows.Add(id, row);
                row.Pick.Click = row.Home.ToggleOutput = delegate { ToggleReceiver(id, row); };
                row.Level.Moved = delegate(int v) {
                    if (!CanPreview) { SendReceiver(id, row, "rvol " + id + " " + N(v), true); return; }
                    ReceiverRow active;
                    if (choosing || currentRound() != now.Round || row.Draft.GetValueOrDefault() == 0 ||
                        !receiverRows.TryGetValue(id, out active) || active != row) return;
                    row.Draft = v;
                    Apply(now);
                };
            }
            if (!preview) row.Draft = null;
            bool selected = preview ? row.Draft > 0 : e.On;
            int volume = row.Draft > 0 ? row.Draft.Value : e.Volume;
            if (selected) extraPlaying++;
            row.Pick.Name = ReceiverName(e);
            row.Pick.On1 = selected;
            row.Pick.Enabled = (CanChoose || preview && !choosing) && !row.Waiting;
            row.Level.Name = Words.W("音量", "Volume") + " · " + row.Pick.Name;
            if (!row.Level.Held) row.Level.Volume = volume;
            row.Level.State = !CanChoose && !(preview && selected && !choosing) ? BarPart.Is.Off : now.Mute ? BarPart.Is.Muted : BarPart.Is.Normal;
            row.Home.Name = row.Pick.Name;
            row.Home.Slice = bars.Count;
            row.Home.Enabled = row.Pick.Enabled;
            row.Home.Selected = selected;
            row.Home.Note = now.Calibration == "running" ? Words.W("正在校准…", "Aligning…") :
                row.Waiting || choosing ? Words.W("正在更新…", "Updating…") :
                preview && !row.Draft.HasValue && e.RecallLevel > 0 ?
                    Words.Format("上次 {0}%", "Previously {0}%", e.RecallLevel.ToString()) :
                preview ? (selected ? Words.W("已选", "Selected") : Words.W("点按选择", "Tap to select")) :
                !CanChoose ? Words.W("正在连接…", "Connecting…") :
                !now.Mute && !e.On && e.RecallLevel > 0 ? Words.Format("上次 {0}%", "Previously {0}%", e.RecallLevel.ToString()) : "";
            row.Home.State = !selected || !(CanChoose || preview) ? BarPart.Is.Off : now.Mute ? BarPart.Is.Muted : BarPart.Is.Normal;
            if (row.Home.With == null || (!row.Home.Held && !row.Home.With.Drags(row.Home) && (preview || !selected || Ms > holdBars)))
                row.Home.Volume = selected ? volume : 0;
            bars.Add(row.Home);
        }
        if (!changed && bars.Count == both.Bars.Length) {
            for (int i = 0; i < bars.Count; i++) if (bars[i] != both.Bars[i]) { changed = true; break; }
        } else changed = true;
        if (changed) BindMixer(bars.ToArray());
        Page.Disc.Resize(bars.Count);
        for (int i = 2; i < bars.Count; i++) Page.Disc.Mute(i, !bars[i].Selected || now.Mute);
    }

    void SendReceiver(string id, ReceiverRow row, string command, bool slider) {
        ReceiverRow active;
        if (!CanChoose || !receiverRows.TryGetValue(id, out active) || active != row) return;
        int round = now.Round;
        // 拖动时只保留本条最后一次，不能盖掉另一台音箱的调节。
        int revision = slider ? Interlocked.Increment(ref row.Revision) : 0;
        if (!slider) { row.Waiting = true; row.Home.Enabled = row.Pick.Enabled = false; }
        Work.Post(delegate {
            if (round != currentRound()) { row.Waiting = false; return; }
            if (slider && revision != Thread.VolatileRead(ref row.Revision)) return;
            Fault fault = changeReceiver(command);
            if (!slider) row.Waiting = false;
            Later(delegate {
                if (now.Round != round || at != At.Receivers && at != At.Main) return;
                if (fault != null) Say(fault.Text);
                Apply(now);
            });
        });
    }

    void ReceiverShape(List<string> parts) {
        if (at == At.Main) {
            parts.Add(now.Round.ToString());
            foreach (Receivers.Entry e in receivers) parts.Add(e.Id);
            foreach (var entry in Recallable()) parts.Add("recall:" + entry.Id + ":" + entry.RecallLevel);
        }
        if (at != At.Receivers) return;
        parts.Add(computerVisit == null ? "idle" : nextComputerSearch == 0 ? "search" : "list");
        parts.Add(GuestPlayback.Status);
        parts.Add(GuestPlayback.Active.ToString());
        parts.Add(now.Round.ToString());
        parts.Add(now.Phase);
        parts.Add(now.Calibration);
        foreach (Receivers.Entry e in receivers) parts.Add(e.Id);
    }

    // 复用窗口轮询。只在“更多音箱”可见而且空闲时查找，不因发现或重现而连接。
    Func<int, List<Finder.Found>> readComputers = Finder.Computers;
    Action<Finder.Found> joinComputer = GuestPlayback.Join;
    List<Finder.Found> computers = new List<Finder.Found>();
    bool findingComputers;
    object computerVisit;
    int computerNetwork;
    long nextComputerSearch;

    bool CanBrowse {
        get { return looking && at == At.Receivers && WindowState != System.Windows.Forms.FormWindowState.Minimized
            && now.Phase == "off" && !Sync.Wanted && !GuestPlayback.Active; }
    }
    bool CurrentSearch {
        get { return computerVisit != null && computerNetwork == Thread.VolatileRead(ref networkVersion) && CanBrowse; }
    }
    void EndComputerSearch() {
        if (computerVisit == null) return;
        computerVisit = null;
        computers.Clear();
        nextComputerSearch = 0;
        shape = "";
        // 正在执行的扫描由原回调收尾。快速返回时也只允许一个查询在途。
    }
    void UpdateComputers() {
        if (!CanBrowse) { EndComputerSearch(); return; }
        if (computerNetwork != Thread.VolatileRead(ref networkVersion)) EndComputerSearch();
        if (findingComputers || Ms < nextComputerSearch) return;
        if (computerVisit == null) {
            computerNetwork = Thread.VolatileRead(ref networkVersion);
            computerVisit = new object();
        }
        object visit = computerVisit;
        findingComputers = true;
        Bg(delegate {
            List<Finder.Found> found;
            try { found = readComputers(1700); } catch { found = new List<Finder.Found>(); }
            Later(delegate {
                findingComputers = false;
                if (visit == computerVisit && CurrentSearch) {
                    nextComputerSearch = Ms + 4000;
                    var seen = new HashSet<string>(StringComparer.Ordinal);
                    found.RemoveAll(f => Gate.GoodId(f.HostId) && !seen.Add(f.HostId));
                    // 公告返回顺序可能变化。内容相同时保留旧行、键盘焦点和按下状态。
                    if (!SameComputers(found)) { computers = found; shape = ""; }
                }
                if (looking && at == At.Receivers) Apply(now);
            });
        });
    }
    bool SameComputers(List<Finder.Found> found) {
        if (found.Count != computers.Count) return false;
        foreach (Finder.Found old in computers)
            if (!found.Exists(f => f.Name == old.Name && f.HostId == old.HostId && f.Host == old.Host && f.Port == old.Port)) return false;
        return true;
    }
    string ComputerName(Finder.Found computer) {
        string id = computer.HostId;
        if (!Gate.GoodId(id) || !computers.Exists(f => f != computer && f.Name == computer.Name)) return computer.Name;
        int n = 4;
        while (n < id.Length && computers.Exists(f => f != computer && f.Name == computer.Name &&
            f.HostId != null && f.HostId.EndsWith(id.Substring(id.Length - n), StringComparison.Ordinal))) n++;
        return id.Substring(id.Length - n) + " · " + computer.Name;
    }
    void ChooseComputer(Finder.Found computer) {
        if (!CurrentSearch || !computers.Contains(computer)) return;
        EndComputerSearch();
        joinComputer(computer);
        Redo();
    }
    void PutReceivers(List<object> parts) {
        object guest = GuestPlayback.Session;
        bool active = guest != null;
        if (active || now.Phase == "off") {
            if (GuestPlayback.Status != "") { parts.Add(new TextPart(GuestPlayback.Status)); parts.Add(8); }
            bool browsing = computerVisit != null, initial = browsing && nextComputerSearch == 0;
            parts.Add(new ButtonPart { Kind = ButtonPart.Is.Quiet, Enabled = !initial,
                Name = active ? StopReceiving : initial ? Words.W("正在寻找…", "Searching…")
                    : browsing ? Words.Search : Words.W("接收其他电脑的声音", "Receive audio from another computer"),
                Click = delegate {
                    if (active) StopGuest(guest);
                    else if (CanBrowse) { nextComputerSearch = 0; Apply(now); }
                } });
            if (active) return;
            if (browsing && !initial && computers.Count == 0) {
                parts.Add(8);
                parts.Add(new TextPart(Words.W("要接收 Mac 的声音，请在 Mac 的同响设置中打开「让别的设备放到这台 Mac」。",
                    "To receive Mac audio, enable “Other devices may play here” in ZoscSync settings on the Mac.")));
            }
            if (computers.Count > 0) {
                parts.Add(8);
                parts.Add(new TextPart(Words.W("选择从哪台电脑接收声音。", "Choose a computer to receive audio from.")));
            }
            foreach (Finder.Found f in computers) {
                Finder.Found computer = f;
                parts.Add(new RowPart { Kind = RowPart.Is.Open, Name = ComputerName(f), Icon = OscIcons.Speaker,
                    Click = delegate { ChooseComputer(computer); } });
            }
            parts.Add(Osc.SectionSize);
        }
        if (receivers.Count == 0) {
            parts.Add(new TextPart(Words.W("在 Mac 上选择这台电脑，再到设置里打开「让这台 Mac 也当音箱」。",
                "Select this computer on the Mac, then turn on “Use this Mac as an extra speaker” in Settings.")));
            return;
        }
        string note = now.Calibration == "running" ? Words.W("对齐完成后再选音箱。", "Wait for alignment to finish.")
            : CanPreview ? Words.W("先选音箱，回到主页开始播放。", "Choose speakers, then start playback from Home.")
            : !CanChoose ? Words.W("正在连接…", "Connecting…")
            : Words.W("音量可以单独调。停下或换声源后要重新选。", "Adjust each volume separately. Choose again after stopping or switching sources.");
        parts.Add(new TextPart(note));
        foreach (Receivers.Entry e in receivers) {
            ReceiverRow row = receiverRows[e.Id];
            parts.Add(Osc.SectionSize);
            parts.Add(row.Pick);
            parts.Add(Osc.BarGapSize);
            parts.Add(row.Level);
        }
    }
}
