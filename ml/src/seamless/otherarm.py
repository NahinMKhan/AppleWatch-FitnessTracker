"""The other arm at work. OtherArm.swift is a line-by-line port.

After a set, the watch arm often repeats the set's own beat with much smaller movement:
it braces or sways while the other arm does its share. Feed every frame, tell it when a
set closes, and it says whether that happened and when it stopped.
"""
import numpy as np
MOVE = np.array([.3] * 3 + [1.5] * 3)
STEP, NEED = 4, 3            # frames between looks, looks in a row
SURE, FADED = .9, .6         # beat + mean set probability to start and to go on
SMALL = .02, .8              # least and most movement, as shares of the set's own
AGAIN = .65                  # a "set" smaller than this at the same tempo was the other arm
KEEP = 900                   # frames, 144 s


def median(v):
    v = sorted(v); n = len(v); return (v[(n - 1) // 2] + v[n // 2]) / 2


def size(w):
    return float(np.sqrt(((w - w.mean(0)) ** 2).mean()))


def smooth(x, k):
    """Centred mean of k frames, k odd, with the ends repeated."""
    p = np.vstack([np.repeat(x[:1], k // 2, 0), x, np.repeat(x[-1:], k // 2, 0)])
    c = np.vstack([np.zeros((1, x.shape[1])), np.cumsum(p, 0)])
    return (c[k:] - c[:-k]) / k


def beat(w, period):
    """How well a stretch of motion repeats itself at about the given tempo, up to 1."""
    x = smooth(w, 3) - smooth(w, int(1.5 * period + .5) | 1)
    best, n = 0., len(x)
    for lag in range(max(3, int(.75 * period + .5)), max(3, int(1.3 * period + .5)) + 1):
        if n - lag < period:
            break
        a, b = x[lag:], x[:-lag]
        best = max(best, float((a * b).sum() / np.sqrt((a * a).sum() * (b * b).sum() + 1e-9)))
    return best


class OtherArm:
    def __init__(self):
        self.t, self.frames, self.active, self.peaks = -1, [], [], []
        self.clear()

    def clear(self):
        self.period = 0.; self.run = 0; self.working = False; self.seen = -1; self.found = False

    def add(self, motion, active, rep):
        """One network frame. Returns 'start' when the other arm is found, 'stop' when it is done, else None."""
        self.t += 1
        self.frames.append(np.asarray(motion, float) / MOVE); self.active.append(float(active)); self.peaks.append(rep > .5)
        if len(self.frames) > 2 * KEEP:
            del self.frames[:KEEP], self.active[:KEEP], self.peaks[:KEEP]
        return self.look() if self.period and self.t >= self.next else None

    def cut(self, a, b):
        o = self.t + 1 - len(self.frames); return max(0, a - o), max(0, b - o)

    def begin(self, reps):
        """A set closed. reps: its frames. Looks back at what happened since the last repetition."""
        self.clear()
        if len(reps) < 5:
            return None
        gaps = [b - a for a, b in zip(reps, reps[1:])]; span = reps[-1] - reps[0]
        self.period = float(median(gaps)); self.long = int(min(125, max(50, .7 * span)))
        i, j = self.cut(reps[0], reps[-1]); self.size = size(np.array(self.frames[i:j]))
        self.next = max(reps[-1] + 3, self.t + 1 - len(self.frames)) + self.long; self.limit = reps[-1] + int(1.4 * span) + 125
        what = None
        while self.period and self.next <= self.t:
            what = self.look() or what
        return what

    def look(self):
        e = self.next; self.next += STEP
        i, j = self.cut(e - self.long, e)
        w = np.array(self.frames[i:j]); quiet = SMALL[0] * self.size <= size(w) <= SMALL[1] * self.size
        score = beat(w, self.period) + float(np.mean(self.active[i:j]))
        if not self.working:
            ok = quiet and score >= SURE and sum(self.peaks[i:j]) <= .02 * self.long
            self.run = self.run + 1 if ok else 0
            if self.run >= NEED:
                self.working = self.found = True; self.seen = e; return 'start'
            if e > self.limit:
                self.period = 0.
            return None
        if quiet and score >= FADED:
            self.seen = e
        elif e - self.seen > 31:
            self.period = 0.; self.working = False; return 'stop'
        return None

    def end(self):
        """Frame at which the other arm stopped. A window notices late."""
        return self.seen - 31

    def same(self, before, reps):
        """Whether a new set is only the other arm repeating the last one. before: (reps, size, period)"""
        gaps = [b - a for a, b in zip(reps, reps[1:])]
        if not gaps or reps[0] - before[0][-1] > 375: return False
        i, j = self.cut(reps[0], reps[-1])
        return .7 < median(gaps) / before[2] < 1.4 and size(np.array(self.frames[i:j])) < AGAIN * before[1]
