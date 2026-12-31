// The disc: one slice per speaker. Out of time the slices slip sideways, in sync they are one disc.
// Same sums as kit/web/sync-disc.js, checked against kit/vectors.txt. C# 5, needs OscTokens.cs.
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;

class SyncDisc {
    /// X: sideways, Share: of the height, Alpha: 0 while it is not there yet, Solid: 0 = only an outline, Alarm: 1 = the color of failure, Tone: 1 = the color of sync, Bar: how far its bar is pushed, in pixels at 96 dpi
    public class Slice { public double X, V, Share, ShareV, Alpha, Solid = 1, Alarm, Tone, Bar, Off, OffV; public bool Gone, Bad, Quiet, Held, Met; }
    /// Off: only the first one plays. Seek: looking for the other side. Knock: waiting for Allow. Drift: connecting. Lock: in sync. Fault: some are lost
    public enum Is { Off, Seek, Knock, Drift, Lock, Fault }

    public readonly List<Slice> Slices = new List<Slice>();
    public Is State = Is.Off;
    public double Time, Scale = 1, Pan, Gap = Osc.SlipGapApart;
    /// How loud it is right now, 0 to 1. Leave it at 0 when unknown
    public double Level;
    /// Called once, on the very frame the last slice meets the first one
    public Action OnLock;
    /// Called with i when a single slice has caught up with a disc that was in sync already
    public Action<int> OnJoin;
    readonly bool still; bool done; Slice lead; double side = -1, since, pull = -1, gapV, rows, rowsV, panV, hit, hitFrom, hitTo, hitAt = -1e9, breath;

    /// n: how many speakers. still: the reader asked for less motion
    public SyncDisc(int n, bool still) { this.still = still; for (int i = 0; i < n; i++) { Slices.Add(New(Rest(i, n), 1)); if (i > 0) Slices[i].Solid = 0; } }

    static Slice New(double x, double share) { return new Slice { X = x, Share = share, Alpha = share }; }
    static double Rest(int i, int n) { double[] r = Osc.SlipRest[Math.Max(0, Math.Min(n, Osc.SlipRest.Length) - 1)]; return r[i % r.Length]; }
    List<Slice> Live() { return Slices.FindAll(delegate(Slice s) { return !s.Gone; }); }
    static bool IsGood(Slice s) { return !s.Gone && !s.Bad; }
    int Good { get { return Slices.FindAll(IsGood).Count; } }
    /// In sync: at least two are together
    public bool InSync { get { return done; } }
    /// How many speakers there are
    public int Count { get { return Live().Count; } }
    /// The color of the brightest slice, for a place that has room for one color only
    public double Tone { get { double t = 0; foreach (Slice s in Slices) t = Math.Max(t, s.Tone); return t; } }

