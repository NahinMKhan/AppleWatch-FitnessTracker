import unittest

import numpy as np

from decode import Config, Tracker
from frames import NAMES


class EdgeCheck(unittest.TestCase):
    def tracker(self, name):
        tracker = Tracker(Config())
        tracker.previous = NAMES.index(name) if name else None
        # Six identical cycles. The last peak is weaker than the others.
        tracker.motion = np.sin(np.arange(140)[:, None] * np.pi / 10)
        tracker.actives = [1.] * 140
        return tracker

    def test_borderline_last_peak(self):
        frames = [20, 40, 60, 80, 100, 120]
        odds = [1.] * 5 + [-5.375]
        for name in ('Shoulder Press', None, 'Chest Press'):
            with self.subTest(name=name):
                got, _ = self.tracker(name).edges(frames, odds)
                self.assertEqual(got, frames[:-1] if name == 'Chest Press' else frames)

    def test_regular_and_short_sets_are_preserved(self):
        for n in (2, 3, 4, 6):
            frames = list(range(20, 20 * (n + 1), 20))
            got, _ = self.tracker('Chest Press').edges(frames, [1.] * n)
            self.assertEqual(got, frames)


if __name__ == '__main__':
    unittest.main()
