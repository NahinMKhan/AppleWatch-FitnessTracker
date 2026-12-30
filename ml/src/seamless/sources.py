"""Convert public datasets to one format: 50 Hz, Core Motion sign, g and rad/s.

Each recording is a dict: source, person, side, x (N, 6 float32: total
acceleration, angular velocity) and sets [(start_s, end_s, raw label, reps)].
reps is -1 when unknown. Time outside sets is treated as non-exercise only
when `continuous` is true. Sensor axes are untouched here, see frames.py.
"""
from pathlib import Path
import csv
import pickle
import re
import sys
import numpy as np

FS = 50
G = 9.80665


def resample(t, v, t0=None, t1=None):
    keep = np.concatenate([[True], np.diff(t) > 0]) & np.isfinite(v).all(axis=1)
    t, v = t[keep], v[keep]
    grid = np.arange(t[0] if t0 is None else t0, t[-1] if t1 is None else t1, 1 / FS)
    # Average before thinning so faster sensors do not alias.
    rate = 1 / max(1e-4, np.median(np.diff(t)))
    k = int(round(rate / FS))
    if k > 1:
        kernel = np.ones(k) / k
        v = np.stack([np.convolve(c, kernel, 'same') for c in v.T], axis=1)
    return grid, np.stack([np.interp(grid, t, c) for c in v.T], axis=1)


def record(source, person, x, sets, continuous, side='', name=''):
    return dict(source=source, person=person, side=side, name=name, x=x.astype('f4'),
                sets=sets, continuous=continuous)


def recofit(path):
    """Continuous sessions. Specific force is negated to match Core Motion."""
    from scipy.io import loadmat
    data = loadmat(path, squeeze_me=True, struct_as_record=False)['subject_data']
    for cell in data:
        for visit in np.atleast_1d(cell):
            a, w = visit.data.accelDataMatrix, visit.data.gyroDataMatrix
            if min(a.ndim, w.ndim) != 2:
                continue
            n = min(len(a), len(w))
            x = np.hstack([-a[:n, 1:4], np.deg2rad(w[:n, 1:4])])
            origin = a[0, 0]
            sets = [(float(r[1]) - origin, float(r[2]) - origin, str(r[0]), int(r[4]))
                    for r in np.atleast_2d(visit.activityStartMatrix)]
            yield record('recofit', f'r{visit.subjectID}', np.nan_to_num(x), sets, True,
                         side=str(visit.masterToken), name=str(visit.fileIndex))


def mmfit(folder):
    # Workouts from one person share an id (split published by the authors).
    for path in sorted(Path(folder).glob('w*_labels.csv')):
        w = path.name[:3]
        labels = list(csv.reader(path.open()))
        for hand in 'lr':
            a, g = [np.load(path.parent / f'{w}_sw_{hand}_{s}.npy') for s in ('acc', 'gyr')]
            ms = lambda s: s[:, 1].astype(float) / 1000
            t0, t1 = max(ms(a)[0], ms(g)[0]), min(ms(a)[-1], ms(g)[-1])
            _, av = resample(ms(a), a[:, 2:5].astype(float), t0, t1)
            _, gv = resample(ms(g), g[:, 2:5].astype(float), t0, t1)
            n = min(len(av), len(gv))
            sets = []
            for start, end, reps, name in labels:
                i, j = np.searchsorted(a[:, 0], [int(start), int(end)])
                if j < len(a):
                    sets.append((ms(a)[i] - t0, ms(a)[j] - t0, name, int(reps)))
            yield record('mmfit', w, np.hstack([-av[:n] / G, gv[:n]]), sets, True, side=hand, name=w)


def myogym(path):
    from scipy.io import loadmat
    m = loadmat(path, variable_names=['raw_data', 'raw_data_labels'])
    raw, lab = m['raw_data'].astype(float), m['raw_data_labels'].astype(int)
    x = np.hstack([-raw[:, 10:13], np.deg2rad(raw[:, 14:17])])
    for person in range(1, 11):
        rows = np.flatnonzero(lab[:, 1] == person)
        ex = lab[rows, 0]
        cut = np.flatnonzero(np.diff(ex)) + 1
        pieces = [(s, e, ex[s]) for s, e in zip(np.r_[0, cut], np.r_[cut, len(ex)]) if ex[s] != 99]
        count = {k: sum(p[2] == k for p in pieces) for _, _, k in pieces}
        sets = [(s / FS, e / FS, f'myo{k}', 10 if count[k] == 1 else -1) for s, e, k in pieces]
        yield record('myogym', f'y{person}', x[rows], sets, True, side='r')


