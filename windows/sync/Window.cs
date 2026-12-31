// 托盘和窗口。部件、颜色、字号、动效全在 design/ 里，这里只管摆在哪、按了做什么；该是什么样由 Face.cs 算，说什么由 Words.cs 定。
// 声卡和播放器都在别的线上问（Poll），窗口这条线不等它们，不会卡。
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Globalization;
using System.Net.NetworkInformation;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;

partial class Window : Pane {
    enum At { Main, Pc, Pod, Settings, Languages, Scan, Devices, Device, Receivers }
    static readonly int[] Lat = { 11025, 22050, 66150 };
    const float Head = 4; // 顶上那一行从哪儿起。窗口自己有标题栏，所以比 Mac 的靠上

    readonly NotifyIcon tray = new NotifyIcon(); readonly ToolStripMenuItem flip = new ToolStripMenuItem(); readonly Todo todo; readonly bool quiet; bool quitting; volatile bool looking; At at = At.Main; string device = "";
    Snap now = new Snap(); Face face; readonly Told told = new Told(); string said = ""; long sayUntil, holdBars, holdOffset, holdPick, searchUntil; volatile Func<string> warn; Action tip = delegate { };
    volatile string wish = ""; int wishRound; long wishEnds, began; volatile bool complained; // 见 Pretend；这次放不成说过没有
    bool shownSync, shownLight, keys; string shownTip = null; readonly Dictionary<At, string> left = new Dictionary<At, string>(); // 见 Go
    readonly Action podMore; // 点名字打开详情。点一下就加进来的那种没有
    // 主界面的部件一直留着，换了内容才有动画
    readonly DiscPart disc = new DiscPart(), blank = new DiscPart { Aside = false }; readonly BarPart pc = new BarPart { Slice = 0, Limit = Osc.FeelLimit }, pod = new BarPart { Slice = 1 }; BarsPart both; readonly SongPart song = new SongPart(); readonly ButtonPart go = new ButtonPart(), first = new ButtonPart(), second = new ButtonPart { Kind = ButtonPart.Is.Plain };
    // 别的页上会变的
    readonly BarPart offset = new BarPart { Range = 250 }; readonly TextPart offsetNote = new TextPart(""), roleNote = new TextPart(""); readonly ButtonPart listen = new ButtonPart { Kind = ButtonPart.Is.Quiet }, auto = new ButtonPart { Kind = ButtonPart.Is.Plain, Small = true }, search = new ButtonPart { Kind = ButtonPart.Is.Quiet }; readonly PickPart role = new PickPart(), delay = new PickPart(); readonly RowPart mute = new RowPart { Kind = RowPart.Is.Switch }; string shape = "";

    static long Ms { get { return Clock.Nanos() / 1000000; } }
    static string N(double v) { return v.ToString("0.#", CultureInfo.InvariantCulture); }

