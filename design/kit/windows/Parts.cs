// Everything the Windows app shows, drawn here once. What each part has to look like is in design/parts.md, the numbers are in OscTokens.cs.
// C# 5 and WinForms, no images, no libraries. Lengths are in pixels at 96 dpi; a surface multiplies them with its Zoom.
//
//   OscForm f = new OscForm("ZoscSync", 340); f.Page.Disc = new SyncDisc(2, OscForm.Still);
//   BarPart a = new BarPart { Name = "电脑音箱", Volume = 32, Slice = 0, Limit = Osc.FeelLimit, Moved = v => ... }, b = new BarPart { Name = "客厅", Volume = 58, Slice = 1, Moved = v => ... };
//   f.Tall(f.Page.Stack(0, new DiscPart(), 12, new BarsPart(a, b) { Linked = true }, 8, new ButtonPart { Name = "一起响", Click = ... }));
//
// A part changes when its fields change: set them and call Page.Wake(). Colors, words and volumes find their way by themselves.
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Drawing.Text;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;

enum Say { Title, Name, Body, Note, Readout, Code, Small }

/// Letters: which font, how big, and how to put them on the screen. A line is cut into pieces: what Osc Sans has is set in it, Chinese in YaHei, everything else in Segoe, all on one baseline
static class OscText {
    /// The language of the interface. Set it once, before the first window. It only changes how big small letters are; which font a letter gets depends on the letter
    public static bool Chinese { get { return !Osc.Latin; } set { Osc.Latin = !value; } }
    static readonly Dictionary<string, Font> made = new Dictionary<string, Font>(); static readonly Graphics ruler = Graphics.FromImage(new Bitmap(1, 1));
    // Always GDI+: it can also draw into a picture, which is how a bar moves by less than a pixel, and TextRenderer cannot
    static readonly StringFormat Tight = Make(); static StringFormat Make() { StringFormat f = new StringFormat(StringFormat.GenericTypographic); f.FormatFlags = StringFormatFlags.MeasureTrailingSpaces | StringFormatFlags.NoWrap | StringFormatFlags.NoClip; f.Trimming = StringTrimming.None; ruler.TextRenderingHint = TextRenderingHint.AntiAliasGridFit; return f; }

    static float Size(Say r) { switch (r) { case Say.Title: return Osc.TitleText; case Say.Name: return Osc.NameText; case Say.Body: return Osc.BodyText; case Say.Note: return Osc.NoteText; case Say.Small: return Osc.SmallText; case Say.Readout: return Osc.ReadoutText; default: return Osc.CodeText; } }
    static int Weight(Say r) { switch (r) { case Say.Title: return Osc.TitleWeight; case Say.Name: return Osc.NameWeight; case Say.Body: return Osc.BodyWeight; case Say.Note: return Osc.NoteWeight; case Say.Small: return Osc.SmallWeight; case Say.Readout: return Osc.ReadoutWeight; default: return Osc.CodeWeight; } }
    /// How high one line is, in pixels at 96 dpi
    public static float Line(Say r) { switch (r) { case Say.Title: return Osc.TitleText * Osc.TitleLine; case Say.Name: return Osc.NameText * Osc.NameLine; case Say.Body: return Osc.BodyText * Osc.BodyLine; case Say.Note: return Osc.NoteText * Osc.NoteLine; case Say.Small: return Osc.SmallText * Osc.SmallLine; case Say.Readout: return Osc.ReadoutText * Osc.ReadoutLine; default: return Osc.CodeText * Osc.CodeLine; } }

    // 0: Osc Sans, 1: Chinese and its signs, 2: another script. -1: goes with what is before it
    static int Kind(char c) { return c == 0x200D || c >= 0xFE00 && c <= 0xFE0F ? -1 : OscFont.Has(c) ? 0 : c > 0x2E7F && c < 0xFFE7 && !char.IsSurrogate(c) ? 1 : 2; }
    static Font Font(Say role, float zoom, int kind) {
        float px = (float)Math.Round(Size(role) * zoom, 1); int weight = Weight(role); string key = weight + "|" + px + "|" + kind; Font f; if (made.TryGetValue(key, out f)) return f;
        if (kind == 0) f = new Font(weight >= 600 ? OscFont.SemiBold : weight >= 500 ? OscFont.Medium : OscFont.Regular, px, FontStyle.Regular, GraphicsUnit.Pixel); else if (kind == 1) f = new Font("Microsoft YaHei UI", px, weight >= 600 ? FontStyle.Bold : FontStyle.Regular, GraphicsUnit.Pixel); else f = new Font(weight >= 600 ? "Segoe UI Semibold" : "Segoe UI", px, FontStyle.Regular, GraphicsUnit.Pixel);
        return made[key] = f;
    }
    static float Up(Font f) { FontFamily a = f.FontFamily; return f.Size * a.GetCellAscent(f.Style) / a.GetEmHeight(f.Style); }

    // DrawString puts letters on whole pixels, which makes words a little longer, and takes it back from the spaces between them until words stick together. The call below it does not
    [DllImport("gdiplus.dll", CharSet = CharSet.Unicode)] static extern int GdipMeasureDriverString(IntPtr g, string s, int length, IntPtr font, PointF[] at, int flags, IntPtr matrix, ref RectangleF box);
    [DllImport("gdiplus.dll", CharSet = CharSet.Unicode)] static extern int GdipDrawDriverString(IntPtr g, string s, int length, IntPtr font, IntPtr brush, PointF[] at, int flags, IntPtr matrix);
    static readonly FieldInfo graphics = Hidden(typeof(Graphics), "nativeGraphics"), font = Hidden(typeof(Font), "nativeFont"), brush = Hidden(typeof(Brush), "nativeBrush"); static FieldInfo Hidden(Type t, string n) { return t.GetField(n, BindingFlags.Instance | BindingFlags.NonPublic); }
    static bool Ours(Font f) { return graphics != null && font != null && brush != null && f.Name.StartsWith("Osc Sans", StringComparison.Ordinal); }
    static float One(string s, Font f) {
        if (Ours(f)) { RectangleF box = RectangleF.Empty; if (GdipMeasureDriverString((IntPtr)graphics.GetValue(ruler), s, s.Length, (IntPtr)font.GetValue(f), new PointF[] { PointF.Empty }, 5, IntPtr.Zero, ref box) == 0) return box.Width; }
        return ruler.MeasureString(s, f, PointF.Empty, Tight).Width;
    }
    /// line: where the letters stand
    static void Put(Graphics g, string s, Font f, SolidBrush b, float x, float line) { if (!Ours(f) || GdipDrawDriverString((IntPtr)graphics.GetValue(g), s, s.Length, (IntPtr)font.GetValue(f), (IntPtr)brush.GetValue(b), new PointF[] { new PointF(x, line) }, 5, IntPtr.Zero) != 0) g.DrawString(s, f, b, x, (float)Math.Round(line - Up(f)), Tight); }
    /// Calls each with a piece of s and the font for it
    static void Pieces(string s, Say role, float zoom, Action<string, Font> each) {
        int from = 0, kind = -1; for (int i = 0; i <= s.Length; i++) { int k = i == s.Length ? -2 : Kind(s[i]); if (k == -1 || k == kind) continue; if (kind == -1 && k != -2) { kind = k; continue; } if (i > from) each(s.Substring(from, i - from), Font(role, zoom, Math.Max(0, kind))); from = i; kind = k; }
    }
    static float Tracking(Say role, float zoom) { return role == Say.Code ? Osc.CodeTracking * Osc.CodeText * zoom : 0; }