def applewatch(folder):
    """Kaggle gym-workout-imu-dataset (MIT): one set per file, Apple Watch, left wrist."""
    import pandas as pd
    for path in sorted(Path(folder).glob('*/*.csv')):
        m = re.match(r'(\d+)_(.+?)_W.*?_S\d+_R?(\d+)-', path.name)
        d = pd.read_csv(path)
        cols = [c for k in ('acceleration', 'gravity', 'rotationRate') for c in
                (f'wristMotion_{k}X', f'wristMotion_{k}Y', f'wristMotion_{k}Z')]
        d = d.dropna(subset=cols)
        v = d[cols].to_numpy(float)
        if np.median(np.linalg.norm(v[:, 3:6], axis=1)) > 5:       # three files are in m/s2
            v[:, :6] /= 9.80665
        _, x = resample(d.secondsElapsed.to_numpy(float), np.hstack([v[:, :3] + v[:, 3:6], v[:, 6:]]))
        yield record('applewatch', 'a1', x, [(0, len(x) / FS, m[2], int(m[3]))], False, side='l', name=path.stem)


def bigthree(folder):
    """BigThree100 (CC BY 4.0): Apple Watch sets filmed and labelled by trainers."""
    import pandas as pd
    reps = {}
    for path in Path(folder).glob('Labels*/*Labeling*.csv'):
        for row in csv.DictReader(path.open(encoding='utf-8-sig')):
            n = (row.get('#Reps') or '').strip()
            if n.isdigit() and int(n) > 0:
                reps[row['SetID'].strip()] = int(n)
    for path in sorted(Path(folder).glob('P*/*.csv')):
        m = re.match(r'P(\d+)(BP|SQ|DL)\d', path.stem)
        d = pd.read_csv(path).dropna()
        if not m or len(d) < 300:
            continue
        cols = [k + c for k in ('acceleration', 'gravity', 'rotationRate') for c in 'XYZ']
        v = d[cols].to_numpy(float)
        _, x = resample(d.seconds_elapsed.to_numpy(float), np.hstack([v[:, :3] + v[:, 3:6], v[:, 6:]]))
        yield record('bigthree', f'b{m[1]}', x, [(0, len(x) / FS, m[2], reps.get(path.stem, -1))], False, side='l', name=path.stem)


def crossfit(folder):
    # One file per repetition. Their names carry the count, so a listing
    # (rep_files.txt) is enough and the 5,470 files need not be downloaded.
    reps = {}
    for name in (Path(folder) / 'rep_files.txt').read_text().splitlines():
        m = re.match(r'(.+)_(\d+)_(\d+)\.npy$', name)
        reps[m[1], m[2]] = reps.get((m[1], m[2]), 0) + 1
    for p in sorted(Path(folder).rglob('np_exercise_data/*/*.npy')):
        m = re.match(r'(.+)_(\d+)\.npy$', p.name)
        v = np.load(p)[:6].T.astype(float)
        _, x = resample(np.arange(len(v)) / 100, np.hstack([-v[:, :3] / G, v[:, 3:]]))
        yield record('crossfit', f'c{m[2]}', x, [(0, len(x) / FS, m[1], reps.get((m[1], m[2]), -1))], False, name=p.stem)


def cara(folder):
    for p in sorted(Path(folder).rglob('*.csv')):
        m = re.match(r'\d+_(P\d+)_(.+)_(\d+)\.csv$', p.name)
        if not m:
            continue
        v = np.loadtxt(p, delimiter=',')
        _, x = resample((v[:, 0] - v[0, 0]) / 1000, np.hstack([-v[:, 1:4] / G, v[:, 4:7]]))
        if len(x) >= 2 * FS:
            yield record('cara', f'k{m[1]}', x, [(0, len(x) / FS, m[2], int(m[3]))], False, name=p.stem)


