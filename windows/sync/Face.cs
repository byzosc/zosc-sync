// 主界面现在该是什么样：只算，不画，所以好测。跟网页 remote.html 里的 look() 一个意思。
using System;
using System.Globalization;

/// 按钮按下去做什么
enum Act { None, Start, Stop, Again, Only, Pick, Fine }
/// 一条音箱条的样子，见 design/parts.md
enum BarIs { Rest, Sync, Mute, Off, Wait, Out }

/// 光看主机的状态不知道、要窗口记着的事
class Told {
    public bool Locked, Done;                          // 圆盘已经在合或者合上了；真合上了（颜色、标题、音箱条要跟它同一帧变）
    public double Bad, Loose, Hush, Last = double.NaN; // 多少秒了：这次放不下去；没量到误差或者偏过半毫秒；没有声音进来。Last：上一次量到的误差
    long bad = -1, loose = -1, hush = -1;
    static double Go(ref long t, bool on, long now) { if (!on) { t = -1; return 0; } if (t < 0) t = now; return (now - t) / 1000.0; }
    /// 每次拿到状态都看一眼。now：毫秒
    public void See(Snap s, long now) {
        double e = Math.Abs(s.Err); if (!double.IsNaN(e)) Last = e; else if (s.Phase == "off") Last = double.NaN;
        Bad = Go(ref bad, s.Trouble != "", now); Loose = Go(ref loose, s.Phase != "off" && s.Trouble == "" && !(e < Osc.SlipLockedMs), now); Hush = Go(ref hush, s.Phase == "on" && s.Level < 0.0005, now);
    }
}

class Face {
    public bool Main = true; // false = 整屏只说一件事（找不到、掉线了）
    public SyncDisc.Is Disc = SyncDisc.Is.Off; public string Title = ""; public string[] Note = new string[0]; public bool Quiet; // Quiet：两片都静着音，不上色
    public Act Go = Act.Start, First = Act.None, Second = Act.None;
    public BarIs Pc = BarIs.Rest, Pod = BarIs.Rest; public string PodName = "", PodNote = "", Song = "", Artist = ""; public bool Playing;
    public bool PickPod; // 「换一个音箱」换的是 HomePod，不是电脑的
    public Item Spare;   // 选的那个不在，但找到了别的：点一下那条就用它