    /// lost: only for Fault, which ones, by their place in the list (none given: all of them). The others stay as they are: in sync if they were.
    /// Say what is, as often as you like. After Fault 1 2, Fault 2 means that 1 is back, and Lock that both are
    public void Set(Is state, params int[] lost) {
        List<Slice> live = Live(); Is old = State;
        if (state == Is.Fault) {
            bool all = lost.Length == 0 || Array.IndexOf(lost, -1) >= 0, news = state != old;
            for (int i = 0; i < live.Count; i++) { bool bad = all || Array.IndexOf(lost, i) >= 0; if (bad != live[i].Bad) { live[i].Bad = bad; live[i].Held = live[i].Met = false; news = true; } }
            if (!news) return;
            if (old == Is.Lock && pull < 0) pull = Time; // it was about to happen: the ones that are there do it now
            if (state != old) { Apart(); since = Time; State = state; }
            done = done && Good > 1;
        } else if (state == old) return;
        else if (state == Is.Lock && old == Is.Fault && pull >= 0) { State = state; if (!done) pull = Time; foreach (Slice s in live) if (s.Bad) s.Bad = s.Held = s.Met = false; }
        else {
            if (state != Is.Drift && state != Is.Lock) Apart();
            if (live.Count > 0) side = live[0].X + live[0].V * 0.12 > 0 ? 1 : -1; // the way it is going anyhow
            State = state; since = Time; pull = -1; done = false; lead = null; foreach (Slice s in live) s.Bad = s.Held = s.Met = false;
        }
        if (still) Settle();
    }
    /// The same, but it stands there at once: for a window that opens while everything has been in sync for long. Nothing moves, nobody is told
    public void Place(Is state, params int[] lost) { Action a = OnLock; Action<int> b = OnJoin; OnLock = null; OnJoin = null; Set(state, lost); Settle(); foreach (Slice s in Slices) s.Tone = ColorOf(s); OnLock = a; OnJoin = b; }
    /// A speaker joins at place i among those that are there, or at the end: it comes in from the right, late, and falls into step.
    /// In sync, call it when the host says that the new one is in step; until then only its bar is there, and says so
    public void Add(int i = int.MaxValue) { List<Slice> l = Live(); Slices.Insert(i < l.Count ? Slices.IndexOf(l[Math.Max(0, i)]) : Slices.Count, New(Osc.SlipEnterFrom, 0)); if (still) Settle(); }
    /// Speaker i leaves: its slice slides out to the right, the others close up. With nobody left to be in sync with, the disc is off
    public void Remove(int i) {
        List<Slice> l = Live(); if (i < 0 || i >= l.Count) return; l[i].Gone = true; int good = Good; bool bad = l.Count - 1 > good;
        if (good < 2) done = false;
        if (!bad && good < 2 && (State == Is.Fault || State == Is.Lock || State == Is.Drift)) Set(Is.Off);
        else if (!bad && State == Is.Fault) Set(pull >= 0 ? Is.Lock : Is.Drift);
        if (still) Settle();
    }
    /// As many speakers as this: more come in at the end, the last ones leave
    public void Resize(int n) { while (Count < n) Add(); while (Count > n) Remove(Count - 1); }
    /// Speaker i is muted: its slice stays in its place, but without color, like its bar
    public void Mute(int i, bool on) { List<Slice> l = Live(); if (i >= 0 && i < l.Count) l[i].Quiet = on; }
    /// Next song (1) gives way to the left, previous (-1) to the right, with the words. In sync everything moves at once
    public void Nudge(int dir) { if (!still) panV -= dir * Osc.SlipNudge; }

    /// Leaving the swing: every bar goes on from where it is, as fast as it was
    void Apart() { foreach (Slice s in Slices) { s.OffV += (s.V * rows + s.X * rowsV) * Osc.SlipRow; s.Off = s.Bar; } rows = rowsV = 0; }
    double Target(Slice s, int i, int n) {
        double t = Time - since, rest = Rest(i, n); bool last = n > 1 && i == n - 1;
        switch (State) {
            case Is.Seek: return last ? Osc.SlipSeekSwing * Math.Cos(2 * Math.PI * t / Osc.SlipSeekPeriod) : rest;
            case Is.Knock: { double p = t % Osc.SlipKnockPeriod; if (last) foreach (double a in Osc.SlipKnockAt) if (p >= a && p < a + Osc.SlipKnockFor) return Osc.SlipKnockTo; return rest; }
            case Is.Drift: return Osc.SlipDriftSwing * Math.Sign(rest) * Math.Cos(2 * Math.PI * t / Osc.SlipPeriod[i % Osc.SlipPeriod.Length]);
            case Is.Lock: return n < 2 ? 0 : Osc.SlipDriftSwing * side * (i > 0 ? -Osc.SlipWind[(i - 1) % Osc.SlipWind.Length] : 1); // before they fall into step: the first on one side, the others on the other
            case Is.Fault: return Osc.SlipFault * ((s.Bad ? 1 : 0) - (n - Good) / (double)n); // the picture as a whole stays in the middle
            default: return rest;
        }
    }
    /// Not playing along, not found yet, or lost: only its outline
    double SolidOf(Slice s, int i, int n) { return s.Bad || State == Is.Off && i > 0 || State == Is.Seek && n > 1 && i == n - 1 ? 0 : 1; }
    double ColorOf(Slice s) { return done && !s.Bad && !s.Gone && !s.Quiet && (s.Met || s == lead) ? 1 : 0; }
    double Loud { get { foreach (Slice s in Slices) if (ColorOf(s) > 0) return Level; return 0; } }
    void Swell(double to) { hitFrom = hit; hitTo = to; hitAt = Time; }