    public static float Width(string s, Say role, float zoom) { if (string.IsNullOrEmpty(s)) return 0; float w = Tracking(role, zoom) * (s.Length - 1); Pieces(s, role, zoom, delegate(string t, Font f) { w += One(t, f); }); return w; }
    /// As much of s as there is room for, with an ellipsis if that is not all
    static string Cut(string s, Say role, float zoom, float room) { int lo = 0, hi = s.Length - 1; while (lo < hi) { int m = (lo + hi + 1) / 2; if (Width(s.Substring(0, m).TrimEnd() + "\u2026", role, zoom) <= room) lo = m; else hi = m - 1; } if (lo > 0 && char.IsHighSurrogate(s[lo - 1])) lo--; return s.Substring(0, lo).TrimEnd() + "\u2026"; }
    /// One line, up and down in the middle of a box given in device pixels. align: -1 left, 0 middle, 1 right
    public static void Draw(Graphics g, string s, Say role, float zoom, Color color, RectangleF at, int align) {
        if (string.IsNullOrEmpty(s) || at.Width < 1) return; float w = Width(s, role, zoom); if (w > at.Width + 1) { s = Cut(s, role, zoom, at.Width); w = Math.Min(at.Width, Width(s, role, zoom)); }
        // The capitals of Osc Sans stand in the middle; the others stand on the same line. Whole pixels, or small letters get blurred
        float size = (float)Math.Round(Size(role) * zoom, 1), x = (float)Math.Round(align < 0 ? at.X : align > 0 ? at.Right - w : at.X + (at.Width - w) / 2), line = (float)Math.Round(at.Y + at.Height / 2 + size * 0.3565f), apart = Tracking(role, zoom);
        TextRenderingHint was = g.TextRenderingHint; PixelOffsetMode half = g.PixelOffsetMode; g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit; g.PixelOffsetMode = PixelOffsetMode.None;
        using (SolidBrush b = new SolidBrush(color)) Pieces(s, role, zoom, delegate(string t, Font f) { if (apart == 0) { Put(g, t, f, b, x, line); x += One(t, f); } else foreach (char c in t) { Put(g, c.ToString(), f, b, x, line); x += One(c.ToString(), f) + apart; } });
        g.TextRenderingHint = was; g.PixelOffsetMode = half;
    }
    /// The lines of a text: broken where \n says, and where it does not fit, at a space or between two Chinese characters. width in pixels at 96 dpi
    public static string[] Lines(string s, Say role, float width) {
        List<string> l = new List<string>(); if (string.IsNullOrEmpty(s)) return l.ToArray();
        foreach (string part in s.Split('\n')) {
            string rest = part; int two = Width(rest, role, 1) > width ? Halves(rest, role, width) : 0; if (two > 0) { l.Add(rest.Substring(0, two).TrimEnd()); l.Add(rest.Substring(two).TrimStart()); continue; }
            while (Width(rest, role, 1) > width && rest.Length > 1) {
                int fit = 1; while (fit < rest.Length && Width(rest.Substring(0, fit + 1), role, 1) <= width) fit++; int cut = fit; while (cut > 0 && !Break(rest, cut)) cut--; if (cut == 0) cut = fit;
                l.Add(rest.Substring(0, cut).TrimEnd()); rest = rest.Substring(cut).TrimStart();
            } l.Add(rest);
        } return l.ToArray();
    }
    /// Where to break into two lines that look alike, rather after a comma. 0 if two are not enough
    static int Halves(string s, Say role, float width) {
        int best = 0; float least = float.MaxValue; for (int i = 1; i < s.Length; i++) { if (!Break(s, i)) continue; float a = Width(s.Substring(0, i).TrimEnd(), role, 1), b = Width(s.Substring(i).TrimStart(), role, 1); if (a > width || b > width) continue; string head = s.Substring(0, i).TrimEnd(); float cost = Math.Max(a, b) - (head.Length > 0 && ",，。.;；:：".IndexOf(head[head.Length - 1]) >= 0 ? width * 0.35f : 0); if (cost < least) { least = cost; best = i; } }
        return best;
    }
    /// May a line end before character i?
    static bool Break(string s, int i) { if (i >= s.Length) return true; char a = s[i - 1], b = s[i]; if (a == ' ' || b == ' ') return true; return (a > 0x2E7F || b > 0x2E7F) && "，。、！？；：」』）》”’…".IndexOf(b) < 0 && "「『（《“‘".IndexOf(a) < 0; }
}

/// A number on its way
class Glide {
    public double At, From, To, Time = 1e9, Ms = 1; Func<double, double> curve;
    public Glide(double v) { At = From = To = v; }
    public void Go(double to, double ms, Func<double, double> how) { if (to == To) return; From = At; To = to; Time = 0; Ms = ms; curve = how; }
    public void Set(double v) { At = From = To = v; Time = 1e9; }
    /// true while it moves
    public bool Step(double ms) { if (Time >= Ms) { At = To; return false; } Time += ms; At = Time >= Ms ? To : From + (To - From) * (curve == null ? Time / Ms : curve(Time / Ms)); return Time < Ms; }
}

/// Something on a surface
abstract class Part {
    public string Name = ""; public RectangleF At; public bool Enabled = true, Visible = true; public Action Click; public OscSurface On; protected readonly Glide over = new Glide(0), pressed = new Glide(0), able = new Glide(1);
    public virtual bool CanFocus { get { return false; } }
    public virtual bool Live { get { return CanFocus && Enabled && Visible; } }
    public virtual float Height(float width) { return At.Height; }
    public virtual AccessibleRole Role { get { return AccessibleRole.StaticText; } }
    public virtual string Value { get { return null; } }
    public virtual bool Ticked { get { return false; } }
    /// How round it is, for the ring around it
    public virtual float Corner { get { return Osc.BarRadius; } }
    public virtual Cursor Cursor { get { return Live ? Cursors.Hand : Cursors.Default; } }
    public virtual bool Hit(PointF p) { return At.Contains(p); }
    public virtual void Down(PointF p) { } public virtual void Drag(PointF p) { } public virtual void Up(PointF p, bool inside) { if (inside && Click != null) Click(); }
    public virtual void Wheel(int notches) { }
    /// true: it was for me
    public virtual bool Key(Keys k) { if (k != Keys.Space && k != Keys.Enter || Click == null) return false; Click(); return true; }
    /// true while something moves
    public virtual bool Step(double ms) {
        over.Go(On.Hot == this && On.Pressed == null && Live ? 1 : 0, Osc.QuickMs, null); if (On.Pressed == this && On.Hot == this) pressed.Go(1, Osc.PressMs, Osc.Enter); else pressed.Go(0, Osc.QuickMs, null); able.Go(Enabled ? 1 : Osc.DisabledAlpha, Osc.QuickMs, null);
        return over.Step(ms) | pressed.Step(ms) | able.Step(ms);
    }
    public abstract void Paint(Graphics g, float k);
    /// The layer that says pointed at or pressed
    protected Color Lit(Color ground, Color ink) { return Osc.Mix(ink, ground, over.At * Osc.HoverAlpha * (1 - pressed.At) + pressed.At * Osc.PressAlpha); }
    /// Cannot be used: closer to what is behind it
    protected Color Dim(Color c, Color behind) { return Osc.Mix(c, behind, able.At); }
    protected RectangleF Px(float k) { return new RectangleF((float)Math.Round(At.X * k), (float)Math.Round(At.Y * k), (float)Math.Round(At.Right * k) - (float)Math.Round(At.X * k), (float)Math.Round(At.Bottom * k) - (float)Math.Round(At.Y * k)); }
    public static GraphicsPath Round(RectangleF r, float radius) { return Round(r, radius, radius); }
    public static GraphicsPath Round(RectangleF r, float top, float bottom) { GraphicsPath p = new GraphicsPath(); float m = Math.Min(r.Width, r.Height), d = Math.Min(top * 2, m), e = Math.Min(bottom * 2, m); if (d < 1 || e < 1) { p.AddRectangle(r); return p; } p.AddArc(r.X, r.Y, d, d, 180, 90); p.AddArc(r.Right - d, r.Y, d, d, 270, 90); p.AddArc(r.Right - e, r.Bottom - e, e, e, 0, 90); p.AddArc(r.X, r.Bottom - e, e, e, 90, 90); p.CloseFigure(); return p; }
    protected static void Fill(Graphics g, RectangleF r, float radius, Color c) { using (GraphicsPath p = Round(r, radius)) using (SolidBrush b = new SolidBrush(c)) g.FillPath(b, p); }
}

/// The disc, with a title and a second line. Aside: beside it, as on the main page; otherwise under it, in the middle
class DiscPart : Part {
    /// Break lines yourself with \n
    public string Title = "", Second = "", Code = ""; public bool Aside = true; string t0, s0, c0; readonly Glide gone = new Glide(1), come = new Glide(1);
    public override float Height(float w) { if (Aside) return Osc.DiscSize + 8; float h = 14 + Osc.DiscSize + 24 + OscText.Lines(Title, Say.Title, w).Length * OscText.Line(Say.Title); if (Code != "") h += 10 + OscText.Line(Say.Code); if (Second != "") h += 6 + OscText.Lines(Second, Say.Body, w).Length * OscText.Line(Say.Body); return h + 14; }
    public override string Value { get { return (Code + " " + Second).Trim(); } }
    /// The old words leave first, then the new ones come
    public override bool Step(double ms) {
        if (t0 == null) { t0 = Title; s0 = Second; c0 = Code; }
        if (gone.To == 1 && come.To == 1 && (t0 != Title || c0 != Code || s0 != Second && (s0 == "" || Second == ""))) { gone.Set(1); gone.Go(0, Osc.LeaveMs, Osc.Exit); }
        bool go = gone.Step(ms); if (gone.To == 0 && !go) { t0 = Title; s0 = Second; c0 = Code; gone.Set(1); come.Set(0); come.Go(1, Osc.MoveMs, Osc.Enter); go = true; }
        if (gone.To == 1) { s0 = Second; } return go | come.Step(ms) | base.Step(ms);
    }
    public override void Paint(Graphics g, float k) {
        SyncDisc d = On.Disc; float D = Osc.DiscSize * k; RectangleF r = Px(k); float cx = Aside ? r.X + 8 * k + D / 2 : r.X + r.Width / 2, cy = r.Y + (Aside ? r.Height / 2 : 14 * k + D / 2); if (d != null) d.Draw(g, cx, cy, D, Osc.Rest, Osc.Sync, k);
        double a = gone.To == 0 ? gone.At : come.At; float dy = On.Still ? 0 : (float)((gone.To == 0 ? -(1 - gone.At) : 1 - come.At) * Osc.FeelWordShift * k); Color ink = Osc.Mix(Osc.Ink, Osc.Ground, a), soft = Osc.Mix(Osc.InkSoft, Osc.Ground, a);
        float x = Aside ? cx + D / 2 + 28 * k : r.X, w = r.Right - x - (Aside ? 12 * k : 0), title = OscText.Line(Say.Title) * k, second = OscText.Line(Aside ? Say.Note : Say.Body) * k; int al = Aside ? -1 : 0; string[] tl = OscText.Lines(t0 ?? Title, Say.Title, w / k), sl = OscText.Lines(s0 ?? Second, Aside ? Say.Note : Say.Body, w / k); string code = c0 ?? Code;
        float y = Aside ? r.Y + (r.Height - tl.Length * title - (sl.Length > 0 ? 2 * k + sl.Length * second : 0)) / 2 : cy + D / 2 + 24 * k; y += dy;
        foreach (string s in tl) { OscText.Draw(g, s, Say.Title, k, ink, new RectangleF(x, y, w, title), al); y += title; }
        if (code != "") { y += 10 * k; OscText.Draw(g, code, Say.Code, k, ink, new RectangleF(x, y, w, OscText.Line(Say.Code) * k), al); y += OscText.Line(Say.Code) * k; }
        y += (Aside ? 2 : 6) * k; foreach (string s in sl) { OscText.Draw(g, s, Aside ? Say.Note : Say.Body, k, soft, new RectangleF(x, y, w, second), al); y += second; }
    }
}

