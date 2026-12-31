// 只给测试和看样子用：把每一页画成图片；把每个按钮都按一遍，看命令发得对不对。不显示窗口、不出声、不碰设置。
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Threading;
using System.Windows.Forms;

partial class Window {
    // ---- 画成图片，看样子用 ----

    /// paint <目录> [放大几倍]：把每一页画成图片存下来，深浅色、中英文都画。不显示、不出声、不碰设置
    public static int Portraits(string dir, float zoom) {
        int cut = 0; Store.UseTestProfile(); Remote.Box = new FakeBox(); Directory.CreateDirectory(dir); Store.Set("trust.0123456789abcdef", "小林的手机"); Store.Set("trust.fedcba9876543210", "iPad 浏览器");
        foreach (bool dark in new[] { true, false }) foreach (bool zh in new[] { true, false }) {
            Words.Zh = OscText.Chinese = zh; string tail = (zh ? "" : "-en") + (dark ? "-dark" : "-light"); Window w = new Window(true) { sampleRemote = true }; w.Page.Zoom = zoom; w.Tall(200); Osc.Dark = dark; w.Build();
            Snap s = new Snap { Volume = 32, PodVolume = 58, Offset = 262, Media = new Now { Title = zh ? "两道波" : "Two Waves", Artist = zh ? "演示乐团" : "Demo Band", Playing = true } }; s.Outputs.Add(Box.Make("a", "扬声器 (USB DAC)", true)); s.Outputs.Add(Box.Make("b", "电视 (HDMI)", false)); s.Pods.Add(Box.Make("c", zh ? "客厅" : "Living Room", true)); s.Pods.Add(Box.Make("d", zh ? "卧室" : "Bedroom", false));
            Action<string, int> shot = delegate(string name, int ms) { w.Apply(s); for (int t = 0; t < ms; t += 16) { w.Page.Step(16); if (t % 320 == 0) w.Apply(s); } w.Save(Path.Combine(dir, name + tail + ".png")); foreach (Part p in w.Page.Parts) { string c = Cut(p); if (c != "") { cut++; Console.WriteLine("放不下 " + name + tail + "：" + c); } } };
            shot("1-off", 800); s.Phase = "connecting"; shot("2-connecting", 900); s.Phase = "on"; s.Err = 0.3; shot("3-on", 4500); s.Mute = true; shot("4-mute", 500); s.Mute = false; s.Source = zh ? "小林的手机" : "Lin\u2019s phone"; shot("5-phone", 500); s.Source = ""; s.Played = true;
            foreach (At p in new[] { At.Pc, At.Pod, At.Settings, At.Scan, At.Devices }) { w.Go(p); shot("6-" + p.ToString().ToLowerInvariant(), 500); } w.device = "0123456789abcdef"; w.Go(At.Device); shot("6-device", 300); w.Go(At.Main);
            s.Trouble = "homepod_lost"; s.Phase = "connecting"; shot("7-again", 900); s.Phase = "off"; shot("8-lost", 1600); foreach (string code in new[] { "homepod_refused", "no_capture", "speaker_missing", "speaker_lost", "signed_out", "late", "other" }) { s.Trouble = code; s.Message = zh ? "HomePod 没给声音端口" : "The HomePod gave no port for the sound"; shot("8-" + code, 900); } s.Trouble = s.Message = ""; w.Say(Words.W("正在放「小林的手机」的声音，先停掉它", "It is playing the sound of \u201CLin\u2019s phone\u201D, stop that first")); shot("8-said", 900); w.Say(""); w.sayUntil = 0; s.Pods.RemoveAt(0); s.Pod = zh ? "客厅" : "Living Room"; shot("9-spare", 900); s.Trouble = "homepod_missing"; shot("9-other", 900); s.Trouble = ""; s.Pod = ""; s.Pods.Clear(); shot("9-none", 900);
            s.Trouble = s.Message = s.Ended = ""; s.Err = 0.2;
            s.Pods.Add(Box.Make("c", "HomePod", true));
            w.readReceivers = SampleSpeakers; s.Phase = "on"; s.UseSpeaker = false;
            w.Go(At.Main); shot("11-pod-only", 300);
            s.UseSpeaker = true;
            var three = SampleSpeakers(); three.RemoveAt(1); three[0].On = true;
            w.readReceivers = delegate { return three; };
            s.Source = zh ? "手机" : "Phone";
            shot("13-mixer", 4200);
            s.Mute = true; shot("14-muted", 500); s.Mute = false;
            three[0].On = false; shot("15-removed", 500);
            three.Clear(); shot("16-offline", 700);
            three.Add(new Receivers.Entry { Id = "eeee1001", Name = "Mac", Volume = 30 }); shot("17-return", 700);
            s.Phase = "off"; s.Source = "";
            shot("18-ready", 800);
            Tap(w.receiverRows[three[0].Id].Home, 38);
            shot("19-staged", 800);
            s.Phase = "on";
            w.readReceivers = SampleSpeakers;
            w.Go(At.Receivers); shot("12-speakers", 300);
            Visitor v = new Visitor { Id = "0123456789abcdef", Name = zh ? "小林的手机" : "Lin\u2019s phone", Ip = "192.168.1.23", Code = "4821" }; AskForm a = new AskForm(v); a.Page.Zoom = zoom; a.Tall(200); Osc.Dark = dark; a.allow.Enabled = a.deny.Enabled = true; a.Lay(""); for (int i = 0; i < 40; i++) a.Page.Step(16); Save(a, Path.Combine(dir, "10-ask" + tail + ".png")); a.Lay("left"); for (int i = 0; i < 40; i++) a.Page.Step(16); Save(a, Path.Combine(dir, "10-gone" + tail + ".png")); a.Dispose(); w.Dispose();
        }
        Console.WriteLine(cut == 0 ? "字都放得下" : "有 " + cut + " 处放不下"); return cut == 0 ? 0 : 1;
    }
    /// 会被截成「…」的字，都放得下就是空的
    static string Cut(Part p) {
        float w = p.At.Width; Func<string, global::Say, float, string> fit = delegate(string t, global::Say role, float room) { return OscText.Width(t, role, 1) > room + 0.5f ? t : ""; };
        ButtonPart b = p as ButtonPart; if (b != null) return fit(b.Name, b.Small ? global::Say.Note : global::Say.Name, w - 20);
        RowPart r = p as RowPart; if (r != null) return fit(r.Name, global::Say.Name, w - 2 * Osc.CardPadSize - (r.Icon == null ? 0 : Osc.IconSize + 12) - (r.Kind == RowPart.Is.Switch ? 46 : 28));
        PickPart k = p as PickPart; if (k != null) foreach (string word in k.Words) if (fit(word, global::Say.Note, (w - 6) / k.Words.Length - 8) != "") return word;
        BarPart a = p as BarPart; if (a != null) return fit(a.Name, global::Say.Name, w - 2 * Osc.CardPadSize - (a.More == null ? 0 : 20) - (a.State == BarPart.Is.Joining || a.State == BarPart.Is.Out ? 0 : 44));
        TextPart x = p as TextPart; if (x != null) foreach (string line in OscText.Lines(x.Name, x.Kind, w)) if (fit(line, x.Kind, w) != "") return line; PlainPart q = p as PlainPart; if (q != null) foreach (string line in q.Name.Split('\n')) if (fit(line, q.Kind, w) != "") return line; return "";
    }
    void Save(string file) { Save(this, file); }
    static void Save(OscForm f, string file) { using (Bitmap b = new Bitmap(f.ClientSize.Width, f.ClientSize.Height, PixelFormat.Format24bppRgb)) { using (Graphics g = Graphics.FromImage(b)) f.Page.Draw(g); b.Save(file); } }

