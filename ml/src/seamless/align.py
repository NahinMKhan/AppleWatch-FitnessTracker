"""Locate every repetition in a labelled set, given only how many there were.

Segmental k-means: alternate between averaging the repetitions into a template
and choosing, by dynamic programming, the N consecutive segments that match it
best. Boundaries fall where the lifter returns to the starting position.
"""
import pickle
import sys
from concurrent.futures import ProcessPoolExecutor
import numpy as np
from frames import NAMES

P = 16


def smooth(x, k):
    pad = np.pad(x, ((k // 2, k - 1 - k // 2), (0, 0)), 'edge')
    c = np.cumsum(np.vstack([np.zeros((1, x.shape[1])), pad]), 0)
    return (c[k:] - c[:-k]) / k


def locate(x, reps, steps=6):
    """x: (T, 6) at 12.5 Hz, trimmed to the set. Returns end frames and quality."""
    n, T = reps, len(x)
    s = smooth(x * np.array([1, 1, 1, .3, .3, .3]), 5)
    s = np.hstack([s, 0.5 * smooth(np.abs(x[:, 3:]) * .3, 5)])
    s = (s - s.mean(0)) / (np.sqrt(((s - s.mean(0)) ** 2).sum(1).mean()) + 1e-6)
    mean = T / n
    if mean < 5:
        return None
    lengths = np.unique(np.round(np.linspace(.5, 1.6, 23) * mean).astype(int))
    lengths = lengths[lengths >= 4]
    starts = np.arange(T)
    # Every candidate segment resampled to P points: (T, L, P, channels)
    idx = starts[:, None, None] + lengths[None, :, None] * np.linspace(0, 1, P)[None, None]
    good = starts[:, None] + lengths[None] <= T
    seg = s[np.minimum(np.round(idx).astype(int), T - 1)]
    tempo = 0.35 * np.log(lengths / mean) ** 2
    slack = max(3, int(1.2 * mean))
    best = None
    for shift in (0.0, 0.25):
        bounds = np.linspace(shift * mean, T - shift * mean, n + 1)
        for _ in range(steps):
            a, d = bounds[:-1], np.diff(bounds)
            i = np.round(a[:, None] + d[:, None] * np.linspace(0, 1, P)).astype(int).clip(0, T - 1)
            template = np.median(s[i], 0)
            cost = ((seg - template) ** 2).sum(-1).mean(-1) + tempo
            cost[~good] = np.inf
            D = np.full((n + 1, T + 1), np.inf)
            back = np.zeros((n + 1, T + 1), int)
            D[0, :slack] = 0.15 * np.arange(slack) / mean
            for k in range(1, n + 1):
                c = D[k - 1][:T, None] + cost
                for l, L in enumerate(lengths):
                    e = np.arange(L, T + 1)
                    v = c[e - L, l]
                    m = v < D[k, e]
                    D[k, e[m]] = v[m]
                    back[k, e[m]] = L
            tail = D[n] + 0.15 * np.maximum(0, T - np.arange(T + 1)) / mean
            tail[:max(0, T - slack)] = np.inf
            e = int(np.argmin(tail))
            if not np.isfinite(tail[e]):
                break
            new = [e]
            for k in range(n, 0, -1):
                new.append(new[-1] - back[k, new[-1]])
            new = np.array(new[::-1], float)
            if np.array_equal(new, bounds):
                break
            bounds = new
        else:
            pass
        if len(bounds) == n + 1 and np.isfinite(tail[e]):
            score = tail[e] / n
            if best is None or score < best[0]:
                best = (score, bounds)
    return None if best is None else (best[1][1:], float(best[0]))


# Labels that count both arms or both directions of an alternating movement.
ONE_ARM = {'bicep_curls', 'Alternating Dumbbell Curl', 'Fast Alternating Punches'}
BOTH_WAYS = {'Russian Twist', 'Jumpingjack', 'Lunge', 'lunges'}


def job(a):
    """Returns (rep end frames at 25 Hz, cost, repetitions this wrist performed)."""
    x, i, j, reps, raw = a
    y = x[i:j]
    y = (y[:len(y) // 2 * 2:2] + y[1:len(y) // 2 * 2:2]) / 2
    if len(y) > 1500 or reps > 120 or reps < 2:
        return None
    y = y.astype(float)
    r = locate(y, reps) if reps <= 80 else None
    if raw in ONE_ARM | BOTH_WAYS and reps >= 4:
        h = locate(y, reps // 2)
        if h and (r is None or h[1] < 0.6 * r[1]):
            ends = h[0]
            if raw in BOTH_WAYS:
                first = max(0, ends[0] - (ends[1] - ends[0]))
                ends = np.sort(np.concatenate([ends, (np.r_[first, ends[:-1]] + ends) / 2]))
            r = (ends, h[1])
    return None if r is None else ((r[0] * 2 + i).astype(int), r[1], len(r[0]))


def bounds(records, model):
    """Trim files that include setup time to where a first model sees exercise."""
    import torch
    from evaluate import infer, load
    torch.set_num_threads(8)
    net, out = load(model), []
    for r in records:
        a = infer(net, r['x'])[0]
        a = np.convolve(a, np.ones(13) / 13, 'same') > .5
        on = np.flatnonzero(a)
        out.append((max(0, on[0] * 4 - 25), min(len(r['x']), on[-1] * 4 + 25)) if len(on) else None)
    return out


def cycle(x, ends, points=32):
    """Average repetition, as movement away from its mean, unit energy."""
    e = np.asarray(ends, float)
    i = np.round(e[:-1, None] + np.diff(e)[:, None] * np.arange(points) / points).astype(int).clip(0, len(x) - 1)
    c = np.median(smooth(x * np.array([1, 1, 1, .3, .3, .3]), 5)[i], 0)
    c = c - c.mean(0)
    return c / (np.linalg.norm(c) + 1e-6)


def synchronize(cycles, clusters):
    """Circular shift for each average repetition so that one exercise is always
    marked at the same point of its movement. Styles get separate references."""
    n, P2 = len(cycles), cycles.shape[1]
    F_ = np.fft.rfft(cycles, axis=1)

    def match(ref):
        c = np.fft.irfft((np.conj(F_) * np.fft.rfft(ref, axis=0)[None]).sum(-1), P2, axis=1)
        return c.argmax(1), c.max(1)
    # Farthest-point seeds, then alternate alignment and averaging.
    refs, best = [cycles[0]], None
    s, v = match(np.asarray(refs[0]))
    refs = [cycles[int(np.argmax([match(cycles[k])[1].mean() for k in range(0, n, max(1, n // 40))])) * max(1, n // 40)]]
    while len(refs) < min(clusters, n):
        v = np.max([match(r)[1] for r in refs], 0)
        refs.append(cycles[int(v.argmin())])
    for _ in range(12):
        m = [match(r) for r in refs]
        value = np.stack([q[1] for q in m])
        which = value.argmax(0)
        shift = np.stack([q[0] for q in m])[which, np.arange(n)]
        for k in range(len(refs)):
            idx = np.flatnonzero(which == k)
            if len(idx):
                refs[k] = np.mean([np.roll(cycles[q], shift[q], 0) for q in idx], 0)
    # Keep the usual ending of each style where the labels put it.
    out = np.zeros(n)
    for k in range(len(refs)):
        idx = which == k
        if idx.any():
            u = 2 * np.pi * shift[idx] / P2
            centre = np.angle(np.exp(1j * u).mean())
            out[idx] = np.angle(np.exp(1j * (u - centre))) / (2 * np.pi)
    return out, value.max(0)


def main(path, out, model=None):
    data = pickle.load(open(path, 'rb'))
    todo = [(a, b) for a, r in enumerate(data) if r['source'] not in ('applewatch', 'bigthree')
            for b, s in enumerate(r['sets']) if s[3] > 0]
    loose = {}
    if model:
        index = [a for a, r in enumerate(data) if r['source'] == 'bigthree' and r['sets'][0][3] > 0]
        loose = {(a, 0): b for a, b in zip(index, bounds([data[a] for a in index], model)) if b}
        todo += list(loose)
    span = lambda a, b: loose.get((a, b), data[a]['sets'][b][:2])
    with ProcessPoolExecutor(8) as e:
        res = list(e.map(job, [(data[a]['x'], *span(a, b), *data[a]['sets'][b][3:]) for a, b in todo], chunksize=16))
    groups = {}
    for n, ((a, b), r) in enumerate(zip(todo, res)):
        if r and r[2] >= 4:
            groups.setdefault(data[a]['sets'][b][2], []).append(n)
    for kind, members in groups.items():
        cycles = np.stack([cycle(data[todo[n][0]]['x'], res[n][0]) for n in members])
        shift, fit = synchronize(cycles, 1 if len(members) < 12 else 6)
        for n, s in zip(members, shift):
            ends, cost, count = res[n]
            period = np.diff(ends)
            # Rolling the average cycle right by s means its phase starts s earlier.
            moved = ends - s * np.r_[period[0], period]
            i, j = span(*todo[n])
            res[n] = (np.clip(moved, i, j - 1).astype(int), cost, count)
        print(NAMES[kind], len(members), 'shift spread %.2f fit %.2f' % (np.abs(shift).mean(), fit.mean()))
    pickle.dump({(data[a]['source'], data[a]['person'], data[a]['side'], data[a]['name'], b): r
                 for (a, b), r in zip(todo, res) if r}, open(out, 'wb'))
    q = np.array([r[1] for r in res if r])
    print(len(todo), 'sets', len(q), 'aligned, cost percentiles', np.percentile(q, [10, 50, 75, 90]).round(2))
    by = {}
    for (a, b), r in zip(todo, res):
        if r:
            by.setdefault(data[a]['sets'][b][4], []).append(r[1])
    print('one arm of an alternating set:', sum(r is not None and r[2] != data[a]['sets'][b][3] for (a, b), r in zip(todo, res)))
    print({k[:22]: round(float(np.median(v)), 2) for k, v in sorted(by.items(), key=lambda v: np.median(v[1]))[-14:]})


if __name__ == '__main__':
    main(*sys.argv[1:])
