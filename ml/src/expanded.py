"""Train on original RecoFit MAT and MM-Fit watch arrays, not user recordings."""
from pathlib import Path
import csv
import json
import sys
import numpy as np
from scipy.io import loadmat
from sklearn.metrics import classification_report
from sklearn.neural_network import MLPClassifier
from sklearn.preprocessing import StandardScaler
from sklearn.utils.class_weight import compute_sample_weight
from recofit import features

COLUMNS = {
    "Bicep Curl": [4, 5, 67], "Lateral Raise": [25], "Shoulder Press": [45],
    "Overhead Tricep Extensions": [33], "Squats": [17, 50, 51, 52, 53],
    "Push Ups": [37, 38], "Lunges": [29], "Dumbbell Rows": [14, 15, 16],
    "Sit Ups": [48, 49], "Jumping Jacks": [23], "Chest Press": [9], "Dips": [12],
    "Kettlebell Swings": [24], "Burpees": [7], "Russian Twists": [43],
    "Other": [1, 11, 18, 31, 35, 40, 42, 56, 70],
}
MM = dict(zip("bicep_curls lateral_shoulder_raises dumbbell_shoulder_press tricep_extensions squats pushups lunges dumbbell_rows situps jumping_jacks".split(), list(COLUMNS)[:10]))


def recofit(path):
    data = loadmat(path, squeeze_me=True, struct_as_record=False)['subject_data']
    for person, row in enumerate(data):
        for col, cell in enumerate(row):
            for r in np.atleast_1d(cell):
                if not hasattr(r, 'data'):
                    continue
                a, w = r.data.accelDataMatrix, r.data.gyroDataMatrix
                if min(a.ndim, w.ndim) != 2:
                    continue
                n = min(len(a), len(w), 4500)
                if n >= 300:
                    yield person, col, np.hstack([a[:n, 1:4], np.deg2rad(w[:n, 1:4])]).astype('f'), int(r.activityReps)


def mmfit(folder):
    paths = sorted(folder.rglob('w*_labels.csv'))
    if len(paths) != 21:
        raise ValueError('Expected one labels file for each MM-Fit workout w00–w20')
    for path in paths:
        workout = path.name.split('_')[0]
        labels = list(csv.reader(path.open()))
        for hand in ('l', 'r'):
            prefix = str(path.parent / f'{workout}_sw_{hand}_')
            a, w = [np.load(prefix + sensor + '.npy') for sensor in ('acc', 'gyr')]
            for start, end, reps, name in labels:
                # MM-Fit label bounds are video frames, timestamps are milliseconds.
                i, j = np.searchsorted(a[:, 0], [int(start), int(end)])
                if j >= len(a) or j <= i:
                    continue
                t = np.arange(a[i, 1], a[j, 1], 20)
                if len(t) < 300 or t[0] < w[0, 1] or t[-1] > w[-1, 1]:
                    continue
                values = np.stack([np.interp(t, s[:, 1], s[:, k]) for s in (a, w)
                                   for k in (2, 3, 4)], axis=1)
                values[:, :3] /= 9.80665
                yield 100 + int(workout[1:]), MM[name], values, int(reps)


def clips(source, folder):
    names = {c: name for name, cols in COLUMNS.items() for c in cols}
    for person, col, array, reps in source:
        if col in names:
            yield person, names[col], array, reps
    yield from mmfit(folder)


def dataset(records):
    windows, labels, people = [], [], []
    for person, name, array, _ in records:
        for i in range(0, min(len(array)-299, 1500), 300 if name == "Other" else 100):
            clip = array[i:i+300]
            if np.isfinite(clip).all():
                windows.append(clip)
                labels.append(name)
                people.append(person)
    x = np.concatenate([features(b[:, :, :3], b[:, :, 3:])
                        for b in np.array_split(np.stack(windows), 24)])
    return x, np.array(labels), np.array(people)


def fit(x, y, groups, dest):
    valid = groups % 5 == 0
    scaler = StandardScaler().fit(np.log1p(x[~valid]))
    inputs = scaler.transform(np.log1p(x))
    model = MLPClassifier((96, 64), max_iter=120, random_state=42, batch_size=256,
                          early_stopping=True, n_iter_no_change=12)
    weights = compute_sample_weight('balanced', y[~valid]) ** 0.65
    model.fit(inputs[~valid], y[~valid], sample_weight=weights)
    print(len(x), len(y[valid]), 'MM-Fit windows', sum(groups >= 100))
    print(classification_report(y[valid], model.predict(inputs[valid]), zero_division=0))
    layers = [dict(weights=w.T.round(7).tolist(), bias=b.round(7).tolist())
              for w, b in zip(model.coefs_, model.intercepts_)]
    bundle = json.loads(dest.read_text())
    bundle['expanded'] = dict(labels=model.classes_.tolist(), mean=scaler.mean_.tolist(),
                              scale=scaler.scale_.tolist(), layers=layers)
    dest.write_text(json.dumps(bundle, separators=(',', ':')) + '\n')


if __name__ == '__main__':
    mat, mm, output = map(Path, sys.argv[1:])
    fit(*dataset(clips(recofit(mat), mm)), output)
