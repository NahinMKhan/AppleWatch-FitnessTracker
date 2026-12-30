"""Add labelled Apple Watch sets to the training data and locate their repetitions.

usage: own.py all.pkl reps.pkl model.pt folder out-data.pkl out-reps.pkl
folder holds CSVs exported by the app. Sets whose name was never confirmed, or
that were added by hand without motion, are skipped. The label covers the whole file, so only the located repetitions count
as certain exercise.
"""
import csv
import pickle
import sys
from pathlib import Path
import numpy as np
from align import bounds, job
from evaluate import watch_csv
from frames import NAMES

SAME = {'Hammer Curl': 'Bicep Curl', 'Reverse Curl': 'Bicep Curl'}      # grip.py tells them apart


def read(folder):
    for path in sorted(Path(folder).glob('*.csv')):
        with path.open() as f:
            row = next(csv.DictReader(f), None)
        name = SAME.get(row['label'], row['label']) if row and row.get('label') else None
        if name not in NAMES or row.get('label_confirmed') == '0' or row.get('recording_mode') == 'manual':
            continue
        reps = int(row['completed_reps']) if (row.get('completed_reps') or '').isdigit() else -1
        x = watch_csv(path)
        yield dict(source='own', person=row.get('participant_id', ''), side='', name=path.stem, x=x,
                   active=np.full(len(x), -1, 'i1'), label=np.full(len(x), NAMES.index(name), 'i2'),
                   sets=[(0, len(x), NAMES.index(name), reps, row['label'])], split='own', flip='')


def main(data, reps, model, folder, out, out_reps):
    data, ends = pickle.load(open(data, 'rb')), pickle.load(open(reps, 'rb'))
    data += read(folder)
    todo = [r for r in data if r['source'] in ('applewatch', 'own') and r['sets'][0][3] > 0]
    limits = [(0, len(r['x'])) if r['source'] == 'own' else b for r, b in zip(todo, bounds(todo, model))]
    for r, b in zip(todo, limits):
        found = b and job((r['x'], *b, *r['sets'][0][3:]))
        if found:
            ends[r['source'], r['person'], r['side'], r['name'], 0] = found
        if r['source'] == 'own':
            print(r['name'], r['sets'][0][4], r['sets'][0][3], 'ends (s)', found and (found[0] / 25).round(1).tolist())
    pickle.dump(data, open(out, 'wb'), protocol=5)
    pickle.dump(ends, open(out_reps, 'wb'))


if __name__ == '__main__':
    main(*sys.argv[1:])