    static List<Receivers.Entry> SampleSpeakers() {
        return new List<Receivers.Entry> {
            new Receivers.Entry { Id = "abcd1001", Name = "Mac", Volume = 30 },
            new Receivers.Entry { Id = "dcba1001", Name = "Mac", Volume = 45 }
        };
    }

    static PointF AtVolume(BarPart b, int level) {
        RectangleF r = b.At;
        return new PointF(r.X + (level < 0 ? 20 : 42 + (r.Width - 42) * level / 100f), r.Y + r.Height / 2);
    }
    static void Tap(BarPart b, int level) { PointF p = AtVolume(b, level); b.Down(p); b.Up(p, true); }
    static void CheckSpeakers(Window w, FakeBox box, Action look, Action<string, bool> check, Func<string, Part> find) {
        Tap(w.pc, -1); look();
        check("播放前只选 HomePod", !w.pc.Selected && w.pod.Selected && w.pc.State == BarPart.Is.Off && box.Read().Phase == "off");
        Tap(w.pod, -1); look();
        check("全不选时没有音量联动", !w.pod.Selected && !w.pc.Selected && !w.both.CanLink(w.pc,w.pod));
        w.pc.Key(Keys.Space); look();
        check("单选电脑", !w.pod.Selected && w.pc.Selected && w.pc.Volume == 40);
        Tap(w.pod, -1); look();
        check("恢复两路", w.pod.Selected && w.pc.Selected && w.pod.Volume == 30);
        Tap(w.pc, 81); look();
        check("点击到位，保留两路音量差", w.pc.Volume == 81 && w.pod.Volume == 71 && w.at == At.Main);
        Tap(w.pc, 40); look();
        check("恢复原音量", w.pc.Volume == 40 && w.pod.Volume == 30);
        Tap(w.pod, 100); look();
        check("一条封顶不拦住另一条到达点击位置", w.pc.Volume == 100 && w.pod.Volume == 100);
        Tap(w.pod, 0); look();
        check("两条一起收到零，主机不自动开始播放", !w.pc.Selected && !w.pod.Selected && box.Read().Phase == "off");
        Tap(w.pc, 40); look();
        check("关闭状态点音量只恢复本路", w.pc.Selected && w.pc.Volume == 40 && !w.pod.Selected);
        Tap(w.pod, 30); look();
        check("恢复第二路不会带动第一路", w.pc.Volume == 40 && w.pod.Volume == 30);
        w.Go(At.Settings); find(Words.W("HomePod · 后环绕与校准", "HomePod · Surround")).Click();
        check("设置直达后环绕和校准", w.at == At.Pod && w.Page.Parts.Contains(w.role) && w.Page.Parts.Contains(w.listen));
        find(Words.GoBack).Click();
        check("后环绕返回设置", w.at == At.Settings);
        w.Go(At.Main);
        List<Receivers.Entry> sample = SampleSpeakers();
        List<string> edits = new List<string>();
        int active = w.now.Round;
        w.currentRound = delegate { return active; };
        w.readReceivers = delegate { return sample; };
        w.changeReceiver = delegate(string cmd) { edits.Add(cmd); return null; };
        look();
        BarPart preview = w.receiverRows[sample[0].Id].Home;
        Tap(preview, 51); look();
        check("播放前点第三路预选音量", preview.Live && preview.Selected && preview.Volume == 51);
        check("预选显示三台且不报正在播放", w.disc.Title == "已选 3 台音箱" && w.go.Name == "开始播放");
        check("预选不发主机命令", edits.Count == 0 && !sample[0].On && box.Read().Phase == "off");
        Tap(preview, -1); look();
        check("取消预选不启动", !preview.Selected && edits.Count == 0 && box.Read().Phase == "off");
        preview.Key(Keys.Space); look();
        check("键盘可预选", preview.Selected && !w.receiverRows[sample[1].Id].Home.Selected);
        w.Go(At.Settings); find(MoreSpeakers).Click();
        check("两处预选一致", w.receiverRows[sample[0].Id].Pick.Live && w.receiverRows[sample[0].Id].Pick.On1);
        w.receiverRows[sample[0].Id].Pick.Click(); look();
        check("详情页取消后没有发送试听", !preview.Selected && edits.Count == 0 && box.Read().Phase == "off");
        box.Pose("on", "", ""); look(); active = w.now.Round;
        ReceiverRow a = w.receiverRows[sample[0].Id], b = w.receiverRows[sample[1].Id];
        check("同名同尾号仍分得清", a.Pick.Name != b.Pick.Name && a.Pick.Live && b.Pick.Live);
        a.Pick.Click(); look();
        check("只勾选第一台", edits.Count == 1 && edits[0] == "receiver abcd1001 1");
        a.Level.Key(Keys.Right); b.Level.Key(Keys.Left); look();
        check("音量互不覆盖", edits.Contains("rvol abcd1001 32") && edits.Contains("rvol dcba1001 43"));
        int before = edits.Count;
        sample.RemoveAt(0); look(); a.Pick.Click(); look();
        check("断线的旧按钮不能改到同名音箱", edits.Count == before && w.receiverRows.Count == 1);
        active++; b.Pick.Click(); look();
        check("换声源后不执行上一轮的操作", edits.Count == before);
        find(Words.GoBack).Click(); check("额外音箱页返回原页", w.at == At.Settings);
        w.Go(At.Main);
        active = w.now.Round;
        sample[0].On = true;
        Action ready = delegate { look(); Snap s = box.Read(); s.Err = 0.1; w.Apply(s, true); };
        ready();
        BarPart third = w.receiverRows[sample[0].Id].Home;
        check("三路三片，无开关行", w.both.Bars.Length == 3 && w.Page.Disc.Count == 3 && third.Slice == 2 &&
            w.Page.Parts.Contains(third) && !w.Page.Parts.Exists(delegate(Part p) { return p is RowPart; }));
        edits.Clear();
        Tap(third, 55); ready();
        check("点第三路三台同调", w.pc.Volume == 50 && w.pod.Volume == 40 && edits.Contains("rvol dcba1001 55"));
        find(Words.Link).Click(); ready();
        Tap(third, 74); ready();
        check("解开后只调附加音箱", !w.both.Linked && w.pc.Volume == 50 && w.pod.Volume == 40 && edits.Contains("rvol dcba1001 74"));
        find(Words.Link).Click(); ready();
        Tap(w.pod, -1); ready();
        check("链条不影响单独关闭", !w.pod.Selected && w.pc.Selected && third.Selected && w.both.CanLink(w.pc,w.pod));
        third.Down(AtVolume(third, 45)); third.Drag(AtVolume(third, 0)); third.Drag(AtVolume(third, 35)); third.Up(AtVolume(third, 35), true); ready();
        check("拖动经过零不拆路，跳过关闭项", !w.pod.Selected && w.pc.Volume == 40 && edits.Contains("rvol dcba1001 35") && !edits.Contains("receiver dcba1001 0"));
        Tap(third, -1); ready();
        check("附加喇叭单独关", edits.Contains("receiver dcba1001 0") && w.pc.Selected);
        int prior = edits.Count;
        third.Down(AtVolume(third, 33));
        sample[0] = new Receivers.Entry { Id = "bbbb1001", Name = "Mac", Volume = 25 };
        ready(); third.Up(AtVolume(third, 83), true); third.ToggleOutput(); ready();
        check("同名重连换行，旧手势不动任何音箱", edits.Count == prior && !w.Page.Parts.Contains(third) && w.Page.Disc.Count == 3 && !w.both.Bars[2].Selected && w.pc.Volume == 40);
        Tap(w.pod, -1); ready();
        box.PodVolume(30);
        w.currentRound = delegate { return w.now.Round; };
        sample.Clear(); box.Pose("off", "", ""); look();
        w.sayUntil = 0;
        check("断开后圆盘和音量同步收回", w.Page.Disc.Count == 2 && w.both.Bars.Length == 2);
        w.Go(At.Settings); find(MoreSpeakers).Click(); find(Words.GoBack).Click();
        check("没有音箱时仍可从设置查看加入方法", w.at == At.Settings);
        w.Go(At.Main);
    }

