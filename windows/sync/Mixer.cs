// 一路一条。喇叭只开关本路，点按和拖动以本次按下时各路的音量为准。
using System;
using System.Collections.Generic;
using System.Threading;

partial class Window {
    int pcRevision, podRevision;

    void BindMixer(params BarPart[] bars) {
        var group = new BarsPart(bars) { Linked = now.Linked, Name = Words.Link };
        both = group;
        group.Adjust = delegate(Dictionary<BarPart, int> levels, bool final) {
            if (group == both) AdjustMixer(levels, final);
        };
        both.Changed = delegate(bool on) {
            if (group != both) return;
            holdPick = Ms + 1500;
            Whisper(on ? Words.Linked : Words.Unlinked);
            Do("link " + (on ? 1 : 0));
            Apply(now);
        };
    }

    void MainGain(bool computer, int value) {
        int round = now.Round;
        int revision = computer ? Interlocked.Increment(ref pcRevision) : Interlocked.Increment(ref podRevision);
        Work.Post(delegate {
            if (round != currentRound() ||
                revision != (computer ? Thread.VolatileRead(ref pcRevision) : Thread.VolatileRead(ref podRevision))) return;
            Fault fault = Remote.Do((computer ? "speaker " : "podvol ") + value);
            if (fault != null) Later(delegate { if (round == now.Round) { holdBars = 0; Say(fault.Text); } });
        });
    }

    void AdjustMixer(Dictionary<BarPart, int> levels, bool final) {
        if (at != At.Main || choosing || now.Calibration == "running") return;
        bool speaker = now.UseSpeaker, homePod = now.UsePod;
        bool staged = false;
        holdBars = Ms + 350;
        foreach (var item in levels) {
            BarPart bar = item.Key;
            int value = item.Value;
            if (bar.With != both || !bar.Live) continue;
            bool on = value > 0, changed = bar.Volume != value;
            bar.Preview(value);
            // 手指经过零时不拆路由，抬手才一起提交两路主输出。
            if (!final && (!on || !bar.Selected || !changed)) continue;
            if (bar == pc || bar == pod) {
                if (on) MainGain(bar == pc, value);
                if (bar == pc) speaker = on;
                else homePod = on;
                continue;
            }
            foreach (var entry in receiverRows) {
                ReceiverRow row = entry.Value;
                if (row.Home != bar) continue;
                if (CanPreview) {
                    if (final && now.Round == currentRound()) { row.Draft = value; staged = true; }
                    break;
                }
                string id = entry.Key;
                if (on) SendReceiver(id, row, "rvol " + id + " " + value, true);
                if (final && on != bar.Selected) SendReceiver(id, row, "receiver " + id + (on ? " 1" : " 0"), false);
                break;
            }
        }
        if (final && (speaker != now.UseSpeaker || homePod != now.UsePod)) SetTargets(speaker, homePod);
        if (staged) Apply(now);
    }
}