/// A line or a few lines of text
class TextPart : Part {
    public Say Kind = Say.Note; public int Align = -1; public bool Bad;
    public TextPart(string s) { Name = s; }
    public override float Height(float w) { return OscText.Lines(Name, Kind, w).Length * OscText.Line(Kind); }
    public override void Paint(Graphics g, float k) { RectangleF r = Px(k); float h = OscText.Line(Kind) * k, y = r.Y; Color c = Bad ? Osc.Alert : Kind == Say.Note || Kind == Say.Body ? Osc.InkSoft : Osc.Ink; foreach (string s in OscText.Lines(Name, Kind, At.Width)) { OscText.Draw(g, s, Kind, k, c, new RectangleF(r.X, y, r.Width, h), Align); y += h; } }
}

/// A speaker: the whole bar is its volume
class BarPart : Part {
    public enum Is { Normal, Off, Joining, Failed, Muted, Out }
    /// Slice: which slice of the disc it is, -1 for none. Limit: stop here once while dragging up, 0 for never. Note: second line. More: the name opens something
    public int Volume, Slice = -1, Limit; public Is State; public string Note = ""; public Action<int> Moved; public Action More;
    /// For fine tuning: fills from the middle, Volume counts from -Range to Range, Unit follows the number
    public int Range; public string Unit = "";
    // Output rows have a separate speaker button. The full track to its right is absolute.
    public const int SpeakerWidth = 42;
    public Action ToggleOutput;
    public bool Selected = true;
    bool Direct { get { return ToggleOutput != null; } }
    bool onSpeaker;
    BarsPart gesture;
    int Position(PointF point) {
        double ratio = (point.X - At.X - SpeakerWidth) / Math.Max(1, At.Width - SpeakerWidth);
        return (int)Math.Round(Math.Max(0, Math.Min(1, ratio)) * 100);
    }
    /// The others it stands with, and where it would be among them if nothing stopped it at the bottom
    internal BarsPart With; internal double Want;
    readonly Glide shown = new Glide(0), wide = new Glide(1), bad = new Glide(0), quiet = new Glide(0), off = new Glide(1), above = new Glide(0), below = new Glide(0); bool ready, held, past, slid; float from, up, down; int start, nudged = Environment.TickCount - 2 * Osc.RestWaitMs; RectangleF words;
    public BarPart() { At.Height = Osc.BarSize; }
    public override float Height(float w) { return Osc.BarSize; }
    public override bool CanFocus { get { return Direct || State != Is.Off && State != Is.Joining; } }
    public override AccessibleRole Role { get { return State == Is.Failed || State == Is.Out ? AccessibleRole.PushButton : AccessibleRole.Slider; } }
    public override string Value { get { return State == Is.Failed || State == Is.Joining || State == Is.Out ? Note : Range > 0 ? Signed() + " " + Unit : Volume.ToString(); } }
    public override Cursor Cursor { get { return !Live ? Cursors.Default : State == Is.Failed || State == Is.Out ? Cursors.Hand : Cursors.SizeWE; } }
    string Signed() { return (Volume > 0 ? "+" : Volume < 0 ? "−" : "") + Math.Abs(Volume); }
    bool Slides { get { return State == Is.Normal || State == Is.Muted; } }
    internal bool Held { get { return held; } }
    /// A new go begins. Gives back how far it gets: a limit stops it once
    internal int Begin() { past = Limit <= 0 || Volume >= Limit; return past ? 100 : Limit; }
    internal void Rested() { nudged = Environment.TickCount - 2 * Osc.RestWaitMs; }
    public override void Down(PointF p) {
        slid = false; from = p.X; start = Volume;
        if (Direct) {
            gesture = With; onSpeaker = p.X < At.X + SpeakerWidth;
            held = !onSpeaker && Live && (Slides || !Selected);
            if (held) With.Hold(this);
            return;
        }
        held = Slides; Begin(); if (With != null) With.Hold(this);
    }
    public override void Drag(PointF p) {
        if (!held || !slid && Math.Abs(p.X - from) < Osc.FeelDragSlop / 2) return; if (!slid) { slid = true; from = p.X; }
        if (Direct) { if (With == gesture && Live) With.Place(this, Position(p), false); return; }
        int v = Range > 0 ? start + (int)Math.Round((p.X - from) / At.Width * 2 * Range) : start + (int)Math.Round((p.X - from) / At.Width * 100); Put(v);
    }
    void Put(int v) { v = Range > 0 ? Math.Max(-Range, Math.Min(Range, v)) : Math.Max(0, Math.Min(past ? 100 : Math.Max(Limit, 0), v)); if (v != Volume && (With == null || !With.Move(this, v))) Set(v, held); }
    /// finger: it follows at once
    internal void Set(int v, bool finger) { if (v == Volume) return; Volume = v; if (finger) shown.Set(v); if (Moved != null) Moved(v); On.Tell(this); On.Wake(); }
    public override void Up(PointF p, bool inside) {
        bool tap = !slid, moving = held; held = false;
        if (Direct) {
            bool valid = gesture != null && gesture == With && Live;
            gesture = null;
            if (!valid) return;
            if (onSpeaker) { if (inside && p.X < At.X + SpeakerWidth) ToggleOutput(); }
            else if (moving && (inside || slid && On.Parts.Contains(this))) With.Place(this, Position(p), true);
            else if (inside && Click != null) Click();
            return;
        }
        if (!tap || !inside) return;
        if (!Slides) { if (Click != null) Click(); }
        else if (More != null) { Measure(Px(On.Zoom), On.Zoom); if (p.X < words.Right / On.Zoom + 8) More(); else Hint(); }
        else Hint();
    }
    internal void Preview(int value) {
        if (Volume == value) return;
        Volume = value; shown.Set(value); On.Tell(this); On.Wake();
    }
    /// The edge gets wide for a moment: here one drags
    void Hint() { wide.Set(2); On.Wake(); }
    /// Wheel and keys: one go stops at the limit as well, a new one after a short rest gets past it
    void Nudge(int d) { int now = Environment.TickCount; if (unchecked(now - nudged) > Osc.RestWaitMs) { Begin(); if (With != null) With.Hold(this); } nudged = now; Put(Volume + d); }
    public override void Wheel(int n) {
        if (!Slides || !Live) return;
        if (Direct) NudgeOutput(n * Osc.FeelStep);
        else Nudge(n * (Range > 0 ? 1 : Osc.FeelStep));
    }
    void NudgeOutput(int delta) {
        int now = Environment.TickCount;
        if (unchecked(now - nudged) > Osc.RestWaitMs) Begin();
        nudged = now;
        With.Hold(this);
        With.Place(this, Math.Min(past ? 100 : Limit, Volume + delta), true);
    }
    public override bool Key(Keys k) {
        if (Direct && Live) {
            if (k == Keys.Space) { ToggleOutput(); return true; }
            if (k == Keys.Enter && More != null) { More(); return true; }
            if ((Slides || !Selected) && (k == Keys.Left || k == Keys.Down || k == Keys.Right || k == Keys.Up || k == Keys.PageDown || k == Keys.PageUp)) {
                int step = k == Keys.PageDown || k == Keys.PageUp ? Osc.FeelLeap : Osc.FeelStep;
                NudgeOutput(k == Keys.Left || k == Keys.Down || k == Keys.PageDown ? -step : step);
                return true;
            }
        }
        if (!Slides) return base.Key(k); int s = Range > 0 ? 1 : Osc.FeelStep;
        switch (k) { case Keys.Left: case Keys.Down: Nudge(-s); return true; case Keys.Right: case Keys.Up: Nudge(s); return true; case Keys.PageDown: Nudge(-Osc.FeelLeap); return true; case Keys.PageUp: Nudge(Osc.FeelLeap); return true; case Keys.Enter: case Keys.Space: if (More == null) return false; More(); return true; } return false;
    }
    public override bool Step(double ms) {
        if (!ready) { ready = true; shown.Set(Volume); bad.Set(State == Is.Failed ? 1 : 0); quiet.Set(State == Is.Muted ? 1 : 0); off.Set(State == Is.Off ? Osc.DisabledAlpha : 1); }
        bool hand = held || With != null && With.Drags(this); if (!hand) shown.Go(Volume, Osc.QuickMs, Osc.Enter); if (hand) wide.Go(2, Osc.PressMs, Osc.Enter); else wide.Go(1, Osc.QuickMs, null); double seam = On.Still ? 1 : Osc.MoveMs; above.Go(With != null && With.Shut(this, -1) ? 1 : 0, seam, Osc.Both); below.Go(With != null && With.Shut(this, 1) ? 1 : 0, seam, Osc.Both); bad.Go(State == Is.Failed ? 1 : 0, Osc.QuickMs, null); quiet.Go(State == Is.Muted ? 1 : 0, Osc.QuickMs, null); off.Go(State == Is.Off ? Osc.DisabledAlpha : 1, Osc.QuickMs, null);
        return shown.Step(ms) | wide.Step(ms) | bad.Step(ms) | quiet.Step(ms) | off.Step(ms) | above.Step(ms) | below.Step(ms) | base.Step(ms);
    }
    /// How far it reaches into a closed seam, in device pixels: all the way but for one line
    float Reach(float y, float k, bool up) { float line = Math.Max(1, (float)Math.Round(k)), at = (float)Math.Round((up ? y - Osc.BarGapSize / 2f : y + Osc.BarGapSize / 2f) * k - line / 2); return up ? (float)Math.Round(y * k) - at - line : at - (float)Math.Round(y * k); }
    public override void Paint(Graphics g, float k) {
        double dx = On.Disc != null && Slice >= 0 && !On.Still ? On.Disc.Row(Slice) * k : 0; RectangleF r = Px(k); up = Reach(At.Y, k, true) * (float)above.At; down = Reach(At.Bottom, k, false) * (float)below.At;
        if (Math.Abs(dx - Math.Round(dx)) < 0.02) { g.TranslateTransform((float)Math.Round(dx), 0); Bar(g, r, k); g.TranslateTransform(-(float)Math.Round(dx), 0); return; }
        // Between two pixels: draw it once and lay the picture down there, so the words do not jump against the bar
        int over = 2 + (int)Math.Ceiling(up), all = (int)r.Height + over + 2 + (int)Math.Ceiling(down);
        using (Bitmap b = new Bitmap((int)r.Width + 4, all, PixelFormat.Format32bppPArgb)) { using (Graphics q = Graphics.FromImage(b)) { q.SmoothingMode = g.SmoothingMode; q.PixelOffsetMode = g.PixelOffsetMode; Bar(q, new RectangleF(2, over, r.Width, r.Height), k); } InterpolationMode was = g.InterpolationMode; g.InterpolationMode = InterpolationMode.HighQualityBilinear; g.DrawImage(b, new RectangleF((float)(r.X + dx - 2), r.Y - over, b.Width, b.Height), new RectangleF(0, 0, b.Width, b.Height), GraphicsUnit.Pixel); g.InterpolationMode = was; }
    }
    void Bar(Graphics g, RectangleF r, float k) {
        float pad = Osc.CardPadSize * k, radius = Osc.BarRadius * k; Color ground = Osc.Ground;
        if (Direct) {
            float width = SpeakerWidth * k, size = Osc.IconSize * k;
            bool silent = !Selected || Volume == 0 || State == Is.Muted;
            OscIcons.Draw(g, silent ? OscIcons.Mute : OscIcons.Sound, silent || !Enabled ? Osc.InkSoft : Osc.Ink,
                r.X + (width - size) / 2, r.Y + (r.Height - size) / 2, size);
            r = RectangleF.FromLTRB(r.X + width, r.Y, r.Right, r.Bottom);
        }
        if (State == Is.Out) { RectangleF o = RectangleF.Inflate(r, -Osc.RimStroke * k / 2, -Osc.RimStroke * k / 2); using (GraphicsPath p = Round(o, radius)) using (SolidBrush b = new SolidBrush(Lit(ground, Osc.Ink))) using (Pen n = new Pen(Osc.InkFaint, Osc.RimStroke * k)) { g.FillPath(b, p); g.DrawPath(n, p); } Words(g, r, k, Osc.InkSoft, Osc.InkSoft); float s = Osc.IconSize * k; OscIcons.Draw(g, OscIcons.Plus, Osc.Ink, r.Right - pad - s, r.Y + (r.Height - s) / 2, s); return; }
        double tone = On.Disc != null && Slice >= 0 && State == Is.Normal ? On.Disc.Lit(Slice) : 0;
        Func<Color, Color> d = delegate(Color c) { return Osc.Mix(c, ground, Direct && Enabled ? Math.Max(0.68, off.At) : off.At); };
        RectangleF card = RectangleF.FromLTRB(r.X, r.Y - up, r.Right, r.Bottom + down);
        using (GraphicsPath p = Round(card, (float)(radius + (Osc.S4 * k - radius) * above.At), (float)(radius + (Osc.S4 * k - radius) * below.At))) {
            using (SolidBrush b = new SolidBrush(d(Osc.Card))) g.FillPath(b, p);
            if (State != Is.Joining) {
                Color fill = Osc.Mix(Osc.AlertFill, Osc.Mix(Osc.SyncFill, Osc.Fill, tone), bad.At), edge = Osc.Mix(Osc.Alert, Osc.Mix(Osc.InkFaint, Osc.Mix(Osc.Sync, Osc.Ink, tone), quiet.At), bad.At); float at = Range > 0 ? (float)(r.X + r.Width * (0.5 + shown.At / Range / 2)) : (float)(r.X + r.Width * shown.At / 100), zero = Range > 0 ? r.X + r.Width / 2 : r.X;
                Region was = g.Clip; g.SetClip(p, CombineMode.Intersect); SmoothingMode sm = g.SmoothingMode; g.SmoothingMode = SmoothingMode.None; at = (float)Math.Round(at); zero = (float)Math.Round(zero);
                using (SolidBrush b = new SolidBrush(d(fill))) g.FillRectangle(b, Math.Min(at, zero), card.Y, Math.Abs(at - zero), card.Height);
                using (SolidBrush b = new SolidBrush(d(Osc.InkFaint))) { float mark = Range > 0 ? zero : Limit > 0 ? (float)Math.Round(r.X + r.Width * Limit / 100f) : -1; if (!Direct && mark >= 0 && (Range > 0 || Math.Abs(mark - at) > 4 * k)) { float h = Osc.TickSize * k, one = Math.Max(1, (float)Math.Round(k)); g.FillRectangle(b, mark, card.Y, one, h); g.FillRectangle(b, mark, card.Bottom - h, one, h); } }
                if (State != Is.Off) using (SolidBrush b = new SolidBrush(d(edge))) {
                    float w = Math.Max(1, (float)Math.Round(Osc.EdgeSize * wide.At * k)), x = Range > 0 ? at - w / 2 : at - w; Measure(r, k);
                    // the edge goes behind the name: open where the words are
                    if (x + w > words.X - 4 * k && x < words.Right + 4 * k) { g.FillRectangle(b, x, card.Y, w, words.Y - k - card.Y); g.FillRectangle(b, x, words.Bottom + k, w, card.Bottom - words.Bottom - k); } else g.FillRectangle(b, x, card.Y, w, card.Height);
                }
                g.SmoothingMode = sm; g.Clip = was; was.Dispose();
            }
        }
        Words(g, r, k, d(Osc.Ink), d(State == Is.Failed ? Osc.Alert : Osc.InkSoft)); RectangleF tail = new RectangleF(r.Right - pad - 80 * k, r.Y, 80 * k, r.Height); float icon = Osc.IconSize * k;
        if (State == Is.Failed) OscIcons.Draw(g, OscIcons.Retry, Osc.Ink, r.Right - pad - icon, r.Y + (r.Height - icon) / 2, icon); 
        else if (State != Is.Joining && Range > 0) { float u = OscText.Width(Unit, Say.Note, k); OscText.Draw(g, Unit, Say.Note, k, Osc.InkSoft, new RectangleF(r.Right - pad - u, r.Y, u + 1, r.Height), -1); OscText.Draw(g, Signed(), Say.Readout, k, Osc.Ink, new RectangleF(tail.X, tail.Y, tail.Width - u - 4 * k, tail.Height), 1); }
        else if (State != Is.Joining) {
            bool mute = State == Is.Muted; OscText.Draw(g, Volume.ToString(), Say.Readout, k, d(mute ? Osc.InkSoft : Osc.Ink), tail, 1); float v = Osc.IconVolumeSize * k, x = r.Right - pad - Math.Max(OscText.Width("00", Say.Readout, k), OscText.Width(Volume.ToString(), Say.Readout, k)) - 6 * k - v;
            if (!Direct) OscIcons.Draw(g, mute ? OscIcons.Mute : OscIcons.Sound, d(mute ? Osc.Ink : Osc.InkSoft), (float)Math.Round(x), (float)Math.Round(r.Y + (r.Height - v) / 2), v);
        }
    }
    float Room(RectangleF r, float k) { return r.Width - 2 * Osc.CardPadSize * k - (State == Is.Joining ? 0 : State == Is.Out || State == Is.Failed ? 30 * k : Direct ? 40 * k : 66 * k); }
    void Measure(RectangleF r, float k) {
        float name = OscText.Line(Say.Name) * k, note = Note == "" ? 0 : OscText.Line(Say.Note) * k, w = Math.Max(OscText.Width(Name, Say.Name, k) + (More != null ? 20 * k : 0), Note == "" ? 0 : OscText.Width(Note, Say.Note, k)); words = new RectangleF(r.X + Osc.CardPadSize * k, r.Y + (r.Height - name - note) / 2, Math.Min(w, Room(r, k)), name + note);
    }
    void Words(Graphics g, RectangleF r, float k, Color ink, Color soft) {
        Measure(r, k); float name = OscText.Line(Say.Name) * k, room = Room(r, k), w = Math.Min(OscText.Width(Name, Say.Name, k) + 1, room - (More != null ? 20 * k : 0)); OscText.Draw(g, Name, Say.Name, k, ink, new RectangleF(words.X, words.Y, w, name), -1);
        if (!Direct && More != null) OscIcons.Draw(g, OscIcons.Down, Osc.Mix(Osc.InkFaint, Osc.Card, off.At), words.X + w + 4 * k, words.Y + (name - Osc.IconSmallSize * k) / 2 + k, Osc.IconSmallSize * k); if (Note != "") OscText.Draw(g, Note, Say.Note, k, soft, new RectangleF(words.X, words.Y + name, room, OscText.Line(Say.Note) * k), -1);
    }
}