    /// No swinging, no springs: everything goes where it would come to rest
    void Settle() {
        Slices.RemoveAll(delegate(Slice s) { return s.Gone; }); int n = Slices.Count; bool was = done, locked = State == Is.Lock; if (locked && pull < 0) pull = Time;
        bool pulled = pull >= 0; if (!pulled || lead == null || lead.Gone || lead.Bad) lead = pulled ? Slices.Find(IsGood) : null; done = pulled && Good > 1; List<int> came = new List<int>();
        for (int i = 0; i < n; i++) {
            Slice s = Slices[i]; if (was && done && !s.Bad && !s.Met && s != lead) came.Add(i); s.Held = s.Met = pulled && !s.Bad; s.X = locked ? 0 : State == Is.Fault ? Target(s, i, n) : Rest(i, n);
            s.V = s.ShareV = s.Off = s.OffV = s.Bar = 0; s.Share = s.Alpha = 1; s.Solid = SolidOf(s, i, n); s.Alarm = s.Bad ? 1 : 0;
        }
        Gap = done ? Osc.SlipGapLocked : Osc.SlipGapApart; gapV = rows = rowsV = Pan = panV = hit = breath = 0; hitAt = -1e9; Scale = 1;
        if (done && !was) { if (OnLock != null) OnLock(); } else if (OnJoin != null) foreach (int i in came) OnJoin(i);
    }

    /// One step of a damped spring, exact for any dt (seconds), so a slow screen ends up in the same place as a fast one
    public static void Spring(ref double x, ref double v, double to, double dt, double response, double damping) {
        double w = 2 * Math.PI / response, d = x - to;
        if (damping < 1) {
            double q = w * Math.Sqrt(1 - damping * damping), e = Math.Exp(-damping * w * dt), c = Math.Cos(q * dt), s = Math.Sin(q * dt), b = (v + damping * w * d) / q;
            x = to + e * (d * c + b * s); v = e * ((b * q - damping * w * d) * c - (d * q + damping * w * b) * s); return;
        }
        double k = v + w * d, f = Math.Exp(-w * dt); x = to + (d + k * dt) * f; v = (k - w * (d + k * dt)) * f;
    }
    static void Follow(ref double x, ref double v, double to, double dt) { Spring(ref x, ref v, to, dt, Osc.FollowResponse, Osc.FollowDamping); }
    static double Go(double a, double b, double ms, double over) { return a + Math.Max(-ms / over, Math.Min(ms / over, b - a)); }
    static double Out(double u) { return 1 - Math.Pow(1 - u, 3); }
    void Light(double ms) { foreach (Slice s in Slices) { double c = ColorOf(s); s.Tone = Go(s.Tone, c, ms, c > 0 && !still ? Osc.SlipLightUp : Osc.QuickMs); } }

