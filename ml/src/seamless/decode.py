"""Online decoder. SetTracker.swift is a line-by-line port of Tracker.

It consumes one network frame (0.16 s) and the mean motion of that frame at a
time and never looks ahead.
"""
from dataclasses import dataclass, field
import numpy as np
from frames import NAMES

HOP = 4 / 25
PERIODS = 3.5 * (60 / 3.5) ** (np.arange(18) / 17)    # 0.56 to 9.6 s per repetition
MOVE = np.array([.3] * 3 + [1.5] * 3)                  # g and rad/s: the usual size of a movement


@dataclass
class Config:
    on: float = 0.8          # smoothed set probability that opens a set
    off: float = 0.35
    smooth: float = 0.12
    back: float = 5.0        # seconds a set starts before it opens
    far: float = 20.0        # seconds before a set opens in which its repetitions may lie
    floor: float = 0.1       # smallest peak worth considering as a repetition
    bias: float = 0.85       # evidence added to each peak
    steady: float = 5.0      # penalty for an uneven tempo
    alike: float = 2.0       # evidence for two cycles in a row that move the same way
    level: float = 0.5       # share of the set's usual height that moves the bar for a peak
    usual: float = 0.5       # log odds of the usual peak at which the bar does not move
    reach: int = 70          # frames; the longest gap between two repetitions
    points: int = 12         # samples taken along a cycle
    open_reps: int = 4       # a set must contain this many repetitions
    quiet: float = 5.0       # seconds without evidence before closing
    evidence: float = 0.5
    few: int = 2             # a heavy set may be this short if it is convincing
    clear: float = 0.7       # smallest peak that makes such a set convincing
    chain: float = 5.0       # or the total evidence of its repetitions
    long: float = 8.0        # or this many seconds of exercise
    again: float = 0.5       # smallest peak when it repeats the previous exercise
    sure: float = 0.6        # probability its name needs
    other: int = NAMES.index('Other')
    check: int = 5           # repetitions a set needs before its first and last one are checked
    chest_doubt: float = 3.8
    doubt: float = 3.4       # evidence that one is not a repetition, before looking at them
    alive: float = 3.0       # taken off by the set probability during the first
    match: tuple = (3.0, 2.7)     # by how much the first and the last move like the others
    height: tuple = (0.65, 0.8)   # and by their peaks, against the usual one
    stretch: tuple = (.75, 1., 1.3, 1.7)   # lengths to try, in usual repetitions
    close: tuple = (1.0, 0.5)     # margins by which one was kept or dropped that leave the count in doubt


def cycle(motion, a, b, points):
    """The motion from frame a to frame b, minus its mean, at evenly spaced points."""
    x = np.clip(np.linspace(a, b, points), 0, len(motion) - 1)
    j = np.minimum(x.astype(int), len(motion) - 2)
    y = motion[j] + (x - j)[:, None] * (motion[j + 1] - motion[j])
    return y - y.mean(0)


def similar(motion, gap, points):
    """Correlation of the last gap frames of motion with the equally long stretch before them."""
    b = len(motion) - 1
    x, y = cycle(motion, b - 2 * gap, b - gap, points), cycle(motion, b - gap, b, points)
    return float((x * y).sum() / np.sqrt((x * x).sum() * (y * y).sum() + 1e-6))


