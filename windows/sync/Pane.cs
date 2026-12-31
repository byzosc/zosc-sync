// 两个窗口共用的底子：跟着所在的那块屏幕放大缩小；屏幕矮、装不下就能滚；没办成的事在底下冒一句。部件本身在 design/。
using System;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Windows.Forms;

/// 照原样一行一行写：地址、网址、别人起的名字。TextPart 会把里面的数字当成毫秒排开。一行放不下的，末尾省略
class PlainPart : Part {
    public Say Kind = Say.Note; public int Align; public PlainPart(string s) { Name = s; }
    public override float Height(float w) { return Name.Split('\n').Length * OscText.Line(Kind); }
    public override void Paint(Graphics g, float k) { RectangleF r = Px(k); float h = OscText.Line(Kind) * k, y = r.Y; foreach (string s in Name.Split('\n')) { OscText.Draw(g, s, Kind, k, Kind == Say.Note || Kind == Say.Body ? Osc.InkSoft : Osc.Ink, new RectangleF(r.X, y, r.Width, h), Align); y += h; } }
}

/// 弹窗里的四位号码。Old：对方已经不等了
class CodePart : Part {
    public bool Old; public CodePart(string s) { Name = s; }
    public override float Height(float w) { return OscText.Line(Say.Code); }
    public override void Paint(Graphics g, float k) { OscText.Draw(g, Name, Say.Code, k, Old ? Osc.InkSoft : Osc.Ink, Px(k), 0); }
}

/// 底下冒出来的一句话。盖在别的上面，点得穿。Name 空了就收
class ToastPart : Part {
    string now = ""; readonly Glide shown = new Glide(0);
    public override float Height(float w) { return OscText.Lines(now, Say.Body, w - 2 * Osc.CardPadSize).Length * OscText.Line(Say.Body) + 2 * Osc.S12; }
    public override bool Hit(PointF p) { return false; }
    public override bool Step(double ms) { bool on = Name != ""; if (on) now = Name; shown.Go(on ? 1 : 0, on ? Osc.MoveMs : Osc.LeaveMs, on ? (Func<double, double>)Osc.Enter : Osc.Exit); return shown.Step(ms); }
    public override void Paint(Graphics g, float k) {
        if (shown.At <= 0 || now == "") return; Func<Color, Color> a = delegate(Color c) { return Color.FromArgb((int)(255 * shown.At), c); }; float h = Height(At.Width), up = On.Still ? 0 : (float)(1 - shown.At) * Osc.FeelWordShift; RectangleF r = new RectangleF((float)Math.Round(At.X * k), (float)Math.Round((At.Bottom - h + up) * k), (float)Math.Round(At.Width * k), (float)Math.Round(h * k));
        using (System.Drawing.Drawing2D.GraphicsPath p = Round(r, Osc.BarRadius * k)) using (SolidBrush b = new SolidBrush(a(Osc.Card))) using (Pen n = new Pen(a(Osc.Line), Osc.HairStroke * k)) { g.FillPath(b, p); g.DrawPath(n, p); }
        float y = r.Y + Osc.S12 * k, line = OscText.Line(Say.Body) * k; foreach (string s in OscText.Lines(now, Say.Body, At.Width - 2 * Osc.CardPadSize)) { OscText.Draw(g, s, Say.Body, k, a(Osc.Ink), new RectangleF(r.X, y, r.Width, line), 0); y += line; }
    }
}

