// Standalone process. Supply the saved mask from a previous run and the next choice.
// The real settings file, output devices, scheduler and desktop are never modified.
using System;

static class PrimaryTargets {
    static int Main(string[] args) {
        if (args.Length != 2) return 2;
        Store.UseTestProfile();
        if (args[0] != "new") Store.Set("primaryTargets", args[0]);
        int initial = args[0] == "new" ? 3 :
            args[0].Length == 1 && "0123".Contains(args[0]) ? int.Parse(args[0]) : 0;
        if (Sync.Targets != initial) return 3;
        if (Sync.Wanted || Sync.Current != null || Sync.Phase != "off") return 4;
        int next = int.Parse(args[1]);
        if (Sync.SetTargets((next & 1) != 0, (next & 2) != 0) != null) return 5;
        if (Sync.Targets != next || Sync.Wanted || Sync.Current != null || Sync.Phase != "off") return 6;
        if (Store.Get("primaryTargets", "") != next.ToString()) return 7;
        if (Remote.Do("targets 1 yes") == null || Sync.Targets != next ||
            Store.Get("primaryTargets", "") != next.ToString()) return 8;
        if (Receivers.Snapshot().Count != 0) return 9;
        Console.WriteLine(Store.Get("primaryTargets", ""));
        return 0;
    }
}
