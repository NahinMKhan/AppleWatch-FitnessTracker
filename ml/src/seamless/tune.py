"""Choose decoder constants on validation people, never on test people."""
import itertools
import pickle
import sys
from concurrent.futures import ProcessPoolExecutor
from dataclasses import replace
import numpy as np
from decode import HOP, Config, Tracker
from evaluate import infer, load

CACHE = []


def score(c):
    exact = near = total = found = truth = false = names = 0
    hours = 0
    for source, act, k, rep, move, lab, sets in CACHE:
        t = Tracker(c, k.shape[1], live=False)
        for f in zip(act, k, rep, move):
            t.add(*f)
        t.close()
        used = set()
        loose = source in ('bigthree', 'applewatch')
        for i, j, kind, reps in sets:
            truth += 1
            o = [(min(s.end, j) - max(s.start, i), n) for n, s in enumerate(t.sets) if n not in used]
            best = max(o, default=(0, -1))
            total += reps > 0
            if best[0] <= (0 if loose else .5 * (j - i)):
                continue
            used.add(best[1])
            s = t.sets[best[1]]
            found += 1
            names += s.score.argmax() == kind
            if reps > 0:
                exact += len(s.reps) == reps
                near += abs(len(s.reps) - reps) <= 1
        for n, s in enumerate(t.sets):
            false += n not in used and ((lab[s.start:s.end] == 0).mean() > .5 or loose)
        hours += (lab == 0).sum() * HOP / 3600
    return dict(found=found / truth, named=names / truth, exact=exact / total, near=near / total, false_per_hour=false / max(hours, 1e-6))


def init(cache):
    CACHE.extend(cache)


def cache(model, data, reps, split, sources):
    import torch
    torch.set_num_threads(8)
    net, ends, out = load(model), pickle.load(open(reps, 'rb')), []
    for r in pickle.load(open(data, 'rb')):
        if r['split'] != split or r['source'] not in sources:
            continue
        sets = []
        for b, (i, j, kind, n, _) in enumerate(r['sets']):
            e = ends.get((r['source'], r['person'], r['side'], r['name'], b))
            sets.append((i // 4, j // 4, kind, e[2] if e and n > 0 else n))
        out.append((r['source'], *infer(net, r['x']), r['active'][3::4], sets))
    return out


if __name__ == '__main__':
    model, data, reps = sys.argv[1:4]
    rows = cache(model, data, reps, 'val', ('recofit', 'mmfit', 'myogym', 'wisdm', 'bigthree'))
    goal = lambda m: m['near'] + .5 * m['exact'] + .5 * m['found'] - .04 * min(m['false_per_hour'], 20)
    best = Config()
    with ProcessPoolExecutor(8, initializer=init, initargs=(rows,)) as pool:
        for grid in [dict(on=(.6, .8, .9), off=(.2, .35, .5), smooth=(.06, .12, .2)),
                     dict(bias=(.5, .7, 1), steady=(3, 5, 8), alike=(1, 2, 3)),
                     dict(quiet=(4, 5, 6.5), open_reps=(3, 4), back=(3.5, 5, 7))]:
            options = [replace(best, **dict(zip(grid, v))) for v in itertools.product(*grid.values())]
            results = list(pool.map(score, options))
            k = int(np.argmax([goal(m) for m in results]))
            best = options[k]
            print(best, {a: round(float(b), 3) for a, b in results[k].items()}, flush=True)