class Rhythm:
    """The peaks of one set, and which of them are repetitions.

    A weak peak that falls on the beat is kept, and a strong one between beats
    or during setup is dropped. Lifting and lowering often both give a peak, but
    they move in opposite directions, so they do not follow each other well.
    """

    def __init__(self, c):
        self.c, self.frames, self.heights, self.odds, self.links = c, [], [], [], []

    def add(self, frame, height, motion):
        """motion: smoothed frames up to and including this peak."""
        c, height = self.c, float(height)
        self.links.append([(a, c.alike * similar(motion, frame - f, c.points), np.log(frame - f))
                           for a, f in enumerate(self.frames) if frame - f <= c.reach])
        self.frames.append(frame)
        self.heights.append(height)
        self.odds.append(np.log(height / (1 - height + 1e-4)))

    def steadiest(self, bias):
        """The chain of peaks with the most evidence, and that evidence."""
        best, pick = -1e9, []
        for period in np.log(PERIODS):
            total, back = [o + bias for o in self.odds], [-1] * len(self.odds)
            for b, links in enumerate(self.links):
                most = 0.0
                for a, extra, gap in links:
                    value = total[a] + extra - self.c.steady * (gap - period) ** 2
                    if value > most:
                        most, back[b] = value, a
                total[b] += most
            b = int(np.argmax(total))
            if total[b] > best:
                best, pick = total[b], [b]
                while back[pick[-1]] >= 0:
                    pick.append(back[pick[-1]])
        return pick[::-1], best

    def pick(self):
        """Positions of the repetitions, and how convincing they are."""
        if not self.frames:
            return [], 0.0
        first, score = self.steadiest(self.c.bias)
        # In a set of high peaks a low one is less likely to be a repetition, and the other way round.
        usual = float(np.median([self.odds[i] for i in first]))
        return self.steadiest(self.c.bias - self.c.level * (usual - self.c.usual))[0], score


@dataclass
class Set:
    start: int
    rhythm: Rhythm
    end: int = 0
    reps: list = field(default_factory=list)
    score: np.ndarray = None
    weight: float = 0.0
    confirmed: int = -1
    lean: int = 0            # -1 or 1 when there may be one repetition fewer or more