    public static Face Of(Snap s, Told t, int extra = 0) {
        Face f = new Face(); Item pod = s.Pods.Find(delegate(Item i) { return i.On; }); f.Spare = pod == null && s.Pods.Count > 0 ? s.Pods[0] : null; f.PodName = pod != null ? pod.Name : f.Spare != null ? f.Spare.Name : Words.NoPods; string[] from = s.Source == "" ? new string[0] : new[] { Words.From(s.Source) };
        Now m = s.Media ?? new Now(); f.Song = m.Title != "" ? m.Title : m.Playing ? Words.Playing : Words.NoSong; f.Artist = m.Artist; f.Playing = m.Playing;
        string who = pod == null ? s.Pod : pod.Name, slow = t.Loose * 1000 > Osc.SlowWaitMs ? Words.Slow : Words.Soon; bool on = s.Phase == "on", trying = s.Trouble != "" && s.Phase == "connecting", sync = false;

        if (s.Trouble != "" && (s.Phase == "off" || t.Bad * 1000 > Osc.LostWaitMs || s.Trouble == "signed_out")) { // 自己接了十秒还没好，或者不接了，或者等也没用：整屏说清楚
            string[] w = Words.Trouble(s.Trouble, who, s.Source, s.Ended, trying, s.Played, s.Message, s.UseSpeaker); f.Main = false; f.Disc = SyncDisc.Is.Fault; f.Title = w[0]; f.Note = new string[w.Length - 1]; Array.Copy(w, 1, f.Note, 0, f.Note.Length);
            // 再试的时候声源不变。一个音箱都没有，就没有「先只用电脑音箱」这回事，只能停下。手机的声音已经跟着停了的，这边再试放的是电脑自己的，不是它的：只能知道了
            bool speaker = s.Trouble.StartsWith("speaker", StringComparison.Ordinal), other = speaker ? s.Outputs.Count > 0 : s.Trouble.StartsWith("homepod", StringComparison.Ordinal) && f.Spare != null; f.PickPod = !speaker;
            if (s.Ended != "") { f.First = other ? Act.Pick : Act.Fine; f.Second = other ? Act.Fine : Act.None; }
            else { f.First = other ? Act.Pick : Act.Again; f.Second = s.Source != "" || (speaker && !other) ? Act.Stop : speaker ? Act.Again : Act.Only; }
        } else if (trying && s.Played) { f.Disc = SyncDisc.Is.Drift; f.Title = Words.Back; f.Note = s.Trouble.StartsWith("homepod", StringComparison.Ordinal) ? new[] { Words.NoAnswer(who) } : from; f.Go = Act.Stop; }
        else if (trying && s.Trouble == "homepod_missing") { f.Disc = SyncDisc.Is.Seek; f.Title = Words.Seek(who); f.Note = new[] { Words.SeekNote }; f.Go = Act.Stop; } // 打开以后还没响过：不能说「断了」
        else if (trying) { f.Disc = SyncDisc.Is.Drift; f.Title = s.Trouble == "homepod_lost" ? Words.NoAnswer(who) : Words.Trying; f.Note = new[] { Words.Slow }; f.Go = Act.Stop; }
        else if (s.Phase == "connecting") { f.Disc = SyncDisc.Is.Drift; f.Title = Words.Drift; f.Note = from.Length > 0 ? new[] { from[0], slow } : new[] { slow }; f.Go = Act.Stop; }
        else if (on) {
            // 量到了误差、小于半毫秒才算齐；齐了以后偶尔跳一下不算，连着三秒都偏着才说没齐
            double e = Math.Abs(s.Err); bool ok = e < Osc.SlipLockedMs || t.Locked && t.Loose * 1000 < Osc.SlipLooseFor; f.Disc = ok ? SyncDisc.Is.Lock : SyncDisc.Is.Drift; f.Go = Act.Stop; sync = ok && t.Done; f.Quiet = s.Mute; f.Title = !sync ? Words.Drift : s.Mute ? Words.Hushed : Words.On;
            if (double.IsNaN(e)) e = t.Last; string gap = double.IsNaN(e) ? "" : (extra > 0 ? Words.W("主音箱 ", "Main pair ") : "") + Words.Apart(e.ToString("0.0", CultureInfo.InvariantCulture)), last = !sync ? slow : s.Mute ? Words.HushedNote : t.Hush * 1000 > Osc.LostWaitMs / 2 ? Words.Silent : gap; f.Note = from.Length > 0 ? new[] { from[0], last } : new[] { last };
        } else { f.Title = Words.Off; f.Note = new[] { Words.OffNote }; }

        bool joining = s.Phase != "off" && !sync && !trying;
        f.Pc = s.Volume < 0 ? BarIs.Off : s.Mute ? BarIs.Mute : sync ? BarIs.Sync : BarIs.Rest;
        f.Pod = pod == null ? BarIs.Out : trying ? BarIs.Off : s.Mute && s.Phase != "off" ? BarIs.Mute : joining ? BarIs.Wait : sync ? BarIs.Sync : BarIs.Rest; f.PodNote = f.Pod == BarIs.Wait ? Words.Drift + "…" : "";
        if (!s.UseSpeaker || !s.UsePod) {
            bool none = !s.UseSpeaker && !s.UsePod && extra == 0;
            string chosen = extra > 0 ? Words.W("已选音箱", "Speakers selected")
                : s.UseSpeaker ? Words.W("只用电脑音箱", "Computer only")
                : s.UsePod ? Words.W("只用 HomePod", "HomePod only")
                : Words.W("未选择音箱", "No speakers selected");
            if (s.Trouble == "") {
                bool connecting = s.Phase == "connecting";
                f.Disc = connecting ? SyncDisc.Is.Drift : SyncDisc.Is.Off;
                f.Quiet = on && (none || s.Mute);
                f.Title = connecting ? Words.W("正在连接", "Connecting") : !on ? Words.Off : s.Mute && !none ? Words.Hushed : chosen;
                f.Note = none ? new[] { Words.W("点按音箱即可开启", "Tap a speaker to enable it") } : !on || s.Mute ? new[] { chosen } : from;
                if (s.UsePod && on && pod != null) { f.Pod = s.Mute ? BarIs.Mute : BarIs.Rest; f.PodNote = ""; }
                if (s.UseSpeaker && f.Pc == BarIs.Sync) f.Pc = BarIs.Rest;
            } else if (!s.UseSpeaker && f.Second == Act.Only) f.Second = Act.Stop;
            if (!s.UseSpeaker) f.Pc = BarIs.Off;
            if (!s.UsePod) { f.Pod = BarIs.Off; f.PodNote = Words.W("未选中", "Not selected"); }
        }
        return f;
    }
}
