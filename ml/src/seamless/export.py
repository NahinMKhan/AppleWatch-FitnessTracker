"""Fold batch normalization into the convolutions and write MotionNet.bin."""
import json
import pickle
import struct
import sys
import numpy as np
from evaluate import infer, load
from model import Causal


def statistics(net, data):
    """Typical set features, so personal examples are compared on one scale."""
    import torch
    seen, sets = {}, []
    hook = net.active.register_forward_hook(lambda m, i, o: seen.update(x=i[0][0].T.numpy()))
    for r in pickle.load(open(data, 'rb')):
        if r['split'] != 'val' or r['source'] in ('cara', 'wisdm'):
            continue
        a = infer(net, r['x'])[0]
        for i, j, *_ in r['sets']:
            w = a[i // 4:j // 4] * (a[i // 4:j // 4] > .5)
            if w.sum() >= 5:
                sets.append((seen['x'][i // 4:j // 4] * w[:, None]).sum(0) / w.sum())
    hook.remove()
    f = np.stack(sets)
    return f.mean(0), f.std(0) + .05 * f.std()


def export(model, data, out):
    import torch
    net = load(model)
    names = torch.load(model, weights_only=False)['names']
    layers = [net.stem1, net.stem2]
    for b in net.blocks:
        layers += [b.a, b.b]
    layers += [net.active, net.kind, net.rep]
    head, blob = [], b''
    for l in layers:
        c = l.conv if isinstance(l, Causal) else l
        w = c.weight.detach().numpy().astype(float)
        b = np.zeros(w.shape[0]) if c.bias is None else c.bias.detach().numpy().astype(float)
        if isinstance(l, Causal):
            n = l.norm
            s = n.weight.detach().numpy() / np.sqrt(n.running_var.numpy() + n.eps)
            b = n.bias.detach().numpy() - n.running_mean.numpy() * s
            w = w * s[:, None, None]
        assert np.abs(w).max() < 6e4
        head.append(dict(input=w.shape[1], output=w.shape[0], kernel=w.shape[2], stride=c.stride[0], dilation=c.dilation[0]))
        blob += w.transpose(0, 2, 1).astype('<f2').tobytes() + b.astype('<f2').tobytes()
    center, scale = statistics(net, data)
    h = json.dumps(dict(version=2, names=names, center=[round(float(v), 5) for v in center],
                        scale=[round(float(v), 5) for v in scale], layers=head, blocks=len(net.blocks)), separators=(',', ':')).encode()
    open(out, 'wb').write(struct.pack('<I', len(h)) + h + blob)
    print(out, round((len(h) + len(blob)) / 1e6, 2), 'MB')


if __name__ == '__main__':
    export(*sys.argv[1:])