class Tracker:
    def __init__(self, config=Config(), classes=29, live=True):
        self.c, self.t, self.p = config, -1, 0.0
        self.current, self.sets, self.recent = None, [], []
        self.before, self.newest = 0.0, 0.0
        self.classes, self.live = classes, live    # live=False counts once, when a set closes
        self.last = -10 ** 9
        self.earliest = 0       # first frame after the last set
        self.previous = -1      # name of the last set
        self.raw, self.motion = [], []
        self.actives = []       # set probability of every frame

    def peak(self, p):
        """Height of the previous frame if it was a local maximum, else 0."""
        top = self.newest if self.newest >= self.c.floor and self.newest > self.before and self.newest >= p else 0.0
        self.before, self.newest = self.newest, p
        return top

    def move(self, motion):
        """Mean of three frames, which is complete for the previous frame."""
        self.raw = (self.raw or [motion]) + [motion]
        if len(self.raw) > 2:
            self.motion.append(sum(self.raw) / 3 / MOVE)
            self.raw = self.raw[1:]

    def extend(self, s, frame, height):
        # A cycle and the one before it reach at most this far back.
        first = max(0, frame - 2 * self.c.reach)
        s.rhythm.add(frame, height, np.array(self.motion[first:frame + 1]))

    def add(self, active, kind, rep, motion):
        """active, rep: probabilities. kind: log-probabilities over names. motion: mean of the frame's input."""
        c = self.c
        self.t += 1
        self.p += c.smooth * (active - self.p)
        self.actives.append(float(active))
        self.move(np.asarray(motion, float))
        top = self.peak(rep)
        s = self.current
        if s is None and self.p >= c.on:
            # The smoothed probability crosses late, so the first repetitions
            # have often been seen already.
            s = self.current = Set(max(self.earliest, self.t - round(c.back / HOP)), Rhythm(c), score=np.zeros(self.classes))
            for frame, height in self.recent:
                if frame >= max(self.earliest, self.t - round(c.far / HOP)):
                    self.extend(s, frame, height)
            self.last = self.t
        if s is None:
            if top:
                self.recent = [r for r in self.recent if r[0] >= self.t - round(c.far / HOP)] + [(self.t - 1, top)]
            return
        if top:
            self.extend(s, self.t - 1, top)
            if self.live or s.confirmed < 0:
                s.reps = [s.rhythm.frames[i] for i in s.rhythm.pick()[0]]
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
        if not s or not s.rhythm.frames:
            return
        pick, evidence = s.rhythm.pick()
        s.reps = [s.rhythm.frames[i] for i in pick]
        if len(s.reps) > 1:                     # the first repetition began about one repetition earlier
            s.start = min(s.start, max(self.earliest, 2 * s.reps[0] - s.reps[1]))
        self.last = max(self.last, s.reps[-1])
        self.earliest = self.last + 1
        if s.confirmed < 0 and self.short(s, min(s.rhythm.heights[i] for i in pick), evidence):
            s.confirmed = self.t
        if s.confirmed >= 0:
            s.end = self.last
            self.previous = int(s.score.argmax())
            s.reps, s.lean = self.edges(s.reps, [s.rhythm.odds[i] for i in pick])
            self.sets.append(s)

    def edges(self, reps, odds):
        """The repetitions without a movement into or out of position that was taken for the first or last one.

        That can only be told once the others show what a repetition of this set looks like.
        Also returns -1 or 1 when it was close, so there may be one repetition fewer or more.
        """
        c = self.c
        if len(reps) < c.check:
            return reps, 0
        motion = np.array(self.motion)
        gap, usual = float(np.median(np.diff(reps))), float(np.median(odds))
        shape = np.mean([cycle(motion, a, b, c.points) for a, b in zip(reps[:-2], reps[1:-1])], 0)
        if (shape * shape).sum(1).max() <= .001:        # a still wrist tells nothing
            return reps, 0

        def match(places):
            return max(float((x * shape).sum() / np.sqrt((x * x).sum() * (shape * shape).sum() + 1e-6))
                       for x in (cycle(motion, a, b, c.points) for a, b in places))
        begin = max(0, int(reps[0] - min(1.5 * gap, reps[1] - reps[0])))
        first = (c.alive * float(np.mean(self.actives[begin:reps[0] + 1]))
                 + c.match[0] * match([(reps[0] - gap * s, reps[0]) for s in c.stretch])
                 + c.height[0] * (odds[0] - usual))
        last = (c.match[1] * match([(reps[-2], reps[-2] + gap * s) for s in c.stretch])
                + c.height[1] * (odds[-1] - usual))
        threshold = c.chest_doubt if self.previous == NAMES.index("Chest Press") else c.doubt
        spare = first + last - threshold
        if spare >= 0:
            return reps, -1 if spare < c.close[0] else 0
        # Ordinary ones score 5.0 and 2.4, so the one further below its usual score goes.
        return reps[1:] if first - 5.0 < last - 2.4 else reps[:-1], 1 if spare >= -c.close[1] else 0

    def short(self, s, lowest, evidence):
        """Whether a set that ended early was a heavy one rather than a stray movement."""
        c, name = self.c, int(s.score.argmax())
        if len(s.reps) < c.few or not s.weight or name == c.other:
            return False
        if name == self.previous and lowest >= c.again:
            return True
        q = s.score / s.weight
        return bool(np.exp(q[name] - np.logaddexp.reduce(q)) >= c.sure
                    and (lowest >= c.clear or evidence >= c.chain or s.weight * HOP >= c.long))


def count(rep, motion, active, c=Config()):
    """Repetitions in a set whose limits are already known."""
    t = Tracker(c)
    s = Set(0, Rhythm(c))
    for p, m in zip([*rep, 0.0], [*motion, motion[-1]]):
        t.t += 1
        t.move(np.asarray(m, float))
        top = t.peak(p)
        if top:
            t.extend(s, t.t - 1, top)
    pick = s.rhythm.pick()[0]
    t.actives = [float(a) for a in active]
    return len(t.edges([s.rhythm.frames[i] for i in pick], [s.rhythm.odds[i] for i in pick])[0])