    /// still：只画图片用，不要托盘、不去问声卡
    public Window(bool still) : base(Words.App, Osc.PanelSize) {
        quiet = still;
        todo = new Todo(delegate(string c, int n, bool lost) {
            if ((c == "on" || c == "again") && GuestPlayback.Active) { wish = ""; Later(Redo); return; }
            Fault f = Remote.Do(c);
            if (f != null) { wish = ""; Say(f.Text); Later(Redo); }
        });
        Page.Disc = new SyncDisc(2, Still); Page.Disc.OnLock = delegate { if (face != null) Apply(now); };
        BindMixer(pc, pod);
        pc.ToggleOutput = delegate { SetTargets(!now.UseSpeaker, now.UsePod); };
        pod.ToggleOutput = delegate { SetTargets(now.UseSpeaker, !now.UsePod); };
        if (quiet) currentRound = delegate { return now.Round; };
        offset.Moved = delegate(int v) { holdOffset = Ms + 1500; Do("offset " + N(now.OffsetAuto + v)); };
        pc.More = delegate { Go(At.Pc); }; podMore = pod.More = delegate { Go(At.Pod); }; pod.Click = delegate { Item i = face == null || face.Pod != BarIs.Out ? null : face.Spare; if (i == null) { Go(At.Pod); return; } i.On = true; Apply(now); Do("pod " + i.Id); };
        song.Previous = delegate { Do("prev"); }; song.Next = delegate { Do("next"); }; song.Toggle = delegate { bool p = song.Playing; song.Playing = !p; Do(p ? "pause" : "play"); };
        go.Click = delegate { if (face != null) Press(face.Go); }; first.Click = delegate { if (face != null) Press(face.First); }; second.Click = delegate { if (face != null) Press(face.Second); };
        mute.Click = delegate { mute.On1 = !mute.On1; holdPick = Ms + 1500; Do("mute " + (mute.On1 ? 1 : 0)); }; role.Changed = delegate(int i) { holdPick = Ms + 1500; Do("rear " + i); }; delay.Changed = delegate(int i) { holdPick = Ms + 3000; Do("latency " + Lat[i]); };
        listen.Click = delegate { Do("calibrate"); }; auto.Click = delegate { offset.Volume = 0; holdOffset = Ms + 1500; Do("offset " + N(now.OffsetAuto)); }; search.Click = Search;
        KeyDown += delegate(object o, KeyEventArgs e) { if (e.KeyCode == Keys.Escape) { if (at == At.Main) Hide(); else Go(Up); } };
        Build(); if (still) return;

        ContextMenuStrip m = TrayMenu(Open);
        try { Icon = System.Drawing.Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch (Exception) { } tray.ContextMenuStrip = m; tray.MouseClick += delegate(object o, MouseEventArgs e) { if (e.Button == MouseButtons.Left) { if (Visible && ActiveForm == this) Hide(); else Open(); } }; tray.BalloonTipClicked += delegate { tip(); }; Signs(false, true); tray.Visible = true;
        Turned = delegate { Signs(shownSync, true); }; Microsoft.Win32.SystemEvents.UserPreferenceChanged += delegate { Later(delegate { if (OscTray.LightTaskbar != shownLight) Signs(shownSync, true); }); }; // 任务栏的深浅可以跟应用的不一样，单独看
        Gate.Welcomed = delegate(string name, string ip) { Later(delegate { if (at == At.Scan) Go(At.Main); Tip(Words.Joined(name), Words.JoinedNote(ip), ToolTipIcon.Info, delegate { Open(); Go(At.Devices); }); }); };
        NetworkChange.NetworkAddressChanged += AddressChanged;
        Gate.Away = Away; Bg(Poll); Bg(Sync.Scan);
    }

    object shownGuest;
    readonly DiscPart guestDisc = new DiscPart { Aside = false };
    static string StopReceiving { get { return Words.W("停止接收", "Stop receiving"); } }
    void StopGuest(object session) {
        GuestPlayback.LeaveSession(session);
        Redo();
    }

    // 按打开菜单时显示的动作执行。期间状态改变，绝不能把“停止”变成“开始”。
    Action trayCommand;
    void UpdateTrayCommand() {
        object session = GuestPlayback.Session;
        bool playing = Sync.Wanted;
        flip.Text = session != null ? StopReceiving : playing ? Words.Stop : Words.Start;
        trayCommand = delegate {
            if (session != null) StopGuest(session);
            else if (playing == Sync.Wanted && !GuestPlayback.Active) Press(playing ? Act.Only : Act.Start);
        };
    }
    ContextMenuStrip TrayMenu(Action show) {
        var menu = new ContextMenuStrip();
        var open = menu.Items.Add(Words.Open, null, delegate { show(); });
        menu.Items.Add(flip);
        flip.Click += delegate { trayCommand(); };
        var speakers = menu.Items.Add(MoreSpeakers, null, delegate { show(); OpenSpeakers(); });
        var scan = menu.Items.Add(Words.Remote, null, delegate { show(); Go(At.Scan); });
        menu.Items.Add(new ToolStripSeparator());
        var quit = menu.Items.Add(Words.Quit, null, delegate { quitting = true; Close(); });
        UpdateTrayCommand();
        menu.Opening += delegate {
            UpdateTrayCommand();
            open.Text = Words.Open; speakers.Text = MoreSpeakers; scan.Text = Words.Remote; quit.Text = Words.Quit;
        };
        return menu;
    }

    /// 照设置里选的语言说话，开第一个窗口之前也要调一次
    public static void Speak() { Words.Use(Store.Get("lang", "")); OscText.Chinese = Words.Zh; }
    static Thread Bg(ThreadStart f) { Thread t = new Thread(delegate() { try { f(); } catch (Exception e) { Store.Log(e.Message); } }) { IsBackground = true }; t.SetApartmentState(ApartmentState.MTA); t.Start(); return t; }
    void Later(Action a) { if (IsHandleCreated) try { BeginInvoke(a); } catch (InvalidOperationException) { } }
    void Do(string c) { todo.Add(c); }
    /// 没办成的事说四秒：主界面写在圆盘旁边那行小字里，别的页从底下冒出来
    public void Say(string s) { said = s; sayUntil = Ms + Osc.ToastWaitMs; }
    /// 圆盘旁边说两秒
    void Whisper(string s) { said = s; sayUntil = Ms + Osc.HintWaitMs; }
    /// 一直说着，直到不对了为止。null 是好了
    public void Warn(Func<string> s) { warn = s; }
    /// 托盘上冒一句。点了做 click
    void Tip(string title, string text, ToolTipIcon icon, Action click) { tip = click; tray.ShowBalloonTip(8000, title, text, icon); }

    // ---- 问状态：窗口开着时一秒三次；藏着时只看齐没齐、放没放成，给托盘用 ----

    void Poll() {
        Told t = new Told();
        while (true) {
            if (looking) { Snap s = Remote.Box.Read(); Later(delegate { Apply(s); }); Thread.Sleep(300); }
            else {
                Engine e = Sync.Current; string bad = Sync.Trouble; Snap s = new Snap { Phase = Sync.Phase, Trouble = bad, Err = e == null ? double.NaN : e.Error, Level = 1 }; t.See(s, Ms); t.Locked = Sync.Targets == 3 && s.Phase == "on" && (Math.Abs(s.Err) < Osc.SlipLockedMs || t.Locked && t.Loose * 1000 < Osc.SlipLooseFor); bool sync = t.Locked; Later(delegate { Signs(sync, false); });
                if (bad == "") complained = false; else if (!complained && (s.Phase == "off" || t.Bad * 1000 > Osc.LostWaitMs)) { complained = true; Snap all = Remote.Box.Read(); Later(delegate { Moan(all); }); }
                for (int i = 0; i < 10 && !looking; i++) Thread.Sleep(100);
            }
        }
    }
    /// 窗口藏着的时候放不成了：托盘上说一声，不然按了「一起响」什么都没发生
    void Moan(Snap s) { string[] w = Words.Trouble(s.Trouble, s.Pod, s.Source, s.Ended, s.Phase == "connecting", s.Played, s.Message, s.UseSpeaker); string rest = string.Join(Words.Zh ? "" : " ", w, 1, w.Length - 1); Tip(w[0], rest == "" ? Words.App : rest, ToolTipIcon.Warning, Open); }
    protected override void OnVisibleChanged(EventArgs e) { base.OnVisibleChanged(e); looking = Visible && !quiet; if (!Visible) EndComputerSearch(); if (!Visible && at == At.Scan) Go(At.Main); }

    [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr w, int m, IntPtr a, IntPtr b);
    Icon small;
    /// 托盘和标题栏上的小记号：齐了是一张整盘，没齐是错开的三片
    void Signs(bool sync, bool anyway) {
        int outputs = Sync.Targets;
        string status = GuestPlayback.Active ? GuestPlayback.Status : !Sync.Wanted ? Words.Off : outputs == 3 ? (sync ? PairTitle : Words.Drift)
            : Sync.Phase != "on" ? Words.W("正在连接", "Connecting")
            : outputs == 2 ? "HomePod" : outputs == 1 ? Words.Pc : MoreSpeakers;
        string say = Words.App + "\n" + status; if (say != shownTip) tray.Text = shownTip = say; if (shownSync == sync && !anyway) return;
        shownSync = sync; shownLight = OscTray.LightTaskbar; Icon old = tray.Icon, was = small; tray.Icon = OscTray.Make(sync, shownLight); if (old != null) old.Dispose();
        small = OscTray.Make(sync, !Osc.Dark); if (IsHandleCreated) SendMessage(Handle, 0x80, IntPtr.Zero, small.Handle); if (was != null) was.Dispose();
    }
    protected override void OnHandleCreated(EventArgs e) { base.OnHandleCreated(e); if (small != null) SendMessage(Handle, 0x80, IntPtr.Zero, small.Handle); }

    // ---- 按了按钮 ----

    void Press(Act a) {
        if (GuestPlayback.Active) { Redo(); return; }
        if (choosing && (a == Act.Start || a == Act.Again)) return;
        switch (a) {
            case Act.Start: StartHere(); break;
            case Act.Again: Pretend("connecting"); Do("again"); break;
            case Act.Stop: if (Ms - began > 600) goto case Act.Only; break; // 「一起响」一按就变成「停下」：手快点了两下，别又停掉
            case Act.Only: case Act.Fine: Pretend("off"); Do("off"); break;
            case Act.Pick: Go(face.PickPod ? At.Pod : At.Pc); break;
        }
    }
    /// 按了开、停，当场就画成要去的样子。主机报来的要还是按之前那一轮的，先不信它；最多三秒
    void Pretend(string phase) { wishRound = now.Round; wishEnds = Ms + 3000; if (phase == "connecting") began = Ms; wish = phase; Apply(now); }
    void Search() { searchUntil = Ms + 3000; Do("scan"); Apply(now); }

    // ---- 走到哪一页 ----

    At detailsBack = At.Main;
    At Up { get { return at == At.Pc || at == At.Pod ? detailsBack : at == At.Receivers ? receiverBack : at == At.Device ? At.Devices : at == At.Scan || at == At.Devices || at == At.Languages ? At.Settings : At.Main; } }
    /// 用键盘的人：进去时焦点在返回键上，回来时还在刚才那一样上。用鼠标的人看不到焦点框
    int ChosenLanguage { get { return Math.Max(0, Array.IndexOf(Words.Tongues, Store.Get("lang", ""))); } }
    void Go(At where) {
        if (where == At.Pc || where == At.Pod) detailsBack = at == At.Settings ? At.Settings : At.Main;
        bool back = where == Up && where != at; if (keys && !back) { AccessibleObject f = Page.AccessibilityObject.GetFocused(); left[at] = f == null ? "" : f.Name; }
        if (at == At.Scan && where != At.Scan) { Gate.DropKey(); issuedCode = false; }
        at = where; shape = ""; Rewind(); if (where == At.Pod && now.Pods.Count == 0) Search(); if (where == At.Receivers) ReadReceivers(); Build(); Apply(now); if (!keys) return;
        string name; if (!back || !left.TryGetValue(where, out name)) name = Words.GoBack; Part p = Page.Parts.Find(delegate(Part x) { return x.CanFocus && x.Name == name; }); if (p != null) Page.Look(p);
    }
    protected override bool ProcessCmdKey(ref Message m, Keys k) { keys = true; return base.ProcessCmdKey(ref m, k); }
    protected override void WndProc(ref Message m) { if (m.Msg == 0x0210) keys = false; base.WndProc(ref m); } // WM_PARENTNOTIFY：鼠标在里面按下了

    // ---- 状态放到部件上。只改字段，要不要动、怎么动部件自己知道 ----

    void Apply(Snap s) { Apply(s, false); }
    /// opening：窗口刚打开，圆盘直接站在该在的地方，不从头演一遍
    void Apply(Snap s, bool opening) {
        if (wish != "") { if (Ms < wishEnds && s.Round == wishRound) { s.Phase = wish; s.Trouble = s.Ended = s.Message = ""; s.Err = double.NaN; if (wish == "off") s.Source = ""; } else wish = ""; }
        now = s; UpdateComputers();
        object guest = GuestPlayback.Session;
        if (shownGuest != guest) { shownGuest = guest; receiverRows.Clear(); shape = ""; }
        // 接收时由音源端控制音量。本机没有在分发，不能沿用本机“关着 / 一起响”的操作。
        if (guest != null && at == At.Main) {
            guestDisc.Title = Words.W("这台电脑是音箱", "This PC is a speaker");
            guestDisc.Second = GuestPlayback.Status;
            Page.Disc.Resize(1);
            Page.Disc.Mute(0, false);
            Page.Disc.Level = 0;
            if (opening) Page.Disc.Place(SyncDisc.Is.Off); else Page.Disc.Set(SyncDisc.Is.Off);
            toast.Name = Ms < sayUntil ? said : "";
            if (!quiet) Signs(false, false);
            if (Shape() != shape) Build();
            Page.Wake();
            return;
        }
        ReadReceivers(); ShowTargets(); SyncDisc d = Page.Disc; told.Locked = d.State == SyncDisc.Is.Lock; told.Done = d.InSync; told.See(s, Ms); face = Face.Of(s, told, extraPlaying); if (!face.Main) complained = true; else if (s.Trouble == "") complained = false;
        int[] lost = face.Disc == SyncDisc.Is.Fault ? new[] { 1 } : new int[0]; if (opening) { d.Place(face.Disc, lost); told.Locked = d.State == SyncDisc.Is.Lock; told.Done = d.InSync; face = Face.Of(s, told, extraPlaying); } else d.Set(face.Disc, lost); d.Mute(0, face.Quiet || !s.UseSpeaker); d.Mute(1, face.Quiet || !s.UsePod); d.Level = s.Phase == "on" && !s.Mute ? s.Level : 0;
        var warning = warn;
        bool saying = Ms < sayUntil, here = at == At.Main && face.Main;
        bool ready = face.Main && CanPreview && extraPlaying > 0;
        DiscPart w = face.Main ? disc : blank;
        w.Title = ready || face.Title == Words.On ? PairTitle : face.Title;
        w.Second = here && saying ? said : here && warning != null ? warning() :
            ready ? Words.W("等待开始播放", "Ready to play") : string.Join("\n", face.Note);
        toast.Name = saying && !here ? said : "";
        pc.Name = Words.Pc; pc.Note = ""; pc.State = Bar(face.Pc);
        if (!pc.Held && !both.Drags(pc) && (!s.UseSpeaker || Ms > holdBars)) pc.Volume = s.UseSpeaker ? Math.Max(0, s.Volume) : 0;
        pod.More = face.Pod == BarIs.Out ? null : podMore; pod.Name = face.PodName; pod.Note = s.UsePod ? face.PodNote : ""; pod.State = Bar(face.Pod);
        if (!pod.Held && !both.Drags(pod) && (!s.UsePod || Ms > holdBars)) pod.Volume = s.UsePod ? (int)Math.Round(s.PodVolume) : 0;
        both.Name = Words.Link;
        song.Song = face.Song; song.Artist = face.Artist; song.Playing = face.Playing; song.Words = new[] { Words.Prev, Words.Play, Words.Pause, Words.Next };
        go.Name = face.Go == Act.Start && (!s.UseSpeaker || !s.UsePod || extraPlaying > 0) ? Words.W("开始播放", "Start playback") : Label(face.Go); go.Icon = face.Go == Act.Stop ? OscIcons.Stop : null; first.Name = Label(face.First); second.Name = Label(face.Second); second.Visible = face.Second != Act.None;
        if (Ms > holdPick) { both.Linked = s.Linked; mute.On1 = s.Mute; role.Chosen = s.Rear ? 1 : 0; roleNote.Name = Words.RoleNotes[role.Chosen]; delay.Chosen = Array.IndexOf(Lat, s.Latency); } if (Ms > holdOffset) offset.Volume = (int)Math.Max(-250, Math.Min(250, Math.Round(s.Offset - s.OffsetAuto))); auto.Enabled = offset.Volume != 0;
        bool run = s.Calibration == "running"; listen.Enabled = s.Phase == "on" && s.UseSpeaker && s.UsePod && !s.Mute && !run; offsetNote.Name = run ? Words.CalibrateNote : s.Calibration != "" && s.Phase == "on" ? Words.Aligned(s.Calibration == "done", s.Message) : Words.AlignNote; bool looks = Ms < searchUntil; search.Enabled = !looks; search.Name = looks ? Words.Searching : Words.Search;
        if (!quiet) Signs(face.Main && d.InSync, false); if (Shape() != shape) Build(); Page.Wake();
    }
    static BarPart.Is Bar(BarIs b) { return b == BarIs.Mute ? BarPart.Is.Muted : b == BarIs.Off ? BarPart.Is.Off : b == BarIs.Wait ? BarPart.Is.Joining : b == BarIs.Out ? BarPart.Is.Out : BarPart.Is.Normal; }
    static string Label(Act a) { return a == Act.Start ? Words.Start : a == Act.Stop ? Words.Stop : a == Act.Again ? Words.Again : a == Act.Only ? Words.Only : a == Act.Pick ? Words.Pick : a == Act.Fine ? Words.Ok : ""; }

    // ---- 摆 ----

    /// 这一页上有哪些东西。变了才重摆，不然每次都重摆动画就断了
    string Shape() {
        if (at == At.Main && shownGuest != null)
            return "guest:" + Words.Tongue + ":" + guestDisc.Height(Page.Width / Page.Zoom - 2 * Osc.MarginSize);
        List<string> l = new List<string> { at.ToString(), device, Words.Tongue }; if (at == At.Main) l.Add(face == null || face.Main ? "main" : "blank" + face.Second + blank.Height(Page.Width / Page.Zoom - 2 * Osc.MarginSize)); if (at == At.Pc) foreach (Item i in now.Outputs) l.Add(i.Id + i.Name + i.On); if (at == At.Pod) { l.Add(face == null ? "" : face.PodName); foreach (TextPart x in new[] { offsetNote, roleNote }) l.Add(x.Height(Page.Width / Page.Zoom - 2 * Osc.MarginSize).ToString()); foreach (Item i in now.Pods) l.Add(i.Id + i.Name + i.On); }
        if (at == At.Scan) {
            l.Add(Web.Bound.ToString());
            l.Add(Thread.VolatileRead(ref networkVersion).ToString());
            l.Add((issuedCode && !Gate.KeyGood).ToString());
        }
        ReceiverShape(l);
        if (at == At.Settings || at == At.Devices || at == At.Device) { l.Add(Gate.Newcomers.ToString()); foreach (KeyValuePair<string, string> d in Gate.Allowed()) l.Add(d.Key); } return string.Join("\n", l.ToArray());
    }
    void Redo() { shape = ""; Apply(now); }

    void Build() {
        shape = Shape(); float y; List<object> l = new List<object>(); string name = ""; Part held = Page.Pressed;
        switch (at) {
            case At.Main:
                var recall = Recallable();
                if (shownGuest != null) {
                    object session = shownGuest;
                    var leave = new ButtonPart { Name = StopReceiving, Icon = OscIcons.Stop,
                        Click = delegate { StopGuest(session); } };
                    y = Page.Stack(Head + Osc.HeadSize + 14, guestDisc, Osc.SectionSize, leave);
                } else if (recall.Count > 0 && face != null && face.Main)
                    y = Page.Stack(Head + Osc.HeadSize + 14, disc, Osc.S16, both, Osc.S12, RecallButton(recall), Osc.SectionSize, song, Osc.SectionSize, go);
                else y = face == null || face.Main ? Page.Stack(Head + Osc.HeadSize + 14, disc, Osc.S16, both, Osc.SectionSize, song, Osc.SectionSize, go) : Page.Stack(Head + Osc.HeadSize + 8, blank, Osc.S12, both, Osc.S12, first, Osc.BarGapSize, second);
                Heads(Words.Here, global::Say.Name, Osc.MarginSize);
                var speakers = Page.Corner(MoreSpeakers, OscIcons.Speaker, false, Head, OpenSpeakers);
                speakers.At = new RectangleF(speakers.At.X - Osc.HitSize - 4, Head, speakers.At.Width, speakers.At.Height);
                First(speakers);
                First(Page.Corner(Words.Settings, OscIcons.Settings, false, Head, delegate { Go(At.Settings); }));
                End(y, held); return;
            case At.Pc:
                name = Words.Pc; mute.Name = Words.Mute; l.AddRange(new object[] { mute, 6, new TextPart(Words.MuteNote), Osc.SectionSize, new TextPart(Words.Which), 8 });
                foreach (Item i in now.Outputs) l.Add(Row(i, "output ")); if (now.Outputs.Count == 0) l.Add(new RowPart { Kind = RowPart.Is.Tell, Name = Words.Trouble("speaker_missing", "", "", "", false, false, "")[0] }); break;
            case At.Pod:
                name = face == null ? "" : face.PodName; l.AddRange(new object[] { new TextPart(Words.Which), 8 }); foreach (Item i in now.Pods) l.Add(Row(i, "pod ")); if (now.Pods.Count == 0) l.Add(new RowPart { Kind = RowPart.Is.Tell, Name = Words.NoPods });
                role.Words = Words.Roles; role.Name = Words.Role; offset.Name = Words.Align; offset.Unit = Words.Ms(0).Substring(1).Trim(); listen.Name = Words.Calibrate; auto.Name = Words.Auto;
                l.AddRange(new object[] { 8, search, Osc.SectionSize, new TextPart(Words.Role), 8, role, 6, roleNote, Osc.SectionSize, offset, 6, offsetNote, 10, listen, 6, auto }); break;
            case At.Settings:
                name = Words.Settings; delay.Words = Words.Delays; delay.Name = Words.Delay; int n = Gate.Allowed().Count;
                l.Add(new RowPart { Kind = RowPart.Is.Open, Icon = OscIcons.Sound, Name = Words.Pc, Click = delegate { Go(At.Pc); } });
                l.Add(new RowPart { Kind = RowPart.Is.Open, Icon = OscIcons.Speaker, Name = Words.W("HomePod · 后环绕与校准", "HomePod · Surround"), Click = delegate { Go(At.Pod); } });
                l.AddRange(new object[] { Osc.SectionSize, new TextPart(Words.Delay), 8, delay, Osc.SectionSize, ReceiverLink(), new RowPart { Kind = RowPart.Is.Open, Icon = OscIcons.Code, Name = Words.Remote, Click = delegate { Go(At.Scan); } }, new RowPart { Kind = RowPart.Is.Open, Icon = OscIcons.Phone, Name = Words.Devices + (n == 0 ? "" : "  " + n), Click = delegate { Go(At.Devices); } }, New(), 6, new TextPart(Words.AskNewNote), Osc.SectionSize, new RowPart { Kind = RowPart.Is.Open, Name = Words.Language, Note = Words.Languages[ChosenLanguage], Click = delegate { Go(At.Languages); } }, 24, new NamePart() }); break;
            case At.Languages:
                name = Words.Language;
                string[] labels = Words.Languages;
                int current = ChosenLanguage;
                for (int j = 0; j < labels.Length; ++j) {
                    int choice = j;
                    l.Add(new RowPart {
                        Name = labels[j], On1 = j == current, Enabled = j != current,
                        Click = delegate {
                            if (choice == ChosenLanguage) return;
                            Store.Set("lang", Words.Tongues[choice]); Speak();
                            Text = Words.App; if (!quiet) Signs(shownSync, true);
                            left[At.Settings] = Words.Language;
                            Go(At.Settings);
                        }
                    });
                }
                break;
            case At.Receivers: name = MoreSpeakers; PutReceivers(l); break;
            case At.Scan: name = Words.Remote; Scan(l); break;
            case At.Devices:
                name = Words.Devices; foreach (KeyValuePair<string, string> d in Gate.Allowed()) { string id = d.Key; l.Add(new RowPart { Kind = RowPart.Is.Open, Name = d.Value, Click = delegate { device = id; Go(At.Device); } }); } if (l.Count == 0) l.Add(new RowPart { Kind = RowPart.Is.Tell, Name = Words.NoDevices }); break;
            case At.Device:
                foreach (KeyValuePair<string, string> d in Gate.Allowed()) if (d.Key == device) name = d.Value; if (name == "") { Go(At.Devices); return; }
                l.Add(new ButtonPart { Kind = ButtonPart.Is.Quiet, Name = Words.Remove, Click = delegate { string id = device; Bg(delegate { Gate.Forget(id); Later(delegate { Go(At.Devices); }); }); } }); break;
        }
        y = Page.Stack(Head + Osc.HeadSize + 10, l.ToArray()); Heads(name, global::Say.Title, Osc.MarginSize + 28); First(Page.Corner(Words.GoBack, OscIcons.Back, true, Head, delegate { Go(Up); })); End(Math.Max(y, 300), held);
    }
    void Heads(string text, global::Say kind, float x) { float h = OscText.Line(kind); Page.Add(new PlainPart(text) { Kind = kind, Align = -1, At = new RectangleF(x, Head + (Osc.HeadSize - h) / 2, Page.Width / Page.Zoom - x - Osc.MarginSize - Osc.HitSize - (at == At.Main ? Osc.HitSize + 4 : 0), h) }); }
    /// 顶上的键按 Tab 先到，读屏也先读
    void First(Part p) { Page.Parts.Remove(p); Page.Parts.Insert(0, p); }
    /// 鼠标正按着的还在这一页上，就让它接着按；不在了，算松开，不然它一直以为自己还被按着
    void End(float y, Part held) { Page.Add(toast); if (held != null) { if (Page.Parts.Contains(held)) Page.Pressed = Page.Hot = held; else held.Up(new PointF(-1, -1), false); } High(y); }

    RowPart Row(Item i, string cmd) { string id = i.Id; RowPart r = new RowPart { Name = i.Name, On1 = i.On }; r.Click = delegate { foreach (Part p in Page.Parts) { RowPart o = p as RowPart; if (o != null && o.Kind == RowPart.Is.Choose) o.On1 = o == r; } Do(cmd + id); }; return r; }
    RowPart New() { RowPart r = new RowPart { Kind = RowPart.Is.Switch, Name = Words.AskNew, On1 = Gate.Newcomers }; r.Click = delegate { r.On1 = !r.On1; Gate.Newcomers = r.On1; shape = Shape(); }; return r; }

    // 只在地址或监听端口变化时重画扫码页。常规轮询不能每次都换码。
    int networkVersion;
    void AddressChanged(object sender, EventArgs args) { Interlocked.Increment(ref networkVersion); }
    Func<string> localUrl = Web.Near, tailUrl = Web.Tail;
    bool sampleRemote, issuedCode;

    /// 二维码里带一次性的钥匙，扫了就进，不用再点允许。离开这一页钥匙就作废
    void Scan(List<object> l) {
        if (!sampleRemote && !Web.Open) {
            Gate.DropKey();
            l.Add(new TextPart(string.Join("\n", Words.PortTaken)) { Kind = global::Say.Body });
            return;
        }
        string near = sampleRemote ? "http://192.168.1.5:8788" : localUrl(), tail = sampleRemote ? "" : tailUrl();
        if (near == "") {
            Gate.DropKey();
            l.Add(new TextPart(string.Join("\n", Words.NoNet)) { Kind = global::Say.Body });
            if (tail != "") l.AddRange(new object[] { 12, new PlainPart(Words.TypeNote("\n" + tail)) });
            return;
        }
        // 旧码过期或因断网撤销后，不延长它的有效期。地址可见，重新发码要本人点。
        if (issuedCode && !Gate.KeyGood) {
            l.Add(new TextPart(Words.CodeInactive) { Kind = global::Say.Body });
            l.Add(12);
            l.Add(new ButtonPart { Kind = ButtonPart.Is.Quiet, Name = Words.RefreshCode,
                Click = delegate { issuedCode = false; Redo(); } });
        } else {
            bool[,] m = Qr.Encode(near + "/#k=" + (sampleRemote ? "abcdefghijklmnop" : Gate.NewKey()));
            issuedCode = !sampleRemote;
            l.AddRange(new object[] { new DrawnPart(248, delegate(Graphics g, RectangleF r, float k) { Code(g, r, k, m); }) { Name = Words.Remote }, 14, new TextPart(string.Join("\n", Words.ScanNote)) { Align = 0 } });
        }
        l.AddRange(new object[] { 12, new PlainPart(Words.TypeNote("\n" + near + (tail == "" ? "" : "\n" + tail))) });
    }
    /// 二维码一律是浅底深点，深色里也一样，不然有的手机扫不出来
    static void Code(Graphics g, RectangleF r, float k, bool[,] m) {
        bool was = Osc.Dark; Osc.Dark = false; Color back = Osc.Card, ink = Osc.Ink; Osc.Dark = was; int n = m.GetLength(0); float side = Math.Min(r.Width, r.Height); int u = (int)(side / (n + 8)); float x0 = (float)Math.Round(r.X + (r.Width - n * u) / 2), y0 = (float)Math.Round(r.Y + (r.Height - n * u) / 2);
        using (System.Drawing.Drawing2D.GraphicsPath p = Part.Round(new RectangleF(x0 - 4 * u, y0 - 4 * u, (n + 8) * u, (n + 8) * u), Osc.CardRadius * k)) using (SolidBrush b = new SolidBrush(back)) g.FillPath(b, p);
        System.Drawing.Drawing2D.SmoothingMode sm = g.SmoothingMode; g.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.None; using (SolidBrush b = new SolidBrush(ink)) for (int y = 0; y < n; y++) for (int x = 0; x < n; x++) if (m[y, x]) g.FillRectangle(b, x0 + x * u, y0 + y * u, u, u); g.SmoothingMode = sm;
    }

    // ---- 开、关、放在哪儿 ----

    public bool ShowAtStart;
    protected override void SetVisibleCore(bool v) { if (!IsHandleCreated) { CreateHandle(); v = ShowAtStart; } if (v && !quiet) { placed = true; StartPosition = FormStartPosition.Manual; Bound(); } base.SetVisibleCore(v); } // 登录时只进托盘，不弹窗；从开始菜单点的就打开

    bool placed, fitted, fitting, mine = true; Point home, spot; // mine：还在我们放的地方。home：他自己挪到了哪儿。spot：上次我们放的地方
    protected override Rectangle Around { get { return mine ? Screen.PrimaryScreen.WorkingArea : base.Around; } }
    /// 没挪过就贴着托盘那个角，换页变高变矮都不离开它；挪过的左上角不动，底下伸出屏幕了才往上让，变矮了再回去
    protected override void Settled() {
        if (!placed || fitting || WindowState != FormWindowState.Normal) return; fitting = true; if (fitted && Location != spot) { mine = false; home = Location; } fitted = true;
        for (int i = 0; i < 2; i++) { // 第二遍：挪到缩放不一样的屏幕上，自己的大小会变
            Rectangle r = Around, all = Screen.PrimaryScreen.Bounds; int g = Gap, x = home.X, least = 80; if (x > r.Right - least || x + Width < r.Left + least) x = Math.Max(r.Left, Math.Min(x, r.Right - Width)); // 整个跑到屏幕外面去了（拔了一块屏）
            Location = mine ? new Point(r.Left > all.Left ? r.Left + g : r.Right - Width - g, r.Top > all.Top ? r.Top + g : Math.Max(r.Top, r.Bottom - Height - g)) : new Point(x, Math.Max(r.Top, Math.Min(home.Y, r.Bottom - Height))); // 任务栏在左边、上边的，托盘也在那边
        }
        spot = Location; fitting = false;
    }
    /// 先看一眼现在的样子再露面，免得闪一下旧的。最多等四分之一秒
    void Open() {
        if (!Visible) { Snap s = null; Bg(delegate { s = Remote.Box.Read(); }).Join(250); if (s != null) Apply(s, true); }
        Show(); if (WindowState == FormWindowState.Minimized) WindowState = FormWindowState.Normal; Activate();
    }
    /// 已经在跑的时候又点了一次图标：把窗口叫出来
    public void OpenOn(EventWaitHandle again) { Bg(delegate { while (again.WaitOne()) Later(Open); }); }
    protected override void OnFormClosing(FormClosingEventArgs e) {
        base.OnFormClosing(e); if (quitting || e.CloseReason != CloseReason.UserClosing) return; e.Cancel = true; Hide();
        if (Store.Get("trayed", "") == "") { Store.Set("trayed", 1); Tip(Words.Still, Words.StillNote, ToolTipIcon.None, Open); } // 头一次点叉：说清楚它去哪儿了
    }
    /// 到这一步才是真的要走了。关机时先问一圈（FormClosing），别的程序可能拦下来，那时还不能收
    protected override void OnFormClosed(FormClosedEventArgs e) {
        tray.Visible = false;
        if (!quiet) {
            NetworkChange.NetworkAddressChanged -= AddressChanged;
            Gate.DropKey();
            GuestPlayback.Leave();
            Work.Do(delegate { Sync.TurnOff(""); Thread.Sleep(200); }, 4000);
        }
        base.OnFormClosed(e);
    }

    // ---- 局域网里的设备第一次来 ----

    [DllImport("shell32.dll")] static extern int SHQueryUserNotificationState(out int state);
    /// 弹窗现在有没有人看得见：1 锁着、屏保；2、3、4 有东西占满屏幕、独占游戏、投影
    static string Away() { int s; try { if (SHQueryUserNotificationState(out s) != 0) return ""; } catch (EntryPointNotFoundException) { return ""; } return s == 1 ? "locked" : s >= 2 && s <= 4 ? "full_screen" : ""; }

    /// 点过允许的记住，以后不问。对方走了、点过了，窗自己收掉
    public void Ask(Visitor v) { Later(delegate { new AskForm(v).Show(); }); }

    /// 不抢键盘：正在打字的人按回车，按不到这里
    class AskForm : Pane {
        public readonly ButtonPart allow = new ButtonPart { Name = Words.Allow, Enabled = false }, deny = new ButtonPart { Name = Words.Deny, Kind = ButtonPart.Is.Quiet, Enabled = false }; readonly System.Windows.Forms.Timer clock = new System.Windows.Forms.Timer { Interval = 100 }; readonly Visitor v; readonly long born = Ms; long gone;
        protected override bool ShowWithoutActivation { get { return true; } }
        protected override CreateParams CreateParams { get { CreateParams p = base.CreateParams; p.ExStyle |= 8; return p; } } // 一直在最上面。用 TopMost 会抢焦点

        public AskForm(Visitor v) : base(Words.App, Osc.PanelSize) {
            this.v = v; MinimizeBox = false; try { Icon = System.Drawing.Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch (Exception) { }
            allow.Click = delegate { Gate.Reply(v, true); Close(); }; deny.Click = delegate { Gate.Reply(v, false); Close(); }; Lay(""); KeyDown += delegate(object o, KeyEventArgs e) { if (e.KeyCode == Keys.Escape && allow.Enabled) Close(); };
            clock.Tick += delegate { Tick(); }; clock.Start(); Shown += delegate { Bound(); Page.Look(deny); };
        }
        /// 刚弹出来的半秒里哪个都按不动：正在点别的，别误点到这里。对方走了说一声再收；它扫码进来了，直接收
        public void Tick() {
            if (gone == 0 && Gate.Over(v)) { if (v.End == "late" || v.End == "left") { gone = Ms; Lay(v.End); } else { Close(); return; } }
            if (gone != 0) { if (Ms - gone > (v.End == "late" ? 3 : 1) * Osc.HintWaitMs) Close(); } else if (!allow.Enabled && Ms - born > Osc.ArmWaitMs) { allow.Enabled = deny.Enabled = true; Page.Wake(); }
        }
        /// end：还在等是空的，late 等太久，left 对方走了
        public void Lay(string end) {
            List<object> l = new List<object> { new PlainPart(Short() + "\n" + Words.AskWhat(v.Sound)) { Kind = global::Say.Title }, 18, new CodePart(v.Code) { Old = end != "" }, 14, new PlainPart(string.Join("\n", end != "" ? Words.Gone(end == "late") : Words.AskNote) + (end != "" ? "" : "\n" + v.Ip)), 20 };
            if (end == "") l.Add(new Part[] { deny, allow }); else l.Add(new ButtonPart { Name = Words.Ok, Kind = ButtonPart.Is.Quiet, Click = Close }); High(Page.Stack(Osc.S24, l.ToArray()) + Osc.S24 - Osc.MarginSize);
        }
        /// 名字最多占两行，再长就省略，免得把按钮挤出屏幕
        string Short() { float w = Osc.PanelSize - 2 * Osc.MarginSize; string s = Words.Q(v.Name); for (int n = v.Name.Length; n > 1 && OscText.Lines(s, global::Say.Title, w).Length > 2; n--) s = Words.Q(v.Name.Substring(0, n - 1).TrimEnd() + "…"); return string.Join("\n", OscText.Lines(s, global::Say.Title, w)); }
        protected override void OnFormClosed(FormClosedEventArgs e) { clock.Dispose(); Gate.Reply(v, false); base.OnFormClosed(e); Dispose(); }
    }
}