/// Speakers under each other, with a round key on every seam. Closed, they lie against each other, and whichever is dragged, all of them move, by the same amount.
/// One that is muted, lost or still on its way stays out of it. While something is dragged, do not write older volumes back into any of them
class BarsPart : Part {
    public Action<Dictionary<BarPart, int>, bool> Adjust;
    readonly Dictionary<BarPart, int> initial = new Dictionary<BarPart, int>();
    public readonly BarPart[] Bars; public bool Linked; public Action<bool> Changed; readonly List<ClaspPart> keys = new List<ClaspPart>(); BarPart[] along = { }; Together hand;
    public BarsPart(params BarPart[] bars) { Bars = bars; Name = "音量一起调"; foreach (BarPart b in bars) b.With = this; for (int i = 1; i < bars.Length; i++) keys.Add(new ClaspPart(this)); }
    BarPart[] Here { get { return Array.FindAll(Bars, delegate(BarPart b) { return b.Visible; }); } }
    public override float Height(float w) { int n = Here.Length; return n * Osc.BarSize + Math.Max(0, n - 1) * Osc.BarGapSize; }
    /// Everything in it, in its place
    public List<Part> Inside() {
        List<Part> l = new List<Part>(); BarPart[] b = Here; float y = At.Y, c = Osc.ClaspSize, x = At.Right - Osc.CardPadSize + 6 - c; foreach (BarPart p in b) { p.At = new RectangleF(At.X, y, At.Width, Osc.BarSize); y += Osc.BarSize + Osc.BarGapSize; }
        for (int i = 0; i < b.Length; i++) { l.Add(b[i]); if (i == 0) continue; ClaspPart k = keys[i - 1]; k.Name = Name; k.Upper = b[i - 1]; k.Lower = b[i]; k.At = new RectangleF(x, b[i].At.Y - (Osc.BarGapSize + c) / 2, c, c); }
        for (int i = 1; i < b.Length; i++) l.Add(keys[i - 1]); return l;
    }
    static bool Loud(BarPart b) { return b.State == BarPart.Is.Normal || b.State == BarPart.Is.Off; }
    /// There is a key where both sides have a volume
    internal static bool Keyed(BarPart a, BarPart b) { return a != null && (a.ToggleOutput != null && b.ToggleOutput != null || (Loud(a) || a.State == BarPart.Is.Muted) && (Loud(b) || b.State == BarPart.Is.Muted)); }
    internal bool CanLink(BarPart a, BarPart b) {
        if (Adjust == null) return a.State != BarPart.Is.Off && b.State != BarPart.Is.Off;
        int n = 0;
        foreach (BarPart row in Bars) if (row.Live && row.Selected && (row.State == BarPart.Is.Normal || row.State == BarPart.Is.Muted)) n++;
        return n >= 2;
    }
    /// Does it lie against the next one that way?
    internal bool Shut(BarPart b, int way) { if (!Linked || !b.Selected || !Loud(b)) return false; BarPart[] h = Here; int i = Array.IndexOf(h, b) + way; return i >= 0 && i < h.Length && h[i].Selected && Loud(h[i]); }
    public void Turn() { Linked = !Linked; along = new BarPart[0]; foreach (BarPart b in Bars) b.Rested(); if (Changed != null) Changed(Linked); foreach (ClaspPart k in keys) On.Tell(k); On.Wake(); }
    /// Someone takes hold of b: from here on the others go where it goes
    internal void Hold(BarPart b) {
        if (Adjust != null) {
            initial.Clear(); initial.Add(b, b.Volume);
            if (Linked && b.Selected && b.Volume > 0 && b.State == BarPart.Is.Normal)
                foreach (BarPart p in Bars)
                    if (p != b && p.Live && p.Selected && p.Volume > 0 && p.State == BarPart.Is.Normal) initial.Add(p, p.Volume);
            along = new List<BarPart>(initial.Keys).ToArray();
            return;
        }
        along = Array.FindAll(Bars, delegate(BarPart p) { return p.Visible && p.State == BarPart.Is.Normal; }); int me = Array.IndexOf(along, b); if (!Linked || me < 0 || along.Length < 2) { along = new BarPart[0]; return; }
        double[] want = new double[along.Length], tops = new double[along.Length]; for (int i = 0; i < want.Length; i++) { BarPart p = along[i]; want[i] = (int)Math.Floor(Math.Max(0, p.Want) + 0.5) == p.Volume ? p.Want : p.Volume; tops[i] = p.Begin(); } hand = new Together(want, tops); hand.Grab(me);
    }
    internal void Place(BarPart b, int at, bool final) {
        if (Adjust == null || !initial.ContainsKey(b)) return;
        int delta = Math.Min(100, Math.Max(0, at)) - initial[b];
        var levels = new Dictionary<BarPart, int>();
        foreach (var entry in initial) {
            BarPart row = entry.Key;
            if (!row.Live || row != b && (!Linked || !row.Selected || row.State != BarPart.Is.Normal)) continue;
            levels[row] = Math.Min(100, Math.Max(0, entry.Value + delta));
        }
        if (final) { initial.Clear(); along = new BarPart[0]; }
        Adjust(levels, final);
    }
    /// true: it was for all of them, and they are there
    internal bool Move(BarPart b, int to) {
        int me = Array.IndexOf(along, b); if (me < 0) return false; int[] v = hand.Shown; for (int i = 0; i < v.Length; i++) if (along[i].Volume != v[i]) hand.Set(i, along[i].Volume);
        v = hand.Move(me, to); BarPart[] all = along; for (int i = 0; i < v.Length; i++) { all[i].Want = hand.Want[i]; all[i].Set(v[i], b.Held); } return true;
    }
    /// It is under a finger, or moves along with one that is
    internal bool Drags(BarPart b) { return Array.IndexOf(along, b) >= 0 && Array.Exists(along, delegate(BarPart p) { return p.Held; }); }
    public override void Paint(Graphics g, float k) { }
}

