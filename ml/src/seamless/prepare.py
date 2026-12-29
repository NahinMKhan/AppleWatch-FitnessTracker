"""Pack every recording at 25 Hz with per-frame targets into one file."""
import pickle
import sys
from pathlib import Path
import numpy as np
from frames import HALF, IDLE, LOOKUP, UNKNOWN_WEAR, canonical, split

RATE = 25


def halve(x):
    n = len(x) // 2 * 2
    return (x[:n:2] + x[1:n:2]) / 2


def prepare(folder, sources):
    out, rows = [], {}
    for source in sources:
        for r in pickle.load(open(Path(folder) / f'{source}.pkl', 'rb')):
            if source == 'recofit':
                r['row'] = rows.setdefault(r['person'], len(rows))
            x = halve(canonical(r)).astype('f4')
            # -1 unlabelled, 0 not exercising, 1 exercising
            active = np.full(len(x), 0 if r['continuous'] and source != 'recofit' else -1, 'i1')
            label = np.full(len(x), -1, 'i2')
            sets = []
            for start, end, raw, reps in r['sets']:
                i, j = max(0, int(start * RATE)), min(len(x), int(end * RATE))
                if j - i < RATE:
                    continue
                if raw in IDLE:
                    active[i:j] = 0
                elif raw in LOOKUP:
                    # Kaggle files include unlabelled setup time around the set.
                    active[i:j] = -1 if source in ('applewatch', 'bigthree') else 1
                    label[i:j] = LOOKUP[raw]
                    if raw in HALF or reps <= 0:
                        reps = -1
                    sets.append((i, j, LOOKUP[raw], reps, raw))
                else:
                    active[i:j] = -1
            if source == 'wisdm':
                active[:] = 0
            out.append(dict(source=source, person=r['person'], side=r['side'], name=r['name'], x=x, active=active,
                            label=label, sets=sets, split=split(r), flip='any' if source in UNKNOWN_WEAR else 'y' if source == 'bigthree' else ''))
    return out


if __name__ == '__main__':
    folder, *sources = sys.argv[1:]
    data = prepare(folder, sources)
    pickle.dump(data, open(Path(folder) / 'all.pkl', 'wb'), protocol=5)
    for s in ('train', 'val', 'test'):
        d = [r for r in data if r['split'] == s]
        print(s, len(d), 'recordings', sum(len(r['sets']) for r in d), 'sets',
              round(sum(len(r['x']) for r in d) / RATE / 3600, 1), 'h', len({r['person'] for r in d}), 'ids')
