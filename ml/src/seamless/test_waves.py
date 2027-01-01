"""Run with python -B ml/src/seamless/test_waves.py (NumPy alone)."""
import unittest
import numpy as np
from waves import describe, FIELDS


class WaveEvidence(unittest.TestCase):
    def setUp(self):
        t = np.arange(180)*2*np.pi/14
        self.x = np.stack([np.sin(t), np.cos(t), .3*np.cos(2*t),
                           -.4*np.cos(t), .7*np.sin(t), np.sin(2*t)], axis=1)
        self.a = np.ones(len(t))
        self.k = np.arange(35, 120, 14)
        self.r = np.full(len(t), .01)
        self.r[self.k] = .9

    def features(self, p, candidates=None):
        v = describe(self.x, self.a, self.r, p, p if candidates is None else candidates)
        self.assertEqual(v.dtype, np.float64)
        self.assertEqual(v.shape, (len(set(FIELDS)),))
        self.assertTrue(np.isfinite(v).all())
        return dict(zip(FIELDS, v))

    def test_missed_internal_rep_even_below_peak_floor(self):
        full = self.features(self.k)
        self.assertGreater(full['autocorr_strength'], .99)
        self.assertAlmostEqual(full['autocorr_count_excess'], 0., delta=.1)
        for i in range(1, len(self.k)-1):
            self.r[self.k] = .9
            self.r[self.k[i]] = .06
            missing = self.features(np.delete(self.k, i))
            self.assertGreater(missing['long_gap_split_support'], 1.)
            self.assertGreater(missing['long_gap_weak_peak'], 0.)
            self.assertAlmostEqual(missing['autocorr_count_excess'], 1., delta=.1)
            self.assertAlmostEqual(missing['strongest_unused_internal'], .06)

    def test_spurious_extra_peak(self):
        base = self.features(self.k)
        self.r[70] = .11
        extra = self.features(np.sort(np.r_[self.k, 70]))
        self.assertGreater(extra['double_peak_merge_support'], base['double_peak_merge_support']+1.)
        self.assertGreater(extra['merge_shape_gain'], 0.)
        self.assertAlmostEqual(extra['autocorr_count_excess'], -1., delta=.1)

    def test_edge_context(self):
        self.r[21] = .67
        self.r[133] = .5
        f = self.features(self.k, [])
        self.assertAlmostEqual(f['early_peak_support'], .67)
        self.assertAlmostEqual(f['late_peak_support'], .5)
        self.assertGreater(f['next_cycle_match'], .99)
        self.assertGreater(f['prior_cycle_match'], .99)

    def test_no_context_at_closure(self):
        for count in (2, 3):
            v = describe(np.zeros((count, 6)), np.zeros(3), np.zeros(3), [0,1,2], [])
            self.assertTrue(np.isfinite(v).all())
            f = dict(zip(FIELDS, v))
            self.assertEqual(f['first_cycle_coverage'], 0.)
            self.assertEqual(f['next_cycle_coverage'], 0.)
            self.assertEqual(f['autocorr_strength'], 0.)

    def test_invalid_signals(self):
        with self.assertRaises(ValueError):
            self.features([2,2,3])
        with self.assertRaises(ValueError):
            self.features([0,16,180])
        self.x[0,0] = np.nan
        with self.assertRaises(ValueError):
            self.features(self.k)

    def test_missing_candidates_and_short_set(self):
        k = self.k[:3]
        f = self.features(k, [-1, 2, 99999])
        self.assertGreater(f['mean_cycle_match'], .99)
        np.testing.assert_array_equal(describe(self.x, self.a, self.r, k[:2], []),
                                      np.zeros(len(FIELDS)))


if __name__ == '__main__':
    unittest.main()