def wisdm(folder):
    names = dict(line.split(' = ') for line in (Path(folder) / 'activity_key.txt').read_text().strip().splitlines() if ' = ' in line)
    names = {v.strip(): k for k, v in names.items()}

    def load(path):
        out = {}
        for line in path.read_text().splitlines():
            f = line.strip(' ;').split(',')
            if len(f) == 6:
                out.setdefault(f[1], []).append([float(f[2]) / 1e9, *map(float, f[3:])])
        return {k: np.array(v) for k, v in out.items()}
    for p in sorted((Path(folder) / 'raw/watch/accel').glob('*.txt')):
        person = p.name.split('_')[1]
        acc, gyr = load(p), load(Path(folder) / f'raw/watch/gyro/data_{person}_gyro_watch.txt')
        for k in sorted(acc.keys() & gyr.keys()):
            a, w = acc[k], gyr[k]
            a, w = a[np.argsort(a[:, 0])], w[np.argsort(w[:, 0])]
            t0, t1 = max(a[0, 0], w[0, 0]), min(a[-1, 0], w[-1, 0])
            if not 60 < t1 - t0 < 400:
                continue
            x = np.hstack([-resample(a[:, 0], a[:, 1:], t0, t1)[1] / G, resample(w[:, 0], w[:, 1:], t0, t1)[1]])
            yield record('wisdm', f'w{person}', x, [], True, name=names[k])


def ulift(folder):
    """35 people, 15 exercises, whole sessions. One wrist accelerometer, no gyroscope."""
    names = dict(enumerate('SQUAT PUSH_UP LUNGE JUMPING_JACK BENCH_PRESS GOOD_MORNING DEADLIFT PUSH_PRESS BACK_SQUAT '
                           'ARM_CURL BB_MILITARY_PRESS BB_BENT_OVER_ROW BURPEE LEG_RAISED_CRUNCH LATERAL_RAISE'.split()))
    for whole in sorted(Path(folder).rglob('*_whole.csv')):
        stem = whole.name[:-len('_whole.csv')]
        v = np.loadtxt(whole, delimiter=',', usecols=(1, 2, 3, 4))
        origin = v[0, 0]
        t = (v[:, 0] - origin) / 1000
        # Bluetooth delivers samples in bursts. Even out the times within each second.
        gap = np.flatnonzero(np.diff(t) > 1) + 1
        for s, e in zip(np.r_[0, gap], np.r_[gap, len(t)]):
            if e - s > 60:
                k = np.r_[np.arange(s, e - 1, 60), e - 1]
                t[s:e] = np.interp(np.arange(s, e), k, np.maximum.accumulate(t[k]))
        sets = []
        for p in sorted(whole.parent.glob(f'{stem}_segment*.csv')):
            kind = p.stem.rsplit('_', 1)[1]
            if kind == 'rest':
                continue
            rows = p.read_text().splitlines()
            info = p.with_suffix('.info').read_text().splitlines()
            a, b = [(int(r.split(',')[1]) - origin) / 1000 for r in (rows[0], rows[-1])]
            sets.append((a, b, 'ulift ' + names[int(kind)], int(info[1].split(',')[2])))
        _, a = resample(t, v[:, 1:] / G)
        # The board sat with its z axis reversed. See frames.py for the target frame.
        x = np.hstack([a * [1, 1, -1], np.zeros_like(a)])
        yield record('ulift', f'u{re.search(r"[0-9]+", stem)[0]}', x, sorted(sets), True, name=stem)


if __name__ == '__main__':
    kind, source, out = sys.argv[1:]
    records = list(globals()[kind](source))
    pickle.dump(records, open(out, 'wb'), protocol=5)
    people = {r['person'] for r in records}
    print(kind, len(records), 'recordings', len(people), 'ids', sum(len(r['sets']) for r in records), 'sets',
          round(sum(len(r['x']) for r in records) / FS / 3600, 1), 'h, |a| median',
          round(float(np.median(np.concatenate([np.linalg.norm(r['x'][::50, :3], axis=1) for r in records]))), 3),
          '|w| p90', round(float(np.percentile(np.concatenate([np.linalg.norm(r['x'][::50, 3:], axis=1) for r in records]), 90)), 2))
