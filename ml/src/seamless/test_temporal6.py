import json
import time
import unittest
import numpy as np
import torch
from temporal6 import fit_temporal, infer_temporal, _cycles, _Recount


def example(n, extra):
    k = 24+12*np.arange(n)
    t = np.arange(k[-1]+18)
    x = np.zeros((len(t),8),'f4')
    x[:,0] = np.sin(t*np.pi/6)
    x[:,1] = np.cos(t*np.pi/6)
    x[:,6] = 1.
    peaks = np.r_[12,k] if extra else k
    x[peaks,7] = .91
    return (x,k,peaks,None,None)


class TemporalTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        torch.set_num_threads(2)
        cls.s = [example(3+i%7, i%2) for i in range(42)]
        cls.y = 2+np.arange(42)%2
        cls.prior = np.tile(np.array([-5,-3,1,-.5,-5],'f4'),(42,1))
        start = time.monotonic()
        cls.m = fit_temporal(cls.s,cls.y,cls.prior,'cpu')
        print('fit seconds',round(time.monotonic()-start,3),
              'params',sum(v.numel() for v in _Recount().parameters()))

    def test_learns_and_exports(self):
        logits = infer_temporal(self.m,self.s,'cpu')
        self.assertEqual(logits.shape,(len(self.s),5))
        self.assertGreater(np.mean((logits+self.prior).argmax(1)==self.y),.75)
        restored = json.loads(json.dumps(self.m,allow_nan=False))
        np.testing.assert_array_equal(logits,infer_temporal(restored,self.s,'cpu'))

    def test_padding_order_and_empty(self):
        logits = infer_temporal(self.m,self.s,'cpu')
        selected = [self.s[i] for i in [17,0,3,1]]
        np.testing.assert_allclose(logits[[17,0,3,1]],infer_temporal(self.m,selected,'cpu'),atol=1e-6)
        self.assertEqual(infer_temporal(self.m,[],'cpu').shape,(0,5))

    def test_no_context(self):
        k = np.arange(3)
        clip = (np.zeros((3,8)),k,k,None,None)
        self.assertTrue(np.isfinite(infer_temporal(self.m,[clip],'cpu')).all())
        with self.assertRaises(ValueError):
            _cycles((clip[0],[0,1,1],k,None,None))


if __name__=='__main__':
    unittest.main()
