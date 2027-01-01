"""A small temporal count correction model for an already closed, predicted set.

A shared bank of one-cycle filters operates on wrist and network traces at 12
phases. Pooling keeps the edges distinct and scans all the interior intervals.
No durations, set boundaries or exercises from the annotations are inputs.
"""
import numpy as np
import torch
from torch import nn
from torch.nn import functional as F

SEED = 6123
EPOCHS = 18
BATCH = 128
PHASES = 12
WIDTH = 16
FORMAT = 'phase12-v1'


def _cycles(signal):
    x, kept, peaks, _, _ = signal
    x = np.asarray(x, dtype=np.float32)
    k = np.asarray(kept, dtype=np.int64)
    p = np.asarray(peaks, dtype=np.int64)
    if x.ndim != 2 or x.shape[1] != 8 or not np.isfinite(x).all():
        raise ValueError('Invalid temporal input')
    if len(k)<3 or k[0]<0 or k[-1]>=len(x) or np.any(np.diff(k)<=0):
        raise ValueError('Invalid temporal chain')
    g = np.median(np.diff(k))
    # Slot 0 ends one beat before first kept peak. Slot 1 ends at the
    # first peak. The last two slots describe the last rep and one after.
    bounds = np.r_[k[0]-2*g, k[0]-g, k, k[-1]+g]
    gaps = np.diff(bounds)
    t = bounds[:-1,None] + gaps[:,None]*np.linspace(0., 1., PHASES)
    mask = (t>=0) & (t<=len(x)-1)
    t = np.clip(t, 0., len(x)-1)
    j = np.minimum(t.astype(int), len(x)-2)
    v = (x[j] + (x[j+1]-x[j])*(t-j)[...,None]).astype(np.float32)
    # Scale by observed movement in this set. The three accelerometer and
    # gyro axes are already in the decoder's common units.
    body = x[k[0]:k[-1]+1, :6]
    scale = np.sqrt(body.var(0).mean() + .04)
    motion = ((v[:,:,:6]-body.mean(0))/scale).clip(-4,4)
    template = motion[2:-1].mean(0)
    agreement = ((motion*template).mean(-1)).clip(-3,3)
    # Reveal discarded local peaks even if phase resampling skips a frame.
    rejected = np.zeros(len(x), dtype='f4')
    p = p[(p>=0) & (p<len(x))]
    rejected[p] = x[p,7]
    rejected[k] = 0
    alt = np.maximum(rejected[j],rejected[j+1])
    length = np.broadcast_to((gaps/g-1).clip(-1.,2.)[:,None], t.shape)
    z = np.concatenate((motion, v[:,:,6:]*2.-1.,
                        np.stack((agreement,alt*2,length,mask),axis=-1)),axis=-1)
    z[~mask] = 0
    # First four rows are the named contexts. All true peak-to-peak
    # intervals, including the last one, participate in the global pools.
    return np.concatenate((z[[0,1,-2,-1]],z[2:-1])).reshape(-1,12*PHASES).astype('f4')


class _Recount(nn.Module):
    def __init__(self):
        super().__init__()
        # Equivalent to a temporal convolution with a one-cycle stride.
        self.filters = nn.Linear(12*PHASES, WIDTH)
        self.head = nn.Sequential(nn.Dropout(.25), nn.Linear(6*WIDTH, 5))
        nn.init.zeros_(self.head[-1].weight)
        nn.init.zeros_(self.head[-1].bias)

    def forward(self, x, mask):
        z = torch.tanh(self.filters(x))
        mid = z[:,4:]
        avg = (mid*mask).sum(1) / mask.sum(1)
        top = mid.masked_fill(~mask, -2.).amax(1)
        return self.head(torch.cat((z[:,:4].flatten(1),avg,top),1))


def _batches(signals, device):
    # Bucket by duration so one long set cannot inflate the entire dataset.
    data = [_cycles(s) for s in signals]
    order = sorted(range(len(data)),key=lambda i: len(data[i]))
    for j in range(0,len(data),BATCH):
        ix = order[j:j+BATCH]
        size = [len(data[i]) for i in ix]
        buf = np.zeros((len(ix),size[-1],12*PHASES), dtype='f4')
        for b,i in enumerate(ix):
            buf[b,:size[b]] = data[i]
        mask = np.arange(4,size[-1])[None,:] < np.asarray(size)[:,None]
        yield ix,torch.from_numpy(buf).to(device),torch.from_numpy(mask[:,:,None]).to(device)


def fit_temporal(signals, target, prior, device):
    n = len(signals)
    y = torch.as_tensor(target,dtype=torch.long,device=device)
    base = torch.as_tensor(prior,dtype=torch.float32,device=device).detach()
    if not n or y.shape!=(n,) or base.shape!=(n,5) or not torch.isfinite(base).all():
        raise ValueError('Invalid training targets or prior')
    if y.min()<0 or y.max()>4:
        raise ValueError('Targets must encode deltas as indices 0..4')
    torch.manual_seed(SEED)
    rng = np.random.default_rng(SEED)
    net = _Recount().to(device).train()
    batches = [(x,mask,y[ix],base[ix]) for ix,x,mask in _batches(signals, device)]
    opt = torch.optim.AdamW(net.parameters(), lr=.004, weight_decay=.03)
    for epoch in range(EPOCHS):
        for i in rng.permutation(len(batches)):
            x,mask,label,offset = batches[i]
            residual = net(x,mask)
            loss = F.cross_entropy(offset+residual,label) + .012*residual.square().mean()
            opt.zero_grad(set_to_none=True)
            loss.backward()
            nn.utils.clip_grad_norm_(net.parameters(),1.)
            opt.step()
    weights = {k:v.detach().cpu().tolist() for k,v in net.state_dict().items()}
    if not all(np.isfinite(v).all() for v in weights.values()):
        raise ValueError('Nonfinite temporal weights')
    return dict(format=FORMAT, seed=SEED, epochs=EPOCHS, weights=weights)


@torch.inference_mode()
def infer_temporal(model, signals, device):
    """Returns logit increments only. The caller adds the V3B offset once."""
    if model['format'] != FORMAT:
        raise ValueError('Unknown temporal format')
    net = _Recount()
    net.load_state_dict({k:torch.tensor(v,dtype=torch.float32) for k,v in model['weights'].items()})
    net = net.to(device).eval()
    logits = np.empty((len(signals),5),dtype=np.float32)
    for ix,x,mask in _batches(signals,device):
        logits[ix] = net(x,mask).cpu().numpy()
    if not np.isfinite(logits).all():
        raise ValueError('Nonfinite temporal logits')
    return logits