/// The key on a seam: closed or open
class ClaspPart : KeyPart {
    readonly BarsPart of; internal BarPart Upper, Lower; readonly Glide shut = new Glide(0), pin = new Glide(0), seen = new Glide(0); bool ready;
    internal ClaspPart(BarsPart of) { this.of = of; Click = of.Turn; }
    bool There { get { return Upper != null && BarsPart.Keyed(Upper, Lower); } }
    public override bool Live { get { return base.Live && There && of.CanLink(Upper, Lower); } }
    public override AccessibleRole Role { get { return AccessibleRole.CheckButton; } }
    public override bool Ticked { get { return of.Linked; } }
    public override float Corner { get { return At.Width / 2; } }
    public override bool Hit(PointF p) { float more = (Osc.HitSize - Osc.ClaspSize) / 2f; return RectangleF.Inflate(At, more, more).Contains(p); }
    public override bool Step(double ms) { Enabled = !There || of.CanLink(Upper, Lower); double to = of.Linked ? 1 : 0; if (!ready) { ready = true; shut.Set(to); pin.Set(to); seen.Set(There ? 1 : 0); } shut.Go(to, Osc.QuickMs, null); pin.Go(to, On.Still ? 1 : Osc.MoveMs, Osc.Both); seen.Go(There ? 1 : 0, Osc.QuickMs, null); bool go = shut.Step(ms) | pin.Step(ms) | seen.Step(ms) | base.Step(ms); Visible = There || seen.At > 0; return go; }
    public override void Paint(Graphics g, float k) {
        RectangleF r = Px(k); float ring = Osc.IconStroke * k, s = Osc.IconSize * k, x = r.X + (float)Math.Round((r.Width - s) / 2), y = r.Y + (float)Math.Round((r.Height - s) / 2), z = s / 24, half = 1.2f * z * (float)pin.At, tall = 4.2f * (float)pin.At; double a = seen.At * able.At; Color ink = Osc.Mix(Osc.OnInk, Osc.Ink, shut.At), back = Lit(Osc.Mix(Osc.Ink, Osc.Well, shut.At), ink), line = Clear(ink, a);
        using (SolidBrush b = new SolidBrush(Clear(Osc.Card, seen.At))) g.FillEllipse(b, RectangleF.Inflate(r, ring, ring)); using (SolidBrush b = new SolidBrush(Clear(back, a))) g.FillEllipse(b, r);
        // Closing, the two halves come together and the pin grows between them
        string[] m = OscIcons.Unlink[1].Split('M'); OscIcons.Draw(g, new string[] { null, "M" + m[1] }, line, x, y + half, s); OscIcons.Draw(g, new string[] { null, "M" + m[2] }, line, x, y - half, s); if (tall > 0) using (Pen n = new Pen(line, Osc.IconStroke * z)) g.DrawLine(n, x + s / 2, y + (12 - tall) * z, x + s / 2, y + (12 + tall) * z);
    }
    static Color Clear(Color c, double a) { return Color.FromArgb((int)Math.Round(255 * Math.Max(0, Math.Min(1, a))), c); }
}

