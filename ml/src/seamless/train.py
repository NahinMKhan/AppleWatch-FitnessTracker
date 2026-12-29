"""Train the streaming network on whole sets embedded in rest and daily movement."""
import argparse
import pickle
import time
import numpy as np
import torch
from torch.nn import functional as F
from frames import NAMES
from model import Net

RATE, STEP = 25, 4
LIMIT = 100 * RATE
LAG = 2
SHARE = dict(ulift=.5)      # no gyroscope, which the watch does have
LOOSE = ('applewatch', 'bigthree', 'own')    # labels include setup time


class Sampler:
    def __init__(self, data, seed=0):
        self.rng = np.random.default_rng(seed)
        self.data = data
        # beat: 1 where a repetition ends, 0 where none does, -1 unknown.
        for r in data:
            beat = np.where(r['active'] == 0, 0, -1).astype('i1')
            for b, (i, j, *_) in enumerate(r['sets']):
                ends = r['ends'].get(b)
                if ends is not None:
                    beat[i:j] = 0
                    beat[np.clip(ends, 0, len(beat) - 1)] = 1
                    if r['source'] in LOOSE and len(ends) > 1:
                        # The label spans the whole file, but these frames are certain.
                        r['active'][max(i, int(2 * ends[0] - ends[1])):ends[-1]] = 1
            r['beat'] = beat
        self.sets = [(r, s) for r in data for s in r['sets'] if s[1] - s[0] < LIMIT]
        self.ends = [r['ends'].get(b) for r in data for b, s in enumerate(r['sets']) if s[1] - s[0] < LIMIT]
        # Balance exercises and sources without repeating rare sets endlessly.
        key = [(s[2], r['source']) for r, s in self.sets]
        kinds = {k: key.count(k) for k in set(key)}
        per = {}
        for k in kinds:
            per[k[0]] = per.get(k[0], 0) + min(kinds[k], 150) ** 0.5
        w = np.array([min(kinds[k], 150) ** 0.5 / kinds[k] * min(1, 0.25 + per[k[0]] / 14) * SHARE.get(k[1], 1) for k in key])
        self.weight = w / w.sum()
        idle = [r for r in data if (r['active'] == 0).sum() > 20 * RATE]
        self.idle = idle
        size = np.array([min((r['active'] == 0).sum(), 60 * 60 * RATE) for r in idle], float) ** 0.6
        self.idle_weight = size / size.sum()

    def quiet(self, n):
        """A run of non-exercise lasting up to n frames."""
        for _ in range(20):
            r = self.idle[self.rng.choice(len(self.idle), p=self.idle_weight)]
            i = int(self.rng.integers(0, max(1, len(r['x']) - n)))
            a = r['active'][i:i + n]
            stop = np.flatnonzero(a != 0)
            end = stop[0] if len(stop) else len(a)
            if end >= min(n, 3 * RATE):
                return self.wear(r, r['x'][i:i + end])
        return np.zeros((0, 6), 'f4')

    def wear(self, r, x):
        if r['flip'] == 'y' and self.rng.random() < .5:
            x = x * np.array([1, -1, 1, -1, 1, -1], 'f4')
        if r['flip'] == 'any':
            if self.rng.random() < .5:
                x = x * np.array([1, -1, 1, -1, 1, -1], 'f4')
            if self.rng.random() < .5:
                x = x * np.array([-1, -1, 1, -1, -1, 1], 'f4')
        return x

    def context(self, r, i, j):
        """Extend a set into its own recording up to the neighbouring label."""
        rng, a = self.rng, r['active']
        lo = i
        want = int(rng.uniform(0, 20) * RATE)
        while lo > 0 and i - lo < want and a[lo - 1] == 0:
            lo -= 1
        hi = j
        want = int(rng.uniform(0, 14) * RATE)
        while hi < len(a) and hi - j < want and a[hi] == 0:
            hi += 1
        return lo, hi

    def one(self):
        rng = self.rng
        if rng.random() < 0.22:
            x = self.quiet(int(rng.uniform(25, 70) * RATE))
            return self.augment(x, np.zeros(len(x), 'i1'), np.full(len(x), -1, 'i2'), 0, np.zeros(len(x), 'i1'))
        pick = rng.choice(len(self.sets), p=self.weight)
        r, (i, j, kind, reps, _) = self.sets[pick]
        lo, hi = self.context(r, i, j) if r['source'] not in LOOSE else (i, j)
        # Heavy sets are short and rare in the data. Stop some sets after a few repetitions.
        ends, few = self.ends[pick], int(rng.integers(1, 6))
        short = ends is not None and len(ends) > few and rng.random() < .15
        if short:
            hi = j = min(j, int(ends[few - 1] + rng.uniform(.1, .5) * RATE))
            reps = few
        x = self.wear(r, r['x'][lo:hi])
        active = r['active'][lo:hi].copy()
        label = np.full(hi - lo, -1, 'i2')
        label[i - lo:j - lo] = kind
        beat = r['beat'][lo:hi]
        if short or rng.random() < 0.35 or lo == i:
            # Splice in real non-exercise from another recording. This makes
            # abrupt transitions that no single dataset contains enough of.
            q = self.quiet(int(rng.uniform(3, 20) * RATE))
            before = not short and rng.random() < .7
            parts = [q, x] if before else [x, q]
            x = self.fade(*parts)
            z, m = np.zeros(len(q), 'i1'), np.full(len(q), -1, 'i2')
            active = np.concatenate([z, active] if before else [active, z])
            label = np.concatenate([m, label] if before else [label, m])
            beat = np.concatenate([z, beat] if before else [beat, z])
        return self.augment(x, active, label, reps, beat)

    @staticmethod
    def fade(a, b, n=8):
        if len(a) > n and len(b) > n:
            b = b.copy()
            k = np.linspace(0, 1, n)[:, None]
            b[:n] = b[:n] * k + a[-1] * (1 - k)
        return np.concatenate([a, b])

    def augment(self, x, active, label, reps, beat):
        rng = self.rng
        speed = np.exp(rng.normal(0, 0.27)) if rng.random() < .7 else 1.0
        speed = float(np.clip(speed, 0.5, 2.0))
        n = max(8, int(len(x) / speed))
        # Tempo can drift within a set, as it does with fatigue.
        t = np.linspace(0, 1, n)
        t = t + rng.uniform(-.12, .12) * np.sin(np.pi * t) * (1 if rng.random() < .5 else 0)
        t = np.clip(t, 0, 1) * (len(x) - 1)
        i = np.clip(t.astype(int), 0, len(x) - 2)
        f = (t - i)[:, None]
        y = x[i] * (1 - f) + x[i + 1] * f
        active, label = active[np.round(t).astype(int)], label[np.round(t).astype(int)]
        out = np.where(beat[np.round(t).astype(int)] < 0, -1, 0).astype('i1')
        out[np.minimum(np.searchsorted(t, np.flatnonzero(beat == 1)), n - 1)] = 1
        # Faster playback means faster rotation and larger inertial forces.
        rate = np.gradient(t)[:, None]
        k = 25
        pad = np.pad(y[:, :3], ((k, k), (0, 0)), 'edge')
        c = np.cumsum(np.vstack([np.zeros((1, 3)), pad]), 0)
        low = ((c[2 * k:] - c[:-2 * k]) / (2 * k))[:n]
        gain = np.exp(rng.normal(0, .2))
        y = np.hstack([low + (y[:, :3] - low) * rate ** 2 * gain, y[:, 3:] * rate * np.exp(rng.normal(0, .15))])
        y = self.rotate(y)
        y = self.degrade(y)
        y = y + rng.normal(0, 1, y.shape) * np.array([.015] * 3 + [.03] * 3) * rng.random()
        y[:, 3:] += rng.normal(0, .02, 3)
        return y.astype('f4'), active, label, reps, out

    def degrade(self, y):
        """Hide part of the signal so that no single sensor or detail decides."""
        rng, y = self.rng, y.copy()
        if rng.random() < .15:
            c = rng.integers(0, 6)
            y[:, c] = y[:, c].mean()
        if rng.random() < .1:
            y[:, 3:] = 0
        if rng.random() < .2:       # different sensors smooth differently
            k = int(rng.integers(2, 6))
            z = np.cumsum(np.vstack([np.zeros((k, 6)), y]), 0)
            y[k:] = ((z[k:] - z[:-k]) / k)[k:]
        return y

    def rotate(self, y):
        # Loose straps roll around the forearm. Other tilts are smaller.
        # A different grip also rolls the forearm, sometimes by a lot.
        roll = 45 if self.rng.random() < .25 else 18
        a = np.deg2rad(self.rng.normal(0, [roll, 9, 11]))
        m = np.eye(3)
        for axis, t in enumerate(a):
            c, s = np.cos(t), np.sin(t)
            r = np.eye(3)
            p, q = [(1, 2), (0, 2), (0, 1)][axis]
            r[p, p] = r[q, q] = c
            r[p, q], r[q, p] = -s, s
            m = m @ r
        return np.hstack([y[:, :3] @ m, y[:, 3:] @ m])

    def batch(self, size):
        items = [self.one() for _ in range(size)]
        items = [i for i in items if len(i[0]) > 5 * RATE]
        n = min(max(len(i[0]) for i in items), 150 * RATE)
        n = n // STEP * STEP
        x = np.zeros((len(items), 6, n), 'f4')
        active = np.full((len(items), n // STEP), -1, 'f4')
        label = np.full((len(items), n // STEP), -1, 'i8')
        beat = np.full((len(items), n // STEP), -1, 'f4')
        phase = np.zeros((len(items), 3, n // STEP), 'f4')   # cos, sin, weight
        length, reps = np.zeros(len(items), 'i8'), np.zeros(len(items), 'i8')
        for b, (y, a, l, r, h) in enumerate(items):
            m = min(len(y), n) // STEP * STEP
            if len(y) > n + STEP:
                r = -1
            x[b, :, :m] = y[:m].T
            active[b, :m // STEP] = a[STEP - 1:m:STEP]
            label[b, :m // STEP] = l[STEP - 1:m:STEP]
            # Mark the frame two steps after each ending so the movement can be
            # seen to finish. That is the only delay in live counting.
            h = h[:m].reshape(-1, STEP)
            beat[b, :m // STEP] = np.where((h < 0).all(1), -1, 0)
            for e in np.flatnonzero((h == 1).any(1)) + LAG:
                for o, v in ((-1, .5), (0, 1.), (1, .5)):
                    if 0 <= e + o < m // STEP:
                        beat[b, e + o] = max(beat[b, e + o], v)
            e = np.flatnonzero(h.reshape(-1) == 1) / STEP + LAG
            if len(e) > 2:
                e = np.r_[2 * e[0] - e[1], e]
                f = np.arange(m // STEP)
                k = np.clip(np.searchsorted(e, f, 'right') - 1, 0, len(e) - 2)
                u = 2 * np.pi * (f - e[k]) / np.maximum(1, e[k + 1] - e[k])
                phase[b, :, :m // STEP] = np.cos(u), np.sin(u), (f >= e[0]) & (f <= e[-1])
            length[b], reps[b] = m // STEP, r
        return x, active, label, length, reps, beat, phase


def losses(net, batch, device):
    x, active, label, length, reps, beat, phase = batch
    a, k, r, c = net(x.to(device))
    phase = phase.to(device)
    beat = beat.to(device)
    active, label = active.to(device), label.to(device)
    la = F.binary_cross_entropy_with_logits(a, active.clamp(min=0), weight=(active >= 0).float(), reduction='sum') \
        / (active >= 0).sum().clamp(min=1)
    # Naming needs a little evidence, so the first 1.3 s of a set is not scored.
    known = label >= 0
    grace = known & torch.cat([torch.zeros_like(known[:, :8]), known[:, :-8]], 1)
    target = torch.where(grace, label, -100)
    lk = F.cross_entropy(k, target, ignore_index=-100, label_smoothing=.1)
    lc = F.binary_cross_entropy_with_logits(r, beat.clamp(min=0), weight=(beat >= 0) * (1 + 3 * beat.clamp(min=0)),
                                            reduction='sum') / (beat >= 0).sum().clamp(min=1)
    lp = (((c - phase[:, :2]) ** 2).sum(1) * phase[:, 2]).sum() / phase[:, 2].sum().clamp(min=1)
    return la, lk, lc, lp


def main():
    p = argparse.ArgumentParser()
    p.add_argument('data')
    p.add_argument('out')
    p.add_argument('--reps', required=True)
    p.add_argument('--init', help='continue from this checkpoint')
    p.add_argument('--steps', type=int, default=6000)
    p.add_argument('--batch', type=int, default=48)
    p.add_argument('--width', type=int, default=96)
    p.add_argument('--drop', type=float, default=.25)
    p.add_argument('--splits', default='train')
    p.add_argument('--also', default='', help='sources to use whatever their split')
    p.add_argument('--seed', type=int, default=0)
    p.add_argument('--workers', type=int, default=4)
    a = p.parse_args()
    torch.manual_seed(a.seed)
    data = [r for r in pickle.load(open(a.data, 'rb')) if r['split'] in a.splits.split(',') or r['source'] in a.also.split(',')]
    ends = pickle.load(open(a.reps, 'rb'))
    for r in data:
        key = (r['source'], r['person'], r['side'], r['name'])
        found = {b: ends.get((*key, b)) for b in range(len(r['sets']))}
        r['ends'] = {b: e[0] for b, e in found.items() if e and e[1] < .5}
    device = 'mps' if torch.backends.mps.is_available() else 'cuda' if torch.cuda.is_available() else 'cpu'

    class Stream(torch.utils.data.IterableDataset):
        def __iter__(self):
            s = Sampler(data, a.seed * 100 + torch.utils.data.get_worker_info().id)
            while True:
                yield s.batch(a.batch)
    loader = iter(torch.utils.data.DataLoader(Stream(), batch_size=None, num_workers=a.workers, prefetch_factor=4,
                                              multiprocessing_context='fork'))
    net = Net(len(NAMES), a.width, drop=a.drop).to(device)
    if a.init:
        net.load_state_dict(torch.load(a.init, weights_only=False)['state'])
    ema = {k: v.detach().clone() for k, v in net.state_dict().items()}
    print(sum(q.numel() for q in net.parameters()), 'parameters', len(data), 'recordings', device, flush=True)
    opt = torch.optim.AdamW(net.parameters(), 1e-3, weight_decay=5e-2)
    sched = torch.optim.lr_scheduler.OneCycleLR(opt, 1.5e-3 if a.init else 3e-3, a.steps, pct_start=.1)
    total, t0 = np.zeros(4), time.time()
    for step in range(1, a.steps + 1):
        la, lk, lc, lp = losses(net, next(loader), device)
        loss = la + lk + 4 * lc + lp
        opt.zero_grad()
        loss.backward()
        torch.nn.utils.clip_grad_norm_(net.parameters(), 1.0)
        opt.step()
        sched.step()
        with torch.no_grad():
            decay = min(.998, step / (step + 20))
            for k, v in net.state_dict().items():
                if v.dtype.is_floating_point:
                    ema[k].lerp_(v, 1 - decay)
                else:
                    ema[k].copy_(v)
        total += [la.item(), lk.item(), lc.item(), lp.item()]
        if step % 250 == 0 or step == 20:
            print(step, 'active %.3f kind %.3f reps %.3f phase %.3f' % tuple(total / (250 if step % 250 == 0 else 20)),
                  round(time.time() - t0), 's', flush=True)
            total[:] = 0
        if step % 1000 == 0 or step == a.steps:
            torch.save(dict(state={k: v.cpu() for k, v in ema.items()}, width=a.width, names=NAMES), a.out)


if __name__ == '__main__':
    main()
