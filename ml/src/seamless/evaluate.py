"""Held-out people only. Reports naming, counting and unattended set detection."""
import argparse
import collections
import csv
import pickle
from pathlib import Path
import numpy as np
import torch
from decode import Config, HOP, Tracker, count
from frames import NAMES
from model import Net
from prepare import halve

WATCH = {'curls2': (0, 10), 'lateral': (1, 10), 'press': (3, None), 'press2': (3, 10), 'tri': (4, 10), 'tri2': (4, 10),
         'push': (10, 10), 'push2': (10, 9), 'six': (None, 6), 'testBDE': (None, 7), 'test72D': (None, 12), 'test3C8': (None, 8)}


# These files stop on the last repetition. Nobody does, and its peak needs a moment to complete.
CUT = ('bigthree', 'crossfit')


def rested(x, seconds=3):
    """The same recording with the arm held still at the end."""
    hold = np.random.default_rng(0).normal(0, .01, (25 * seconds, 6))
    hold[:, :3] += x[-12:, :3].mean(0)
    return np.vstack([x[:len(x) // 4 * 4], hold]).astype('f4')


def load(path):
    b = torch.load(path, weights_only=False)
    net = Net(len(b['names']), b['width'])
    net.load_state_dict(b['state'], strict=False)
    return net.eval()


@torch.no_grad()
def infer(net, x):
    n = len(x) // 4 * 4
    a, k, r = net(torch.from_numpy(x[:n].T.copy())[None])
    motion = x[:n].reshape(-1, 4, 6).mean(1)
    return torch.sigmoid(a)[0].numpy(), torch.log_softmax(k, 1)[0].T.numpy(), torch.sigmoid(r)[0].numpy(), motion


def watch_csv(path):
    rows = list(csv.DictReader(open(path)))
    v = lambda *k: np.array([[float(r[c]) for c in k] for r in rows])
    a = v('ax_g', 'ay_g', 'az_g') + v('gravity_x_g', 'gravity_y_g', 'gravity_z_g')
    return halve(np.hstack([a, v('gx_rad_s', 'gy_rad_s', 'gz_rad_s')])).astype('f4')


def main():
    p = argparse.ArgumentParser()
    p.add_argument('model')
    p.add_argument('data')
    p.add_argument('--reps', required=True)
    p.add_argument('--split', default='test')
    p.add_argument('--watch', type=Path)
    p.add_argument('--confusion', action='store_true')
    a = p.parse_args()
    torch.set_num_threads(4)
    net, c = load(a.model), Config()
    if a.watch:
        print('Real watch sets (never trained on)')
        for name, (kind, reps) in WATCH.items():
            act, k, r, m = infer(net, watch_csv(a.watch / f'{name}.csv'))
            t = Tracker(c, len(NAMES))
            for f in zip(act, k, r, m):
                t.add(*f)
            t.close()
            got = [(NAMES[s.score.argmax()], len(s.reps)) for s in t.sets]
            print(f'  {name:8s} truth {NAMES[kind] if kind is not None else "?"} x{reps}  -> {got}')
    data = [r for r in pickle.load(open(a.data, 'rb')) if r['split'] == a.split]
    named, counts, wrong = collections.defaultdict(list), collections.defaultdict(list), collections.Counter()
    seg = collections.defaultdict(lambda: np.zeros(5))
    delay = []
    ends = pickle.load(open(a.reps, 'rb'))
    for r in data:
        act, k, rep, move = infer(net, rested(r['x']) if r['source'] in CUT else r['x'])
        for b, (i, j, kind, reps, raw) in enumerate(r['sets']):
            one = ends.get((r['source'], r['person'], r['side'], r['name'], b))
            reps = one[2] if one and reps > 0 else reps   # alternating sets: this wrist only
            i4, j4 = i // 4, j // 4
            w = act[i4:j4, None] * (act[i4:j4, None] > .5)
            total = (k[i4:j4] * w).sum(0)
            top = np.argsort(-total)
            if NAMES[kind] != 'Other':
                named[r['source'], NAMES[kind]].append((top[0] == kind, kind in top[:3]))
                if top[0] != kind:
                    wrong[NAMES[kind], NAMES[top[0]]] += 1
            if reps > 0:
                # The peak for the last repetition may land just after the label.
                counts[r['source'], NAMES[kind]].append(count(rep[i4:j4 + 7], move[i4:j4 + 7], act[i4:j4 + 7], c) - reps)
        if r['source'] in ('recofit', 'mmfit', 'myogym', 'wisdm'):
            t = Tracker(c, len(NAMES))
            for f in zip(act, k, rep, move):
                t.add(*f)
            t.close()
            q = seg[r['source']]
            truth = [(i // 4, j // 4) for i, j, *_ in r['sets']]
            lab = r['active'][3::4]
            hit = set()
            for p_ in t.sets:
                ov = [max(0, min(p_.end, j) - max(p_.start, i)) / max(1, max(p_.end, j) - min(p_.start, i)) for i, j in truth]
                m = int(np.argmax(ov)) if ov else -1
                if ov and ov[m] > .5 and m not in hit:
                    hit.add(m)
                    delay.append((p_.confirmed - truth[m][0]) * HOP)
                elif (lab[p_.start:p_.end] == 0).mean() > .5:
                    q[2] += 1
            q += [len(truth), len(hit), 0, (lab == 0).sum() * HOP / 3600, 0]
    print('\nNaming (whole set) and counting')
    by = collections.defaultdict(lambda: [[], []])
    for (src, name), v in named.items():
        by[src][0] += v
        by['class ' + name][0] += v
    for (src, name), v in counts.items():
        by[src][1] += v
        by['class ' + name][1] += v
    for key, (n, d) in sorted(by.items()):
        d = np.abs(np.array(d))
        n = np.array(n, float).reshape(-1, 2)
        print(f'  {key:34s} sets {len(n):4d} top1 {n[:, 0].mean() if len(n) else 0:5.0%} top3 {n[:, 1].mean() if len(n) else 0:5.0%}'
              + (f' | counted {len(d):4d} exact {np.mean(d == 0):4.0%} within1 {np.mean(d <= 1):4.0%} mae {d.mean():.2f}' if len(d) else ''))
    print('\nUnattended detection')
    for src, q in seg.items():
        print(f'  {src:8s} found {int(q[1])}/{int(q[0])} false {int(q[2])} in {q[3]:.1f} idle h')
    print('  seconds from start of set to confirmation: median %.1f p90 %.1f' % tuple(np.percentile(delay or [0], [50, 90])))
    if a.confusion:
        print(wrong.most_common(25))


if __name__ == '__main__':
    main()
