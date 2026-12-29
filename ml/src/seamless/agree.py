"""Keep repetition positions that two independently trained networks agree on.

Sets where they differ by a whole repetition are left out of the counting
loss. They still train set detection and naming.
"""
import pickle
import sys
import numpy as np


def main(first, second, out):
    a, b = (pickle.load(open(f, 'rb')) for f in (first, second))
    merged, dropped = {}, 0
    for k, (ends, cost, n) in b.items():
        other = a[k][0]
        gap = np.median(np.diff(ends)) if n > 1 else 25
        same = len(other) == len(ends) and np.abs(np.asarray(other) - ends).max() < .5 * max(gap, 1)
        dropped += not same
        merged[k] = (ends, cost if same else 1., n)
    pickle.dump(merged, open(out, 'wb'))
    print(len(merged), 'sets, left out', dropped)


if __name__ == '__main__':
    main(*sys.argv[1:])
