"""Second pass over repetition positions, using a trained network.

align.py works on one set at a time. A network trained on its output has seen
how everyone performs an exercise, so it can correct sets that were located
badly. The labelled count is still enforced.
"""
import pickle
import sys
import numpy as np
from align import smooth
from evaluate import infer, load

LAG = 2
LOOSE = ('applewatch', 'bigthree', 'own')


def place(p, n):
    """Choose n frames maximizing rep evidence at a plausible, steady tempo."""
    T = len(p)
    gain = np.log(p + .02) - np.log(1.02 - p)
    mean = T / n
    lo, hi = max(2, int(.4 * mean)), max(4, int(np.ceil(2.2 * mean)))
    gaps = np.arange(lo, hi + 1)
    tempo = 1.5 * np.log(gaps / mean) ** 2
    D = gain - .5 * np.maximum(0, np.arange(T) / mean - 1.5)
    back = np.zeros((n, T), int)
    for k in range(1, n):
        prev = np.full((len(gaps), T), -np.inf)
        for g, G in enumerate(gaps):
            if G < T:
                prev[g, G:] = D[:T - G] - tempo[g]
        b = prev.argmax(0)
        back[k] = gaps[b]
        D = prev[b, np.arange(T)] + gain
    D = D - .5 * np.maximum(0, (T - 1 - np.arange(T)) / mean - 1)
    if not np.isfinite(D.max()):
        return None
    e = [int(D.argmax())]
    for k in range(n - 1, 0, -1):
        e.append(e[-1] - back[k, e[-1]])
    return np.array(e[::-1])


def slide(x, e, limits, points=16):
    """N repetitions have N + 1 boundaries, and all of them look alike.

    Move the chosen chain by whole repetitions until each boundary closes a
    movement that resembles the others, so that getting into position is never
    counted and the last repetition is. x and e use 25 Hz frames.
    """
    s = smooth(x * np.array([1, 1, 1, .3, .3, .3]), 7)
    gap = int(np.median(np.diff(e)))
    e = [int(v) for v in e]

    def segment(a, b):
        i = np.round(np.linspace(a, b, points)).astype(int)
        return s[i.clip(0, len(s) - 1)]
    body = np.stack([segment(a, b) for a, b in zip(e[:-1], e[1:])])
    template = np.median(body, 0)
    cost = lambda a, b: ((segment(a, b) - template) ** 2).sum(1).mean()
    fit = lambda f: min(cost(f(g)[0], f(g)[1]) for g in np.linspace(.8, 1.3, 6) * gap)
    ends = lambda a: min(np.linspace(.8, 1.3, 11) * gap, key=lambda g: cost(a, a + g))
    moved = 0
    while moved < 2 and e[-1] + .8 * gap < limits[1]:
        # First segment against the one that would follow the last.
        if fit(lambda g: (e[-1], e[-1] + g)) >= .8 * fit(lambda g: (e[0] - g, e[0])):
            break
        e = e[1:] + [int(e[-1] + ends(e[-1]))]
        moved += 1
    while moved == 0 and e[0] - 1.8 * gap > limits[0]:
        if fit(lambda g: (e[0] - gap - g, e[0] - gap)) >= .8 * cost(e[-2], e[-1]):
            break
        e = [e[0] - gap] + e[:-1]
        moved -= 1
        break
    return np.array(e), moved


def main(data, reps, model, out, only=''):
    """only: comma separated sources to move, leaving the rest as they are."""
    import torch
    torch.set_num_threads(8)
    net, ends = load(model), pickle.load(open(reps, 'rb'))
    fresh, moved, weak, slid = {}, [], 0, []
    for r in pickle.load(open(data, 'rb')):
        keys = [(b, (r['source'], r['person'], r['side'], r['name'], b)) for b in range(len(r['sets']))]
        if not any(k in ends for _, k in keys):
            continue
        rep = infer(net, r['x'])[2]
        for b, key in keys:
            if key not in ends:
                continue
            if only and r['source'] not in only.split(','):
                fresh[key] = ends[key]
                continue
            old, cost, n = ends[key]
            i, j = r['sets'][b][:2]
            if r['source'] in LOOSE:
                gap = np.median(np.diff(old)) if n > 1 else 50
                i, j = max(i, int(old[0] - 1.6 * gap)), min(j, int(old[-1] + .8 * gap))
            lo, hi = i // 4 + LAG, min(len(rep), j // 4 + LAG + 3)
            e = place(rep[lo:hi], n) if hi - lo > 2 * n else None
            if e is None:
                fresh[key] = ends[key]
                continue
            p = float(rep[lo + e].mean())
            new = np.minimum((lo + e - LAG) * 4 + 3, len(r['x']) - 1)
            if n >= 4:
                new, by = slide(r['x'], new, (i, j + 12))
                new = np.clip(new, i, len(r['x']) - 1)
                slid.append((r['source'], by))
            moved.append(np.abs(new - old).mean() / max(1, np.diff(old).mean() if n > 1 else 1))
            least = .35 if only else .15
            weak += p < least
            # The second field gates training: positions without evidence are masked.
            fresh[key] = (new, 0. if p >= least else 1., n)
    pickle.dump(fresh, open(out, 'wb'))
    print(len(fresh), 'sets; moved, in repetitions:', np.percentile(moved, [25, 50, 75, 90, 97]).round(2), 'masked', weak)
    for s in sorted({s for s, _ in slid}):
        print(s, 'slid by', dict(zip(*np.unique([b for q, b in slid if q == s], return_counts=True))))


if __name__ == '__main__':
    main(*sys.argv[1:])
