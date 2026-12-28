"""Train the offline watch classifier from Microsoft's RecoFit single-activity MAT."""
import argparse
import json
from pathlib import Path

import numpy as np
from scipy.io import loadmat
from sklearn.ensemble import ExtraTreesClassifier
from sklearn.metrics import classification_report

# Zero-based activity columns in the pinned 50 Hz release.
GROUPS = {"Bicep Curl": [4, 5, 67], "Lateral Raise": [25],
          "Shoulder Press": [45], "Overhead Tricep Extensions": [33],
          "Other": [1, 3, 9, 11, 13, 17, 18, 24, 31, 37, 40, 44, 50, 56, 70]}


def features(a, w):
    # Invariant to fixed sensor axis rotations. Match AutoDetect.swift.
    norm = lambda x: np.sqrt(np.sum(x*x, axis=-1))
    signals = [norm(a), norm(w), np.abs((a*w).sum(axis=-1))]
    for x in [a, w]:
        for lag in [5, 25, 50]:
            signals.append(norm(x[:, lag:] - x[:, :-lag]))
    out = []
    for s in signals:
        out.extend([s.mean(axis=1), s.std(axis=1)])
        out.extend(np.sort(s, axis=1)[:, int(p*s.shape[1])] for p in [0.1, 0.5, 0.9])
    return np.stack(out, axis=1)


def extract(path):
    mat = loadmat(path, squeeze_me=True, struct_as_record=False)
    data = mat['subject_data']
    assert mat['Fs'] == 50 and data.shape[1] == 75
    windows, labels, people = [], [], []
    for label, columns in GROUPS.items():
        for col in columns:
            for person, cell in enumerate(data[:, col]):
                for rec in np.atleast_1d(cell):
                    if not hasattr(rec, 'data'):
                        continue
                    acc = rec.data.accelDataMatrix
                    gyro = rec.data.gyroDataMatrix
                    if min(acc.ndim, gyro.ndim) != 2:
                        continue
                    n = min(len(acc), len(gyro))
                    for i in range(0, min(n-299, 1500), 200 if label == 'Other' else 100):
                        clip = np.hstack([acc[i:i+300, 1:4], gyro[i:i+300, 1:4]])
                        if np.isfinite(clip).all():
                            windows.append(clip)
                            labels.append(label)
                            people.append(person)
    x = np.stack(windows).astype(float)
    print(x.shape, np.percentile(np.linalg.norm(x[:, :, :3], axis=2), [10,50,90]),
          np.percentile(np.linalg.norm(x[:, :, 3:], axis=2), [10,50,90]))
    return features(x[:, :, :3], np.deg2rad(x[:, :, 3:])), np.array(labels), np.array(people)


def train(x, y, people, output):
    # Never split overlapping windows from one person across train and evaluation.
    test = people % 5 == 0
    model = ExtraTreesClassifier(n_estimators=48, max_depth=14, min_samples_leaf=4,
                                 class_weight='balanced', random_state=42)
    model.fit(x[~test], y[~test])
    threshold = 0.55
    scores = model.predict_proba(x[test])
    predicted = model.classes_[scores.argmax(axis=1)].copy()
    predicted[(scores.max(axis=1) < threshold) | (x[test, 5] <= 0.15)] = 'Other'
    print(classification_report(y[test], predicted))
    trees = []
    for estimator in model.estimators_:
        tree = estimator.tree_
        nodes = []
        for i, left in enumerate(tree.children_left):
            if left < 0:
                weights = tree.value[i, 0]
                nodes.append([-1, *np.round(weights / weights.sum(), 7).tolist()])
            else:
                nodes.append([int(tree.feature[i]), float(tree.threshold[i]),
                              int(left), int(tree.children_right[i])])
        trees.append(nodes)
    output.write_text(json.dumps(dict(labels=model.classes_.tolist(),
                                      threshold=threshold, trees=trees), separators=(',', ':')))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('mat', type=Path)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    train(*extract(args.mat), args.output)
