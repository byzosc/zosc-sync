// Repeat identical packet arrival histories against a prior and current host.
// Built by compare_buffer.ps1. Uses neither wall time nor an audio device.
using System;

static class BufferComparison {
    const int Frames = 352, Rate = 44100;
    const double BlockMs = Frames * 1000.0 / Rate;

    sealed class Counts {
        public int Runs, ExtraGaps, FewerGaps, MorePadding, LessPadding, ExtraSkips, LagUp;
        public long OldFrames, NewFrames;

        public void Compare(int hz, int packet, int delay, int interval, int offset, bool varying) {
            var prior = new Earlier(hz, Rate, Frames);
            var next = new NetworkBuffer(hz, Rate, Frames);
            int begin = 2000 + offset, oldSkips = 0, newSkips = 0;
            double oldPosition = 0, position = 0;
            long previous = 0;
            // Six pauses. In the second suite vary the length by up to two
            // input packets either way while retaining the same mean cadence.
            for (int i = 1; i * BlockMs < begin + interval * 5 + 1200; i++) {
                int t = (int)(i * BlockMs);
                int stamp = t / packet * packet;
                if (stamp >= begin) {
                    int visit = (stamp - begin) / interval;
                    int phase = (stamp - begin) % interval;
                    int span = varying ? delay + ((visit * 3 + offset / packet) % 5 - 2) * packet : delay;
                    span = Math.Max(0, Math.Min(160, span));
                    if (visit < 6 && phase < span) stamp -= phase + packet;
                }
                long written = (long)Math.Round(stamp * (double)hz / 1000.0);
                if (written < previous) throw new Exception("Arrival time moved backwards");
                previous = written;
                double a, b, before = oldPosition;
                if (prior.Prepare(written, ref oldPosition, out a)) {
                    if (oldPosition != before) oldSkips++;
                    oldPosition += Frames * a;
                }
                before = position;
                if (next.Prepare(written, ref position, out b)) {
                    if (position != before) newSkips++;
                    if (Math.Floor(position + (Frames - 1) * b) + Ring.LookAhead >= written)
                        throw new Exception("Missing interpolation samples");
                    position += Frames * b;
                } else if (position != before) throw new Exception("Read advanced during silence");
            }
            Runs++;
            OldFrames += prior.PaddedFrames; NewFrames += next.PaddedFrames;
            if (next.Gaps > prior.Gaps) ExtraGaps++;
            if (next.Gaps < prior.Gaps) FewerGaps++;
            if (next.PaddedFrames > prior.PaddedFrames) MorePadding++;
            if (next.PaddedFrames < prior.PaddedFrames) LessPadding++;
            if (newSkips > oldSkips) ExtraSkips++;
            if (next.LagMs > prior.LagMs + 20) LagUp++;
        }
    }

    static int Main() {
        int result = 0;
        foreach (bool varying in new[] { false, true }) {
            var c = new Counts();
            foreach (int interval in new[] { 200, 400, 1000, 3000, 6000, 12000 })
            foreach (int rate in new[] { 8000, 44100, 48000, 192000 })
            foreach (int packet in new[] { 10, 20 })
            for (int delay = 20; delay <= 140; delay += packet)
            for (int offset = 0; offset < 80; offset += packet)
                c.Compare(rate, packet, delay, interval, offset, varying);
            Console.WriteLine("{0} runs={1} moreGaps={2} fewerGaps={3} morePad={4} lessPad={5} oldFrames={6} newFrames={7} extraSkips={8} endLagUp20ms={9}",
                varying ? "varying" : "fixed", c.Runs, c.ExtraGaps, c.FewerGaps, c.MorePadding, c.LessPadding,
                c.OldFrames, c.NewFrames, c.ExtraSkips, c.LagUp);
            if (c.ExtraGaps + c.MorePadding + c.ExtraSkips != 0) result = 1;
        }
        return result;
    }
}