class Pane : OscForm {
    [DllImport("user32.dll")] static extern int GetDpiForWindow(IntPtr w);
    [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr how);
    [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
    [StructLayout(LayoutKind.Sequential)] struct Box4 { public int Left, Top, Right, Bottom; }
    /// 开第一个窗口之前调一次：每块屏幕按自己的缩放画，拖过去不糊（-4 = Per-Monitor V2，Windows 10 1703 起）
    public static void Sharp() { try { if (SetProcessDpiAwarenessContext(new IntPtr(-4))) return; } catch (EntryPointNotFoundException) { } SetProcessDPIAware(); }

    readonly float across; float need = 200; int top; bool bounded; readonly Control thumb = new Control { Visible = false, TabStop = false };
    protected readonly ToastPart toast = new ToastPart();

    public Pane(string title, float width) : base(title, width) {
        across = width;
        Page.Dock = DockStyle.None;
        // 取消填充会还原控件停靠前的尺寸，首次构造时宽度为零。主窗口和授权窗都在显示前按这个宽度排版。
        Page.Size = ClientSize;
        Controls.Add(thumb); thumb.BringToFront(); KeyPreview = true; KeyUp += delegate { Reveal(); };
    }

    // ---- 多高：里面多高就多高，屏幕放不下就开到放得下为止，里面能滚 ----

    /// 里面的东西到 bottom 为止（96 dpi 的像素）。留出下边
    protected void High(float bottom) {
        need = bottom; float k = Page.Zoom; int w = (int)Math.Round(across * k), all = (int)Math.Round((bottom + Osc.MarginSize) * k), h = bounded ? Math.Min(all, Math.Max(Around.Height - (Height - ClientSize.Height) - 2 * Gap, (int)(120 * k))) : all;
        if (ClientSize != new Size(w, h)) ClientSize = new Size(w, h); if (Page.Size != new Size(w, all)) Page.Size = new Size(w, all); Roll(0);
        toast.At = new RectangleF(Osc.MarginSize, 0, across - 2 * Osc.MarginSize, (h + top) / k - Osc.S12); Settled();
    }
    /// 高度变了以后
    protected virtual void Settled() { }
    /// 从现在起高度不能超过屏幕
    protected void Bound() { bounded = true; High(need); }
    protected virtual Rectangle Around { get { return Screen.FromControl(this).WorkingArea; } }
    protected int Gap { get { return (int)Math.Round(Osc.S12 * Page.Zoom); } }

    void Roll(int by) {
        int most = Math.Max(0, Page.Height - ClientSize.Height), was = top; top = Math.Max(0, Math.Min(most, top + by)); if (Page.Location != new Point(0, -top)) Page.Location = new Point(0, -top); if (top != was) toast.At = new RectangleF(toast.At.X, 0, toast.At.Width, (ClientSize.Height + top) / Page.Zoom - Osc.S12);
        thumb.Visible = most > 0; if (most == 0) return; int wide = (int)Math.Round(3 * Page.Zoom), h = ClientSize.Height, tall = Math.Max(24, h * h / Page.Height); thumb.BackColor = Osc.InkFaint; thumb.SetBounds(ClientSize.Width - 2 * wide, (h - tall) * top / most, wide, tall);
    }
    /// 换页：从头看起
    protected void Rewind() { top = 0; }
    // 音箱条上面滚的是音量，别处滚的是这一页
    protected override void OnMouseWheel(MouseEventArgs e) { if (!(Page.Hot is BarPart)) Roll(-e.Delta * (int)(40 * Page.Zoom) / 120); base.OnMouseWheel(e); }
    /// 用键盘走到看不见的地方：滚过去
    void Reveal() {
        if (Page.Height <= ClientSize.Height) return; AccessibleObject f = Page.AccessibilityObject.GetFocused(); if (f == null) return; Rectangle r = RectangleToClient(f.Bounds); int air = Gap; if (r.Height > ClientSize.Height) return;
        if (r.Bottom + air > ClientSize.Height) Roll(r.Bottom + air - ClientSize.Height); else if (r.Top - air < 0) Roll(r.Top - air);
    }

    // ---- 多大：跟着所在的那块屏幕 ----

    void Rescale() { int d = 0; try { d = GetDpiForWindow(Handle); } catch (EntryPointNotFoundException) { } if (d <= 0 || d / 96f == Page.Zoom) return; Page.Zoom = d / 96f; High(need); if (StartPosition == FormStartPosition.CenterScreen) CenterToScreen(); }
    protected override void OnHandleCreated(EventArgs e) { base.OnHandleCreated(e); Rescale(); }
    protected override void WndProc(ref Message m) {
        base.WndProc(ref m); if (m.Msg != 0x02E0) return; // WM_DPICHANGED：上面已经换了倍数，这里照系统给的地方放，鼠标还捏在标题栏上
        Box4 r = (Box4)Marshal.PtrToStructure(m.LParam, typeof(Box4)); High(need); Location = new Point(r.Left, r.Top);
    }
}