/// A button with words, and an icon before them if you like. Busy: a small disc swings in it and it cannot be pressed
class ButtonPart : Part {
    public enum Is { Main, Quiet, Plain }
    public Is Kind = Is.Main; public bool Busy, Small; public string[] Icon; readonly SyncDisc swing = new SyncDisc(2, false);
    public ButtonPart() { swing.Set(SyncDisc.Is.Drift); }
    public override float Height(float w) { return Small ? Osc.ButtonSmallSize : Osc.ButtonSize; }
    public override bool CanFocus { get { return true; } }
    public override bool Live { get { return base.Live && !Busy; } }
    public override AccessibleRole Role { get { return AccessibleRole.PushButton; } }
    public override bool Step(double ms) { if (Busy && !On.Still) swing.Step(ms); return base.Step(ms) | Busy && !On.Still; }
    public override void Paint(Graphics g, float k) {
        RectangleF r = Px(k); Color back = Kind == Is.Main ? Osc.Ink : Kind == Is.Quiet ? Osc.Well : Osc.Ground, ink = Kind == Is.Main ? Osc.OnInk : Osc.Ink; back = Dim(Lit(back, ink), Osc.Ground); if (Kind != Is.Plain || over.At > 0 || pressed.At > 0) Fill(g, r, Osc.BarRadius * k, back);
        Say role = Small ? Say.Small : Say.Name; float dot = (Busy ? Osc.DiscSmallSize : Icon != null ? Small ? Osc.IconSmallSize : Osc.IconSize : 0) * k, lead = dot > 0 ? dot + 8 * k : 0, w = Math.Min(OscText.Width(Name, role, k), r.Width - 20 * k - lead), x = r.X + (r.Width - w - lead) / 2; Color text = Dim(ink, Kind == Is.Plain ? Osc.Ground : back); if (Busy) swing.Draw(g, x + dot / 2, r.Y + r.Height / 2, dot, text, text, k); else if (Icon != null) OscIcons.Draw(g, Icon, text, (float)Math.Round(x), (float)Math.Round(r.Y + (r.Height - dot) / 2), dot); x += lead; OscText.Draw(g, Name, role, k, text, new RectangleF(x, r.Y, w + 2, r.Height), -1);
    }
}

/// An icon to press
class KeyPart : Part {
    public string[] Icon; public float Size = Osc.IconSize; public Color? Tint;
    public KeyPart() { At.Width = At.Height = 32; }
    public override float Height(float w) { return 32; }
    public override bool CanFocus { get { return true; } }
    public override AccessibleRole Role { get { return AccessibleRole.PushButton; } }
    public override void Paint(Graphics g, float k) { RectangleF r = Px(k); if (over.At > 0 || pressed.At > 0) Fill(g, r, Osc.BarRadius * k, Lit(Osc.Ground, Osc.Ink)); float s = Size * k; OscIcons.Draw(g, Icon, Dim(Tint ?? Osc.Ink, Osc.Ground), r.X + (r.Width - s) / 2, r.Y + (r.Height - s) / 2, s); }
}

/// The song, with its three keys
class SongPart : Part {
    public string Song = "", Artist = ""; public bool Playing; public Action Previous, Toggle, Next; public readonly KeyPart Back = new KeyPart { Icon = OscIcons.Previous }, Play = new KeyPart(), Skip = new KeyPart { Icon = OscIcons.Next }; string s0, a0; int way = 1; readonly Glide gone = new Glide(1), come = new Glide(1);
    public string[] Words = { "上一首", "播放", "暂停", "下一首" };
    /// Which way the words go when the song changes: 1 next, -1 previous
    public void Turn(int dir) { way = dir; if (On.Disc != null && On.Disc.InSync) On.Disc.Nudge(dir); }
    public override float Height(float w) { return 38; }
    public override string Value { get { return Artist; } }
    public void Place() { Back.Click = delegate { Turn(-1); if (Previous != null) Previous(); }; Skip.Click = delegate { Turn(1); if (Next != null) Next(); }; Play.Click = delegate { if (Toggle != null) Toggle(); }; KeyPart[] l = { Back, Play, Skip }; for (int i = 0; i < 3; i++) l[i].At = new RectangleF(At.Right - 32 * (3 - i) + 7, At.Y + 3, 32, 32); }
    public override bool Step(double ms) {
        Name = Song; Back.Name = Words[0]; Play.Name = Words[Playing ? 2 : 1]; Skip.Name = Words[3]; Play.Icon = Playing ? OscIcons.Pause : OscIcons.Play; Back.Enabled = Play.Enabled = Skip.Enabled = Enabled; if (s0 == null) { s0 = Song; a0 = Artist; }
        if (gone.To == 1 && (s0 != Song || a0 != Artist)) { gone.Set(1); gone.Go(0, Osc.LeaveMs, Osc.Exit); } bool go = gone.Step(ms); if (gone.To == 0 && !go) { s0 = Song; a0 = Artist; gone.Set(1); come.Set(0); come.Go(1, Osc.MoveMs, Osc.Enter); go = true; } return go | come.Step(ms) | base.Step(ms);
    }
    public override void Paint(Graphics g, float k) {
        RectangleF r = Px(k); double a = (gone.To == 0 ? gone.At : come.At) * able.At; float dx = On.Still ? 0 : (float)((gone.To == 0 ? -(1 - gone.At) : 1 - come.At) * Osc.FeelSongShift * way * k), h = OscText.Line(Say.Name) * k, n = OscText.Line(Say.Note) * k, w = r.Width - 100 * k, y = r.Y + (r.Height - h - (a0 == "" ? 0 : n)) / 2;
        OscText.Draw(g, s0 ?? Song, Say.Name, k, Osc.Mix(Osc.Ink, Osc.Ground, a), new RectangleF(r.X + dx, y, w, h), -1); OscText.Draw(g, a0 ?? Artist, Say.Note, k, Osc.Mix(Osc.InkSoft, Osc.Ground, a), new RectangleF(r.X + dx, y + h, w, n), -1);
    }
}

/// A line in a list: to choose, to open, to switch on and off. Rows that follow each other share one card
class RowPart : Part {
    public override bool Ticked { get { return On1 && CanFocus; } }
    public enum Is { Choose, Open, Switch, Tell }
    public Is Kind = Is.Choose; public string[] Icon; public string Note = ""; public bool On1, First = true, Last = true; readonly Glide slide = new Glide(0); bool ready;
    public override float Height(float w) { return Note == "" ? Osc.RowSize : Osc.RowSize + 12; }
    public override bool CanFocus { get { return Kind != Is.Tell; } }
    public override AccessibleRole Role { get { return Kind == Is.Switch ? AccessibleRole.CheckButton : Kind == Is.Choose ? AccessibleRole.RadioButton : Kind == Is.Open ? AccessibleRole.PushButton : AccessibleRole.StaticText; } }
    public override string Value { get { return Note; } }
    public override bool Step(double ms) { if (!ready) { ready = true; slide.Set(On1 ? 1 : 0); } slide.Go(On1 ? 1 : 0, On.Still ? 1 : Osc.MoveMs, Osc.Both); return slide.Step(ms) | base.Step(ms); }
    public override void Paint(Graphics g, float k) {
        RectangleF r = Px(k); float R = Osc.BarRadius * k, pad = Osc.CardPadSize * k, x = r.X + pad, icon = Osc.IconSize * k, right = r.Right - pad; Color back = Lit(Osc.Card, Osc.Ink); Region was = g.Clip; g.SetClip(r, CombineMode.Intersect); Fill(g, new RectangleF(r.X, First ? r.Y : r.Y - R, r.Width, r.Height + (First ? 0 : R) + (Last ? 0 : R)), R, back); g.Clip = was; was.Dispose();
        if (!First) using (SolidBrush b = new SolidBrush(Osc.Line)) g.FillRectangle(b, x, r.Y, r.Right - x, Math.Max(1, (float)Math.Floor(k)));
        if (Icon != null) { OscIcons.Draw(g, Icon, Dim(Osc.InkSoft, back), x, r.Y + (r.Height - icon) / 2, icon); x += icon + 12 * k; }
        if (Kind == Is.Choose && slide.At > 0) OscIcons.Draw(g, OscIcons.Check, Osc.Mix(Osc.Ink, back, slide.At), right - icon, r.Y + (r.Height - icon) / 2, icon); if (Kind == Is.Open) OscIcons.Draw(g, OscIcons.Forward, Osc.InkFaint, right - 14 * k, r.Y + (r.Height - 14 * k) / 2, 14 * k);
        if (Kind == Is.Switch) {
            float w = Osc.SwitchWidthSize * k, h = Osc.SwitchHeightSize * k, d = h - 6 * k, rim = Osc.RimStroke * k; RectangleF s = new RectangleF((float)Math.Round(right - w), (float)Math.Round(r.Y + (r.Height - h) / 2), w, h); Fill(g, s, h / 2, Dim(Osc.Mix(Osc.Ink, back, slide.At), back));
            using (GraphicsPath p = Round(RectangleF.Inflate(s, -rim / 2, -rim / 2), (h - rim) / 2)) using (Pen n1 = new Pen(Dim(Osc.Mix(Osc.Ink, Osc.InkFaint, slide.At), back), rim)) g.DrawPath(n1, p);
            float z = d * (float)(0.8 + 0.2 * slide.At), cx = s.X + 3 * k + d / 2 + (float)slide.At * (w - d - 6 * k), cy = s.Y + h / 2; using (SolidBrush b = new SolidBrush(Dim(Osc.Mix(Osc.OnInk, Osc.InkSoft, slide.At), back))) g.FillEllipse(b, cx - z / 2, cy - z / 2, z, z);
        }
        float t = right - x - (Kind == Is.Switch ? 46 * k : 28 * k), n = OscText.Line(Say.Name) * k, m = Note == "" ? 0 : OscText.Line(Say.Note) * k, y = r.Y + (r.Height - n - m) / 2; OscText.Draw(g, Name, Say.Name, k, Dim(Osc.Ink, back), new RectangleF(x, y, t, n), -1); if (Note != "") OscText.Draw(g, Note, Say.Note, k, Dim(Osc.InkSoft, back), new RectangleF(x, y + n, t, m), -1);
    }
}