    /// Move on by ms. Call once per frame
    public void Step(double ms) {
        ms = Math.Min(ms, 64); Time += ms; double dt = ms / 1000; if (still) { Light(ms); return; }
        List<Slice> live = Live(); int n = live.Count, waiting = 0; double t = Time - since; bool locked = State == Is.Lock;

        // The first slice leads. It swings out to one side, the others to the other, then they fall into step with it one by one
        if (lead != null && (lead.Gone || lead.Bad)) lead = null;
        if (locked && pull < 0 && (n < 2 || t >= Osc.SlipWindUp)) pull = Time;
        bool pulled = pull >= 0; if (pulled && lead == null) lead = live.Find(delegate(Slice s) { return s.Met && !s.Bad; }) ?? live.Find(IsGood);
        Slice first = pulled ? lead : null; double x0 = first != null ? first.X : 0, v0 = first != null ? first.V : 0;
        if (first != null) { if (locked) Spring(ref first.X, ref first.V, 0, dt, Osc.SettleResponse, Osc.SettleDamping); else Follow(ref first.X, ref first.V, Target(first, live.IndexOf(first), n), dt); }
        foreach (Slice s in Slices) {
            int i = live.IndexOf(s);
            if (s.Gone) { Follow(ref s.X, ref s.V, Osc.SlipEnterFrom, dt); s.Alpha = Go(s.Alpha, 0, ms, Osc.QuickMs); }
            else {
                if (s != first) {
                    if (first != null && !s.Held && !s.Bad && Time - pull >= (done ? 0 : i - 1) * Osc.SlipStagger) s.Held = true;
                    if (s.Held) {
                        double r0 = s.X - x0, r = r0, rv = s.V - v0; Spring(ref r, ref rv, 0, dt, Osc.LockResponse, Osc.LockDamping); s.X = first.X + r; s.V = first.V + rv;
                        if (!s.Met) { if (r0 * r > 0 && Math.Abs(r) > Osc.SlipMet) waiting++; else { s.Met = true; if (done) { Swell(Osc.SlipHitJoin); if (OnJoin != null) OnJoin(i); } } }
                    } else {
                        if (!s.Bad) waiting++; double to = State == Is.Off && t < i * Osc.SlipStagger ? s.X : Target(s, i, n);
                        if (State == Is.Knock) Spring(ref s.X, ref s.V, to, dt, Osc.TouchResponse, Osc.TouchDamping); else Follow(ref s.X, ref s.V, to, dt);
                    }
                }
                s.Alpha = Go(s.Alpha, 1, ms, Osc.QuickMs); s.Solid = Go(s.Solid, SolidOf(s, i, n), ms, Osc.QuickMs);
            }
            Follow(ref s.Share, ref s.ShareV, s.Gone ? 0 : 1, dt); s.Alarm = Go(s.Alarm, s.Bad ? 1 : 0, ms, Osc.QuickMs);
        }
        if (pulled && !done && waiting == 0 && Good > 1) { done = true; Swell(1); if (OnLock != null) OnLock(); }
        Slices.RemoveAll(delegate(Slice s) { return s.Gone && s.Share < 0.01; }); Light(ms);
        Spring(ref Gap, ref gapV, done ? Osc.SlipGapLocked : Osc.SlipGapApart, dt, Osc.LockResponse, Osc.LockDamping);
        // Bars and slices move as one while they swing
        if (locked || State == Is.Drift) Follow(ref rows, ref rowsV, 1, dt);
        foreach (Slice s in Slices) { Follow(ref s.Off, ref s.OffV, 0, dt); s.Bar = s.X * rows * Osc.SlipRow + s.Off; }
        Spring(ref Pan, ref panV, 0, dt, Osc.TouchResponse, Osc.TouchDamping);
        double loud = Loud; breath = Go(breath, loud, ms, loud > breath ? Osc.SlipBreathUp : Osc.SlipBreathDown);
        double h = Time - hitAt; hit = h < Osc.SlipHitUp ? hitFrom + (hitTo - hitFrom) * Out(h / Osc.SlipHitUp) : h < Osc.SlipHitUp + Osc.SlipHitDown ? hitTo * (1 - Out((h - Osc.SlipHitUp) / Osc.SlipHitDown)) : 0;
        Scale = 1 + (Osc.SlipHitScale - 1) * hit + Osc.SlipBreath * breath;
    }

    /// How far bar i in the list is pushed sideways, in pixels at 96 dpi
    public double Row(int i) { List<Slice> l = Live(); return i >= 0 && i < l.Count ? l[i].Bar : 0; }
    /// How far bar i has taken on the color of sync, 0 to 1. Mix the bar's colors with it and it lights up in the same frame as its slice
    public double Lit(int i) { List<Slice> l = Live(); return i >= 0 && i < l.Count ? l[i].Tone : 0; }

