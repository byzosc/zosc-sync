// Several volumes that move together, all by the same amount, so the difference one has set stays. One that is quieter goes down to nothing and waits there; when the others come back up it follows at its old distance.
// They all stop where the first of them has to: at 100, or at the limit of the computer's speakers. Leave out what is muted or lost. The same in every language, checked with design/kit/test/together.txt
using System;

class Together {
    /// Where each one would be if nothing stopped it at the bottom
    public readonly double[] Want; readonly double[] tops;
    /// volumes, and how far each may go right now: its limit while it is below it, otherwise 100
    public Together(double[] volumes, double[] tops) { Want = (double[])volumes.Clone(); this.tops = tops; }
    /// Someone changed only this one
    public void Set(int i, double v) { Want[i] = v; }
    /// A finger takes hold of this one: it starts from what it shows
    public void Grab(int i) { Want[i] = Math.Max(0, Want[i]); }
    /// That finger wants it here. Gives back what each of them shows now
    public int[] Move(int i, double to) {
        double room = double.MaxValue; for (int j = 0; j < Want.Length; j++) room = Math.Min(room, tops[j] - Want[j]);
        double d = Math.Max(-Want[i], Math.Min(room, to - Want[i])); for (int j = 0; j < Want.Length; j++) Want[j] += d; return Shown;
    }
    public int[] Shown { get { int[] s = new int[Want.Length]; for (int j = 0; j < s.Length; j++) s[j] = (int)Math.Floor(Math.Max(0, Want[j]) + 0.5); return s; } }
}