/// Two or three to choose from, side by side
class PickPart : Part {
    public string[] Words = { }; public int Chosen; public Action<int> Changed; readonly Glide slide = new Glide(0); bool ready; int hot = -1;
    public override float Height(float w) { return Osc.ButtonSize - 4; }
    public override bool CanFocus { get { return true; } }
    public override AccessibleRole Role { get { return AccessibleRole.ComboBox; } }
    public override string Value { get { return Chosen >= 0 && Chosen < Words.Length ? Words[Chosen] : ""; } }
    int Which(PointF p) { return Math.Max(0, Math.Min(Words.Length - 1, (int)((p.X - At.X) / At.Width * Words.Length))); }
    void Put(int i) { if (i == Chosen || i < 0 || i >= Words.Length) return; Chosen = i; if (Changed != null) Changed(i); On.Tell(this); On.Wake(); }
    public override void Up(PointF p, bool inside) { if (inside) Put(Which(p)); }
    public override bool Key(Keys k) { if (k == Keys.Left || k == Keys.Up) Put(Chosen - 1); else if (k == Keys.Right || k == Keys.Down) Put(Chosen + 1); else return false; return true; }
    public override bool Step(double ms) { if (!ready) { ready = true; slide.Set(Chosen); } hot = On.Hot == this ? Which(On.Mouse) : -1; slide.Go(Chosen, On.Still ? 1 : Osc.MoveMs, Osc.Both); return slide.Step(ms) | base.Step(ms); }
    public override void Paint(Graphics g, float k) {
        RectangleF r = Px(k); if (Words.Length == 0) return; float w = (r.Width - 6 * k) / Words.Length, R = Osc.BarRadius * k; Fill(g, r, R, Osc.Well); Fill(g, new RectangleF(r.X + 3 * k + (float)slide.At * w, r.Y + 3 * k, w, r.Height - 6 * k), R - 3 * k, Osc.Chosen);
        for (int i = 0; i < Words.Length; i++) OscText.Draw(g, Words[i], Say.Note, k, Dim(Osc.Mix(Osc.Ink, Osc.InkSoft, Math.Max(i == hot ? over.At : 0, 1 - Math.Min(1, Math.Abs(slide.At - i)))), Osc.Well), new RectangleF(r.X + 3 * k + i * w + 4 * k, r.Y, w - 8 * k, r.Height), 0);
    }
}

/// The drawn name
class NamePart : Part {
    public float Tall = 20;
    public NamePart() { Name = "ZoscSync"; }
    public override float Height(float w) { return Tall; }
    public override AccessibleRole Role { get { return AccessibleRole.Graphic; } }
    public override void Paint(Graphics g, float k) { RectangleF r = Px(k); OscName.Draw(g, Osc.Ink, Osc.Ink, r.X, r.Y, Tall * k, false); }
}

/// Something of your own: a QR code, say
class DrawnPart : Part {
    readonly float height; readonly Action<Graphics, RectangleF, float> how;
    public DrawnPart(float height, Action<Graphics, RectangleF, float> how) { this.height = height; this.how = how; }
    public override float Height(float w) { return height; }
    public override AccessibleRole Role { get { return AccessibleRole.Graphic; } }
    public override void Paint(Graphics g, float k) { how(g, Px(k), k); }
}

/// Holds the parts, draws them, passes on mouse and keys, and runs the clock while something moves
class OscSurface : Control {
    public readonly List<Part> Parts = new List<Part>(); public SyncDisc Disc; public float Zoom = 1; public bool Still; public Part Hot, Pressed; public PointF Mouse; Part focus; bool byKey; readonly ToolTip tip = new ToolTip { InitialDelay = 500 }; string tipText = "";
    volatile bool awake; bool pending; long last;

    public OscSurface() { SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw | ControlStyles.Selectable, true); TabStop = true; AccessibleRole = AccessibleRole.Client; }

    /// Puts parts under each other from y on, with the margin left and right. Numbers are gaps. Several rows in a row become one card. Two buttons in an array stand side by side
    public float Stack(float y, params object[] items) {
        Parts.Clear(); Hot = Pressed = null; float x = Osc.MarginSize, w = Width / Zoom - 2 * Osc.MarginSize; RowPart before = null;
        foreach (object o in items) {
            if (o == null) continue; Part[] side = o as Part[]; if (o is int || o is float || o is double) { y += Convert.ToSingle(o); before = null; continue; }
            if (side != null) { float each = (w - 8 * (side.Length - 1)) / side.Length, h = 0; for (int i = 0; i < side.Length; i++) { side[i].At = new RectangleF(x + i * (each + 8), y, each, side[i].Height(each)); h = Math.Max(h, side[i].At.Height); Add(side[i]); } y += h; before = null; continue; }
            Part p = (Part)o; if (!p.Visible) continue; p.At = new RectangleF(x, y, w, p.Height(w)); y += p.At.Height; BarsPart all = p as BarsPart; if (all != null) { all.On = this; foreach (Part q in all.Inside()) Add(q); before = null; continue; } Add(p); RowPart row = p as RowPart; if (row != null) { row.First = before == null; row.Last = true; if (before != null) before.Last = false; } before = row; SongPart s = p as SongPart; if (s != null) { s.Place(); Add(s.Back); Add(s.Play); Add(s.Skip); }
        }
        if (focus != null && !Parts.Contains(focus)) focus = null; Wake(); return y;
    }
    public void Add(Part p) { p.On = this; Parts.Add(p); p.Step(1e6); p.Step(1e6); }
    /// In the corner of the page, over the rest
    public KeyPart Corner(string name, string[] icon, bool left, float y, Action click) { KeyPart p = new KeyPart { Name = name, Icon = icon, Click = click }; p.At = new RectangleF(left ? Osc.MarginSize - 7 : Width / Zoom - Osc.MarginSize - 25, y, 32, 32); Add(p); return p; }

    /// The top of a page one can go back from: an arrow and what the page is called. Start Stack at 56 and call this after it
    public void Heading(string title, string backName, Action back) { Corner(backName, OscIcons.Back, true, 14, back); Add(new TextPart(title) { Kind = Say.Title, At = new RectangleF(Osc.MarginSize + 28, 14 + (32 - OscText.Line(Say.Title)) / 2, Width / Zoom - 2 * Osc.MarginSize - 28, OscText.Line(Say.Title)) }); }

    // ---- the clock: one step per picture the screen shows, asleep when nothing moves
    [DllImport("dwmapi.dll")] static extern int DwmFlush();
    public void Wake() { if (awake || !IsHandleCreated || !Visible) { Invalidate(); return; } awake = true; last = 0; new Thread(delegate() { while (awake) { int e = 1; try { e = DwmFlush(); } catch (DllNotFoundException) { } if (e != 0) Thread.Sleep(15); if (!pending && awake) { pending = true; try { BeginInvoke((Action)Tick); } catch (InvalidOperationException) { awake = false; } } } }) { IsBackground = true, Name = "OscSurface" }.Start(); }
    void Tick() { long now = System.Diagnostics.Stopwatch.GetTimestamp(); double ms = last == 0 ? 1000.0 / 60 : (now - last) * 1000.0 / System.Diagnostics.Stopwatch.Frequency; last = now; pending = false; if (!Visible || !Step(ms)) awake = false; Invalidate(); Update(); }
    /// true while something moves
    public bool Step(double ms) { bool more = false; if (Disc != null) { Disc.Step(ms); more = !Disc.Asleep; } foreach (Part p in Parts.ToArray()) more |= p.Step(ms); return more; }
    protected override void OnHandleDestroyed(EventArgs e) { awake = false; base.OnHandleDestroyed(e); }
    protected override void OnVisibleChanged(EventArgs e) { base.OnVisibleChanged(e); if (Visible) Wake(); }

    protected override void OnPaint(PaintEventArgs e) { Draw(e.Graphics); }
    /// Also draws into a picture, for looking at a page without opening a window
    public void Draw(Graphics g) {
        g.Clear(Osc.Ground); g.SmoothingMode = SmoothingMode.AntiAlias; g.PixelOffsetMode = PixelOffsetMode.HighQuality; foreach (Part p in Parts) if (p.Visible) p.Paint(g, Zoom);
        if (focus != null && byKey && Focused && focus.Live) { RectangleF r = focus.At; r = new RectangleF(r.X * Zoom, r.Y * Zoom, r.Width * Zoom, r.Height * Zoom); r.Inflate(3 * Zoom, 3 * Zoom); using (GraphicsPath p = Part.Round(r, (focus.Corner + 3) * Zoom)) using (Pen n = new Pen(Osc.Ink, Osc.FocusStroke * Zoom)) g.DrawPath(n, p); }
    }

    // ---- mouse
    PointF Un(Point p) { return new PointF(p.X / Zoom, p.Y / Zoom); }
    Part Find(PointF p) { for (int i = Parts.Count - 1; i >= 0; i--) if (Parts[i].Live && Parts[i].Hit(p)) return Parts[i]; return null; }
    protected override void OnMouseMove(MouseEventArgs e) {
        Mouse = Un(e.Location); if (Pressed != null) Pressed.Drag(Mouse); Part h = Pressed != null ? (Pressed.Hit(Mouse) ? Pressed : null) : Find(Mouse); Cursor = (Pressed ?? h) == null ? Cursors.Default : (Pressed ?? h).Cursor;
        string t = h is KeyPart ? h.Name : ""; if (t != tipText) { tipText = t; tip.SetToolTip(this, t); } if (h != Hot || h is PickPart) { Hot = h; Wake(); }
    }
    protected override void OnMouseLeave(EventArgs e) { if (Pressed == null && Hot != null) { Hot = null; Wake(); } }
    protected override void OnMouseDown(MouseEventArgs e) { Focus(); byKey = false; if (e.Button != MouseButtons.Left) return; Mouse = Un(e.Location); Pressed = Hot = Find(Mouse); if (Pressed != null) { focus = Pressed; Capture = true; Pressed.Down(Mouse); } Wake(); }
    protected override void OnMouseUp(MouseEventArgs e) { Part p = Pressed; if (p == null || e.Button != MouseButtons.Left) return; Pressed = null; Capture = false; Mouse = Un(e.Location); p.Up(Mouse, p.Hit(Mouse)); Hot = Find(Mouse); Wake(); }
    protected override void OnMouseCaptureChanged(EventArgs e) { if (Pressed != null && !Capture) { Part p = Pressed; Pressed = null; p.Up(Mouse, false); Wake(); } }
    protected override void OnMouseWheel(MouseEventArgs e) { Part p = Find(Un(e.Location)); if (p != null) p.Wheel(Math.Sign(e.Delta)); }

    // ---- keyboard
    protected override bool IsInputKey(Keys k) { k &= Keys.KeyCode; return k == Keys.Left || k == Keys.Right || k == Keys.Up || k == Keys.Down || base.IsInputKey(k); }
    protected override bool ProcessDialogKey(Keys k) { if ((k & Keys.KeyCode) != Keys.Tab || (k & (Keys.Control | Keys.Alt)) != 0) return base.ProcessDialogKey(k); Jump((k & Keys.Shift) != 0 ? -1 : 1); return true; }
    void Jump(int d) { List<Part> l = Parts.FindAll(delegate(Part p) { return p.Live; }); if (l.Count == 0) return; int i = focus == null ? (d > 0 ? -1 : 0) : l.IndexOf(focus); Look(l[((i + d) % l.Count + l.Count) % l.Count]); }
    /// Puts the keyboard on a part, as after opening a dialog
    public void Look(Part p) { focus = p; byKey = true; int i = Parts.IndexOf(p); if (i >= 0 && IsHandleCreated) AccessibilityNotifyClients(AccessibleEvents.Focus, i); Invalidate(); }
    protected override void OnKeyDown(KeyEventArgs e) { byKey = true; if (focus != null && focus.Live && focus.Key(e.KeyCode)) { e.Handled = e.SuppressKeyPress = true; Wake(); } else base.OnKeyDown(e); }
    protected override void OnGotFocus(EventArgs e) { base.OnGotFocus(e); Invalidate(); }
    protected override void OnLostFocus(EventArgs e) { base.OnLostFocus(e); Invalidate(); }

    // ---- screen readers
    public void Tell(Part p) { int i = Parts.IndexOf(p); if (i >= 0 && IsHandleCreated) AccessibilityNotifyClients(p.Role == AccessibleRole.CheckButton ? AccessibleEvents.StateChange : AccessibleEvents.ValueChange, i); }
    protected override AccessibleObject CreateAccessibilityInstance() { return new Reader(this); }
    class Reader : ControlAccessibleObject {
        readonly OscSurface s; public Reader(OscSurface s) : base(s) { this.s = s; }
        public override int GetChildCount() { return s.Parts.Count; }
        public override AccessibleObject GetChild(int i) { return i >= 0 && i < s.Parts.Count ? new One(s, s.Parts[i], this) : null; }
        public override AccessibleObject GetFocused() { if (s.focus != null && s.Focused) return new One(s, s.focus, this); return this; }
        public override AccessibleObject HitTest(int x, int y) { PointF p = s.Un(s.PointToClient(new Point(x, y))); for (int i = s.Parts.Count - 1; i >= 0; i--) if (s.Parts[i].Hit(p)) return new One(s, s.Parts[i], this); return this; }
    }
    class One : AccessibleObject {
        readonly OscSurface s; readonly Part p; readonly AccessibleObject up; public One(OscSurface s, Part p, AccessibleObject up) { this.s = s; this.p = p; this.up = up; }
        public override string Name { get { DiscPart d = p as DiscPart; return (d != null ? d.Title : p.Name).Replace('\n', ' '); } set { } }
        public override string Value { get { return (p.Value ?? "").Replace('\n', ' '); } set { } }
        public override AccessibleRole Role { get { return p.Role; } }
        public override AccessibleObject Parent { get { return up; } }
        public override Rectangle Bounds { get { RectangleF r = p.At; return s.RectangleToScreen(new Rectangle((int)(r.X * s.Zoom), (int)(r.Y * s.Zoom), (int)(r.Width * s.Zoom), (int)(r.Height * s.Zoom))); } }
        public override AccessibleStates State { get { AccessibleStates t = p.Enabled ? 0 : AccessibleStates.Unavailable; if (!p.Visible) t |= AccessibleStates.Invisible; if (p.CanFocus) t |= AccessibleStates.Focusable; if (s.focus == p && s.Focused) t |= AccessibleStates.Focused; if (p.Ticked) t |= AccessibleStates.Checked; return t; } }
        public override string DefaultAction { get { return p.CanFocus ? "Press" : null; } }
        public override void DoDefaultAction() { if (p.Live) { p.Key(Keys.Enter); s.Wake(); } }
        public override void Select(AccessibleSelection f) { if (p.CanFocus) { s.Focus(); s.Look(p); } }
    }
}

