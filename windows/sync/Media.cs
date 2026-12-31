// 切歌、播放、暂停，和正在放什么。走 Windows 自己的媒体控件；播放器没接的，退回去按键盘上的媒体键。
using System;
using System.Runtime.InteropServices;
using System.Threading;
using Windows.Foundation;
using Windows.Media.Control;
using Session = Windows.Media.Control.GlobalSystemMediaTransportControlsSession;
using Status = Windows.Media.Control.GlobalSystemMediaTransportControlsSessionPlaybackStatus;

static class Media {
    [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    static GlobalSystemMediaTransportControlsSessionManager manager; static readonly object gate = new object();

    // 老编译器认不全 AsTask，自己等
    static T Wait<T>(IAsyncOperation<T> op) {
        for (int i = 0; op.Status == AsyncStatus.Started; i++) { if (i > 400) throw new TimeoutException(Words.W("播放器没反应", "The player does not answer")); Thread.Sleep(5); }
        return op.GetResults();
    }

    static Session Current() {
        if (manager == null) manager = Wait(GlobalSystemMediaTransportControlsSessionManager.RequestAsync());
        // 正在放的优先；一样在放时，音乐软件排在浏览器前面
        Session best = null; int top = -1;
        foreach (Session s in manager.GetSessions()) {
            string id = (s.SourceAppUserModelId ?? "").ToLowerInvariant(); int score = s.GetPlaybackInfo().PlaybackStatus == Status.Playing ? 2 : 0;
            foreach (string m in new[] { "cloudmusic", "1f8b0f94", "qqmusic", "spotify", "applemusic", "foobar" }) if (id.Contains(m)) { score++; break; }
            if (score > top) { top = score; best = s; }
        }
        return best ?? manager.GetCurrentSession();
    }

    /// 出错就把 manager 丢掉，下次重新要：播放器、系统服务重启过，旧的就一直报错
    static T Try<T>(Func<T> f) { lock (gate) try { return f(); } catch { manager = null; throw; } }

    public static Now Read() {
        return Try(delegate {
            Session s = Current(); if (s == null) return new Now { Playing = Endpoint.Sounding() };
            Now n = new Now { App = s.SourceAppUserModelId ?? "", Playing = s.GetPlaybackInfo().PlaybackStatus == Status.Playing };
            try { var p = Wait(s.TryGetMediaPropertiesAsync()); n.Title = p.Title ?? ""; n.Artist = p.Artist ?? ""; } catch { }
            return n;
        });
    }

    /// 远程桌面断开后先把这个登录接回本机屏幕（接回来就是锁着的），不然没有声卡，放了也没声音
    public static void Press(string what) { Desk.Attach(); Try(delegate { Send(what); return 0; }); }

    static void Send(string what) {
        Session s = null; try { s = Current(); } catch { manager = null; } bool ok = false;
        bool playing = s != null ? s.GetPlaybackInfo().PlaybackStatus == Status.Playing : Endpoint.Sounding();
        if ((what == "play" && playing) || (what == "pause" && !playing)) return;
        if (s != null) switch (what) {
            case "play": ok = Wait(s.TryPlayAsync()); break;
            case "pause": ok = Wait(s.TryPauseAsync()); break;
            case "toggle": ok = Wait(s.TryTogglePlayPauseAsync()); break;
            case "next": ok = Wait(s.TrySkipNextAsync()); break;
            case "prev": ok = Wait(s.TrySkipPreviousAsync()); break;
        }
        if (ok) return;
        byte vk = what == "next" ? (byte)0xB0 : what == "prev" ? (byte)0xB1 : (byte)0xB3; keybd_event(vk, 0, 0, UIntPtr.Zero); keybd_event(vk, 0, 2, UIntPtr.Zero);
    }
}
