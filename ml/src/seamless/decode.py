"""Online decoder. SetTracker.swift is a line-by-line port of Tracker.

It consumes one network frame (0.16 s) at a time and never looks ahead.
"""
from dataclasses import dataclass, field
import numpy as np
from frames import NAMES

HOP = 4 / 25
PERIODS = 3.5 * (60 / 3.5) ** (np.arange(18) / 17)    # 0.56 to 9.6 s per repetition


@dataclass
class Config:
    on: float = 0.8          # smoothed set probability that opens a set
    off: float = 0.35
    smooth: float = 0.12
    back: float = 5.0        # seconds of repetitions recovered when a set opens
    floor: float = 0.2       # smallest peak worth considering as a repetition
    bias: float = 1.0        # evidence added to each peak
    steady: float = 5.0      # penalty for an uneven tempo
    even: float = 0.8        # every other peak below this share is a half repetition
    skip: float = 1.5        # a gap this many times the usual one may hide a missed peak
    open_reps: int = 4       # a set must contain this many repetitions
    quiet: float = 5.0       # seconds without evidence before closing
    evidence: float = 0.5
    few: int = 2             # a heavy set may be this short if every repetition is clear
    clear: float = 0.7       # smallest peak in such a set
    again: float = 0.5       # smallest peak when it repeats the previous exercise
    sure: float = 0.6        # probability its name needs
    other: int = NAMES.index('Other')


def halves(frames, heights, skip):
    """Split steady peaks into the higher and the lower of two alternating kinds.

    The network sometimes misses a peak, which leaves a long gap. The same kind
    may follow itself only across such a gap, so one miss does not swap the two
    for the rest of the set. Returns positions of each kind.
    """
    gap = np.diff(frames)
    long = gap >= skip * np.median(gap)
    high, low, back = heights[0], -heights[0], []
    for v, far in zip(heights[1:], long):
        stay_high, stay_low = far and high > low, far and low > high
        back.append((stay_high, stay_low))
        high, low = (high if stay_high else low) + v, (low if stay_low else high) - v
    kind = [high >= low]                         # True is the higher kind
    for stay_high, stay_low in reversed(back):
        stay = stay_high if kind[-1] else stay_low
        kind.append(kind[-1] if stay else not kind[-1])
    kind = kind[::-1]
    return [i for i, k in enumerate(kind) if k], [i for i, k in enumerate(kind) if not k]


def rhythm(frames, values, c):
    """Choose the peaks that form the most convincing steady set.

    A weak peak that falls on the beat is kept, and a strong one between beats
    or during setup is dropped. Returns indices into frames.
    """
    if not len(frames):
        return []
    f, v = np.asarray(frames, float), np.asarray(values, float)
    gain = np.log(v / (1 - v + 1e-4)) + c.bias
    best, pick = -1e9, []
    for period in PERIODS:
        total, back = gain.copy(), np.full(len(f), -1)
        for b in range(1, len(f)):
            link = total[:b] - c.steady * np.log((f[b] - f[:b]) / period) ** 2
            a = int(link.argmax())
            if link[a] > 0:
                total[b], back[b] = link[a] + gain[b], a
        b = int(total.argmax())
        if total[b] > best:
            best, pick = total[b], [b]
            while back[pick[-1]] >= 0:
                pick.append(int(back[pick[-1]]))
    pick = pick[::-1]
    # Many movements produce a second, lower peak halfway. It shows as
    # alternation, which real repetitions do not have.
    if len(pick) >= 6:
        a, b = halves(f[pick], v[pick], c.skip)
        a, b = [pick[i] for i in a], [pick[i] for i in b]
        height = np.median(v[a])
        if b and np.median(v[b]) < c.even * height and np.mean(v[b] < height) >= .8:
            return a
    return pick


@dataclass
class Set:
    start: int
    end: int = 0
    peaks: list = field(default_factory=list)    # (frame, height)
    reps: list = field(default_factory=list)
    score: np.ndarray = None
    weight: float = 0.0
    confirmed: int = -1


class Tracker:
    def __init__(self, config=Config(), classes=29, live=True):
        self.c, self.t, self.p = config, -1, 0.0
        self.current, self.sets, self.recent = None, [], []
        self.before, self.newest = 0.0, 0.0
        self.classes, self.live = classes, live    # live=False counts once, when a set closes
        self.last = -10 ** 9
        self.previous = -1      # name of the last set

    def peak(self, p):
        """Height of the previous frame if it was a local maximum, else 0."""
        top = self.newest if self.newest >= self.c.floor and self.newest > self.before and self.newest >= p else 0.0
        self.before, self.newest = self.newest, p
        return top

    def add(self, active, kind, rep):
        """active, rep: probabilities. kind: log-probabilities over names."""
        c = self.c
        self.t += 1
        self.p += c.smooth * (active - self.p)
        top = self.peak(rep)
        s = self.current
        if s is None and self.p >= c.on:
            # The smoothed probability crosses late, so the first repetitions
            # have often been seen already.
            s = self.current = Set(max(0, self.t - round(c.back / HOP)), score=np.zeros(self.classes))
            s.peaks = [r for r in self.recent if r[0] >= s.start]
            self.last = self.t
        if s is None:
            if top:
                self.recent = (self.recent + [(self.t - 1, top)])[-12:]
            return
        if top:
            s.peaks.append((self.t - 1, top))
            if self.live or (s.confirmed < 0 and len(s.peaks) >= c.open_reps):
                s.reps = [s.peaks[i][0] for i in rhythm(*zip(*s.peaks), c)]
        if active > c.evidence:
            s.score = s.score + active * kind
            s.weight += active
        if top > .5 or self.p > c.off:
            self.last = self.t
        if s.confirmed < 0 and len(s.reps) >= c.open_reps:
            s.confirmed = self.t
        if (self.t - self.last) * HOP >= c.quiet:
            self.close()

    def close(self):
        s, self.current, self.recent = self.current, None, []
        if not s or not s.peaks:
            return
        pick = [s.peaks[i] for i in rhythm(*zip(*s.peaks), self.c)]
        if s.confirmed < 0 and self.short(s, pick):
            s.confirmed = self.t
        if s.confirmed >= 0:
            s.reps = [f for f, _ in pick]
            s.end = self.last
            self.previous = int(s.score.argmax())
            self.sets.append(s)

    def short(self, s, pick):
        """Whether a set that ended early was a heavy one rather than a stray movement."""
        c, name = self.c, int(s.score.argmax())
        if len(pick) < c.few or not s.weight or name == c.other:
            return False
        lowest = min(v for _, v in pick)
        if name == self.previous:
            return lowest >= c.again
        q = s.score / s.weight
        return lowest >= c.clear and np.exp(q[name] - np.logaddexp.reduce(q)) >= c.sure


def count(rep, c=Config()):
    """Repetitions in a set whose limits are already known."""
    t, peaks = Tracker(c), []
    for i, p in enumerate([*rep, 0.0]):
        top = t.peak(p)
        if top:
            peaks.append((i - 1, top))
    return len(rhythm(*zip(*peaks), c)) if peaks else 0