/// A window with nothing in it but a page. Follows light and dark, high resolution and the setting for less motion
class OscForm : Form {
    public readonly OscSurface Page = new OscSurface(); readonly float wide;
    /// Called after light turned dark or the other way round, for a tray icon perhaps
    public Action Turned;
    public OscForm(string title, float width) {
        wide = width; Text = title; FormBorderStyle = FormBorderStyle.FixedSingle; MaximizeBox = false; StartPosition = FormStartPosition.CenterScreen; AutoScaleMode = AutoScaleMode.None; Look(); Page.Dock = DockStyle.Fill; Controls.Add(Page); Page.Still = Still;
        using (Graphics g = Graphics.FromHwnd(IntPtr.Zero)) Page.Zoom = g.DpiX / 96f; Tall(200); Microsoft.Win32.SystemEvents.UserPreferenceChanged += Changed; Disposed += delegate { Microsoft.Win32.SystemEvents.UserPreferenceChanged -= Changed; };
    }
    /// How high the page is, as Stack said. Leaves the margin under it
    public void Tall(float bottom) { ClientSize = new Size((int)Math.Round(wide * Page.Zoom), (int)Math.Round((bottom + Osc.MarginSize) * Page.Zoom)); Page.Size = ClientSize; }

    void Changed(object s, Microsoft.Win32.UserPreferenceChangedEventArgs e) { if (IsHandleCreated) try { BeginInvoke((Action)delegate { Page.Still = Still; if (Osc.Dark == SystemDark) return; Look(); Bar(); Page.Invalidate(); if (Turned != null) Turned(); }); } catch (InvalidOperationException) { } }
    void Look() { Osc.Dark = SystemDark; BackColor = Osc.Ground; ForeColor = Osc.Ink; }
    public static bool SystemDark { get { try { object v = Microsoft.Win32.Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme", 1); return v is int && (int)v == 0; } catch { return false; } } }
    [DllImport("user32.dll")] static extern bool SystemParametersInfo(int what, int a, ref int value, int b);
    /// The reader turned animations off
    public static bool Still { get { int on = 1; try { return SystemParametersInfo(0x1042, 0, ref on, 0) && on == 0; } catch { return false; } } }

    [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr w, int what, ref int value, int size);
    protected override void OnHandleCreated(EventArgs e) { base.OnHandleCreated(e); Bar(); }
    /// The title bar in the color of the page. Windows 10 only knows light and dark, and older ones ignore it
    void Bar() { try { int dark = Osc.Dark ? 1 : 0, back = Rgb(Osc.Ground), ink = Rgb(Osc.Ink); if (DwmSetWindowAttribute(Handle, 20, ref dark, 4) != 0) DwmSetWindowAttribute(Handle, 19, ref dark, 4); DwmSetWindowAttribute(Handle, 35, ref back, 4); DwmSetWindowAttribute(Handle, 36, ref ink, 4); } catch (DllNotFoundException) { } catch (EntryPointNotFoundException) { } }
    static int Rgb(Color c) { return c.R | c.G << 8 | c.B << 16; }
    /// Moved to a screen with another resolution
    protected override void WndProc(ref Message m) { if (m.Msg == 0x02E0) { float z = (m.WParam.ToInt32() & 0xFFFF) / 96f; if (z > 0 && z != Page.Zoom) { float h = ClientSize.Height / Page.Zoom; Page.Zoom = z; ClientSize = new Size((int)Math.Round(wide * z), (int)Math.Round(h * z)); Page.Invalidate(); } } base.WndProc(ref m); }
}

/// The small sign for the tray: three slices while not in sync, a whole disc when it is
static class OscTray {
    [DllImport("user32.dll")] static extern bool DestroyIcon(IntPtr h);
    /// light: the taskbar is light. Give the icon back with Dispose when it is replaced
    public static Icon Make(bool inSync, bool light) {
        int s = SystemInformation.SmallIconSize.Width; using (Bitmap b = new Bitmap(s, s)) { using (Graphics g = Graphics.FromImage(b)) { g.SmoothingMode = SmoothingMode.AntiAlias; g.PixelOffsetMode = PixelOffsetMode.HighQuality; OscIcons.Draw(g, inSync ? OscIcons.Insync : OscIcons.Apart, light ? Color.FromArgb(255, 24, 29, 27) : Color.FromArgb(255, 237, 237, 234), 0, 0, s); } IntPtr h = b.GetHicon(); try { using (Icon i = Icon.FromHandle(h)) return (Icon)i.Clone(); } finally { DestroyIcon(h); } }
    }
    public static bool LightTaskbar { get { try { object v = Microsoft.Win32.Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "SystemUsesLightTheme", 0); return v is int && (int)v == 1; } catch { return false; } } }
}