    // ---- 按一遍 ----

    /// hands：对着假主机，把窗口里能按的都按一遍
    public static int Hands() {
        Store.UseTestProfile(); Words.Zh = OscText.Chinese = true; int bad = 0, n = 0; List<string> log = new List<string>(); FakeBox box = new FakeBox { Log = delegate(string s) { lock (log) log.Add(s.Replace("命令 ", "")); } }; Remote.Box = box; Store.Set("trust.0123456789abcdef", "小林的手机"); Window w = new Window(true);
        Action look = delegate { Thread.Sleep(30); Work.Do(delegate { }, 3000); Thread.Sleep(10); Work.Do(delegate { }, 3000); w.holdBars = w.holdOffset = w.holdPick = 0; for (int i = 0; i < 40; i++) w.Page.Step(16); w.Apply(box.Read()); };
        Action<string, bool> check = delegate(string what, bool ok) { n++; if (!ok) { bad++; string l; lock (log) l = string.Join(" ", log.ToArray()); Console.WriteLine("错 " + what + "（发过：" + l + "）"); } };
        Func<string, bool> sent = delegate(string c) { look(); lock (log) return log.Count > 0 && log[log.Count - 1] == c; };
        Func<string, Part> find = delegate(string name) { foreach (Part p in w.Page.Parts) if (p.Name == name && p.CanFocus) return p; throw new Exception("这一页上没有「" + name + "」"); };
        // 必须在手动 Tall、Build 或切页之前检查。预览会重新排版，无法覆盖首次启动。
        Func<Pane, Part, bool> inside = delegate(Pane pane, Part p) {
            RectangleF r = p.At;
            return r.Width > 0 && r.Height > 0 && r.Left >= 0 && r.Top >= 0
                && r.Right * pane.Page.Zoom <= pane.Page.Width + 1
                && r.Bottom * pane.Page.Zoom <= pane.Page.Height + 1;
        };
        check("首次打开能看到音箱和播放按钮", inside(w, w.pc) && inside(w, w.pod) && inside(w, w.go));
        check("首次打开能点击设置", inside(w, find(Words.Settings)));
        using (AskForm prompt = new AskForm(new Visitor { Name = "Test", Code = "0000" })) {
            check("首次授权按钮都在窗口内", inside(prompt, prompt.allow) && inside(prompt, prompt.deny));
        }
        look(); CheckSpeakers(w, box, look, check, find);
        look(); check("关着", w.disc.Title == "关着" && w.go.Name == "一起响" && w.pc.Volume == 40 && w.pod.Volume == 30 && w.song.Song == "Night \"Drive\""); w.pc.Key(Keys.PageDown); look(); lock (log) check("锁在一起：按一条，两条都减 10", log.Contains("speaker 30") && log.Contains("podvol 20") && w.pc.Volume == 30 && w.pod.Volume == 20 && w.both.Linked);
        find("音量一起调").Click(); check("松开锁链：主机记着，圆盘旁边说一声", sent("link 0") && !w.both.Linked && w.disc.Second == "各调各的"); Thread.Sleep(450); w.pc.Key(Keys.PageDown); check("松开以后音量减一大格，另一条不动", sent("speaker 20") && w.pod.Volume == 20); Thread.Sleep(450); for (int i = 0; i < 12; i++) w.pc.Key(Keys.Right); check("一口气往上加，先停在 40", sent("speaker 40") && w.pc.Volume == 40); Thread.Sleep(450); w.pc.Key(Keys.Right); check("歇一下再加就过得去", sent("speaker 42")); w.pod.Key(Keys.PageUp); check("另一个音箱，关着也能先调好", sent("podvol 30") && w.pod.Volume == 30);
        w.song.Skip.Click(); check("下一首", sent("next") && w.song.Song == "海边\\的风"); w.song.Back.Click(); check("上一首", sent("prev")); w.song.Play.Click(); check("播放", sent("play") && w.song.Playing); w.song.Play.Click(); check("暂停", sent("pause") && !w.song.Playing);
        w.go.Click(); check("按了马上变成正在对齐，按钮变成停下，带方块", w.go.Name == "停下" && w.go.Icon == OscIcons.Stop && w.go.Kind == ButtonPart.Is.Main && w.disc.Title == "正在对齐"); w.go.Click(); check("手快点了两下，不会又停掉", sent("on") && w.go.Name == "停下"); Thread.Sleep(2600); for (int i = 0; i < 400; i++) { w.Page.Step(16); if (i % 20 == 0) w.Apply(box.Read()); } check("量到误差才说齐了", w.disc.Title == "两个音箱，齐了" && w.disc.Second.StartsWith("差 0.") && w.Page.Disc.InSync);
        w.pc.More(); find("静音").Click(); check("静音", sent("mute 1")); find("电视 (HDMI)").Click(); check("换电脑的音箱", sent("output out-2")); find("返回").Click(); check("回到主界面，条上是静音", w.at == At.Main && w.pc.State == BarPart.Is.Muted); w.pc.More(); find("静音").Click(); check("解开静音", sent("mute 0")); w.Go(At.Main);
        w.pod.More(); check("详情页的名字是音箱名", w.face.PodName == "Living Room"); find("卧室").Click(); check("换另一个音箱", sent("pod pod-2")); w.role.Key(Keys.Right); check("放在身后：下面那句跟着换", sent("rear 1") && w.roleNote.Name.StartsWith("适合摆在你背后")); w.offset.Key(Keys.Right); check("早晚加一毫秒", sent("offset 251") && w.offset.Volume == 1); w.auto.Click(); check("回到自动", sent("offset 250") && !w.auto.Enabled); w.listen.Click(); check("自己对齐", sent("calibrate") && !w.listen.Enabled); find("再找一次").Click(); check("再找一次：找的时候按不动", !w.search.Enabled); check("发了 scan", sent("scan")); w.Go(At.Main);
        w.Go(At.Settings); w.delay.Key(Keys.Right); check("延迟选长", sent("latency 66150")); find("有新设备来时问我").Click(); check("不问新设备", !Gate.Newcomers); find("有新设备来时问我").Click(); check("又问", Gate.Newcomers); find(Words.Language).Click(); find("English").Click(); check("换成英文：这一页马上变，记住了", Store.Get("lang", "") == "en" && w.Text == "ZoscSync" && w.delay.Words[0] == "Short" && find("Ask me about new devices") != null); w.Go(At.Main); check("主界面也是英文", w.go.Name == "Stop" || w.go.Name == "Play together"); w.Go(At.Settings); find(Words.Language).Click(); check("当前语言不能重复选", !find("English").Enabled); find("简体中文").Click(); check("换回中文", Words.Zh && w.Text == "同响" && w.ChosenLanguage == 1); find("用手机遥控").Click(); check("二维码那一页", w.at == At.Scan); w.Go(At.Settings); find("允许过的设备  1").Click(); find("小林的手机").Click(); check("点进一台设备", w.at == At.Device); find("不再允许").Click(); Thread.Sleep(300); check("拿掉了", Gate.Allowed().Count == 0); w.Go(At.Main);
        box.Pose("off", "homepod_lost", "连不上"); look(); check("放弃了：整屏说清楚", !w.face.Main && w.blank.Title == "「卧室」没有回来" && w.first.Name == "再试一次" && w.second.Name == "先只用电脑音箱"); lock (log) log.Clear(); w.first.Click(); look(); lock (log) check("再试一次：声源不变", string.Join(" ", log.ToArray()) == "again"); box.Pose("off", "speaker_lost", "x"); look(); w.first.Click(); check("音箱没了：去换一个", w.at == At.Pc); w.Go(At.Main); w.second.Click(); check("或者再试", sent("again")); box.Pose("off", "", ""); look();
        box.Pod("不在的"); look(); check("选的那个不在、有别的：写别的名字，只剩一圈线", w.pod.State == BarPart.Is.Out && w.pod.Name == "Living Room"); w.pod.Click(); check("点一下就用它", sent("pod pod-1") && w.at == At.Main); look();
        w.Do("speaker 999"); look(); check("没做成的话在小字里说", w.disc.Second == "音量是 0 到 100"); Words.Zh = OscText.Chinese = false; w.Do("speaker 999"); look(); check("英文窗口里不冒中文", w.disc.Second == "Volume goes from 0 to 100"); Words.Zh = OscText.Chinese = true;
        Func<string, Visitor> come = delegate(string id) { return new Visitor { Id = id, Name = "新手机", Ip = "192.168.1.9", Code = "1234", Born = Clock.Nanos() / 1000000000, Seen = Clock.Nanos() / 1000000000 }; };
        Visitor v = come("abcdefabcdefabcd"); AskForm a = new AskForm(v); a.Tick(); check("刚弹出来哪个都按不动", !a.allow.Live && !a.deny.Live); Thread.Sleep(Osc.ArmWaitMs + 50); a.Tick(); check("过半秒才按得动", a.allow.Live && a.deny.Live); a.Page.Look(a.deny); typeof(Control).GetMethod("OnKeyDown", System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Instance).Invoke(a.Page, new object[] { new KeyEventArgs(Keys.Enter) }); check("一上来按回车是不允许", v.Answer == -1 && Gate.Allowed().Count == 0);
        v = come("fedcbafedcbafedc"); a = new AskForm(v); a.allow.Enabled = true; a.allow.Click(); check("点了允许才进来", v.Answer == 1 && Gate.Allowed().Count == 1);
        Console.WriteLine("对 " + (n - bad) + " 条，错 " + bad + " 条"); return bad == 0 ? 0 : 1;
    }
}