    static bool Near(double a, double b) { return Math.Abs(a - b) < 5e-4; }
    /// Nothing moves and nothing will until someone calls Set, Add, Remove, Mute, Nudge or changes Level: stop drawing
    public bool Asleep { get {
        foreach (Slice s in Slices) if (!Near(s.Tone, ColorOf(s))) return false; if (still) return true;
        List<Slice> l = Live(); int n = l.Count; bool locked = State == Is.Lock;
        if (n > 1 && (State == Is.Seek || State == Is.Knock || State == Is.Drift) || (locked || pull >= 0) && !done && Good > 1) return false;
        if (Slices.Count != n || !Near(breath, Loud) || hit != 0 || Time - hitAt <= Osc.SlipHitUp + Osc.SlipHitDown || !Near(Pan, 0) || !Near(panV, 0) || !Near(Gap, done ? Osc.SlipGapLocked : Osc.SlipGapApart) || !Near(gapV, 0) || !Near(rowsV, 0)) return false;
        for (int i = 0; i < n; i++) { Slice s = l[i]; if (!Near(s.V, 0) || !Near(s.X, locked ? 0 : Target(s, i, n)) || !Near(s.Share, 1) || !Near(s.ShareV, 0) || !Near(s.Alpha, 1) || !Near(s.Solid, SolidOf(s, i, n)) || !Near(s.Alarm, s.Bad ? 1 : 0) || !Near(s.Off, 0) || !Near(s.OffV, 0)) return false; }
        return true;
    } }

    /// The cut between two slices in a disc of d pixels, px pixels to one at 96 dpi. Never thinner than a visible line while they are apart; in sync it is a hair, and in a tiny disc gone
    public double Cut(double d, double px) { double apart = Math.Max(0, Math.Min(1, (Gap - Osc.SlipGapLocked) / (Osc.SlipGapApart - Osc.SlipGapLocked))); return Math.Max(Osc.SlipGapMin * px * apart, Math.Max(Gap * d, 0)); }

    /// Draws it around (cx, cy), d pixels wide. rest and sync are normally Osc.Rest and Osc.Sync; in a tray icon both are the one color there is. px: how many pixels stand for one at 96 dpi
    public void Draw(Graphics g, float cx, float cy, float d, Color rest, Color sync, double px = 1) {
        SmoothingMode was = g.SmoothingMode; PixelOffsetMode po = g.PixelOffsetMode; g.SmoothingMode = SmoothingMode.AntiAlias; g.PixelOffsetMode = PixelOffsetMode.HighQuality;
        double R = d * Scale / 2, sum = 0, gap = Cut(d, px) * Scale / 2, y = -R, line = Math.Max(Osc.SlipOutlineMin * px, Osc.SlipOutline * d) * Scale; foreach (Slice s in Slices) sum += s.Share;
        for (int i = 0; i < Slices.Count; i++) {
            Slice s = Slices[i]; double y0 = i > 0 ? y + gap : y; y += 2 * R * s.Share / (sum == 0 ? 1 : sum); double y1 = i < Slices.Count - 1 ? y - gap : y; if (y1 <= y0) continue;
            Color c = Osc.Mix(Osc.Alert, Osc.Mix(sync, rest, s.Tone), s.Alarm); double x = cx + (s.X + Pan) * d * Scale;
            if (s.Solid > 0) using (GraphicsPath p = Shape(x, cy, R, y0, y1)) using (SolidBrush b = new SolidBrush(Fade(c, s.Alpha * s.Solid))) g.FillPath(b, p);
            if (s.Solid < 1 && y1 - y0 > line) using (GraphicsPath p = Shape(x, cy, R - line / 2, y0 + line / 2, y1 - line / 2)) using (Pen n = new Pen(Fade(c, s.Alpha), (float)line)) { n.LineJoin = LineJoin.Miter; g.DrawPath(n, p); }
        }
        g.SmoothingMode = was; g.PixelOffsetMode = po;
    }
    static Color Fade(Color c, double a) { return Color.FromArgb((int)Math.Round(255 * Math.Max(0, Math.Min(1, a))), c); }
    /// The part of a circle between two heights
    static GraphicsPath Shape(double cx, double cy, double R, double y0, double y1) {
        double a = Math.Asin(Math.Max(-1, Math.Min(1, y0 / R))) * 180 / Math.PI, b = Math.Asin(Math.Max(-1, Math.Min(1, y1 / R))) * 180 / Math.PI;
        GraphicsPath p = new GraphicsPath(); RectangleF r = new RectangleF((float)(cx - R), (float)(cy - R), (float)(2 * R), (float)(2 * R)); p.AddArc(r, (float)a, (float)(b - a)); p.AddArc(r, (float)(180 - b), (float)(b - a)); p.CloseFigure(); return p;
    }
}
