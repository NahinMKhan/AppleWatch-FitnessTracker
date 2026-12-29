"""Causal streaming network. Swift runs the same arithmetic one frame at a time.

25 Hz input, 6.25 Hz output. Three heads share one trunk: is a set under way,
which exercise, and a spike when a repetition completes (CTC, trained only
from the total count of each set).
"""
import torch
from torch import nn
from torch.nn import functional as F

SCALE = torch.tensor([1., 1., 1., 1 / 3, 1 / 3, 1 / 3])


class Causal(nn.Module):
    def __init__(self, i, o, k, stride=1, dilation=1, groups=1):
        super().__init__()
        # Left padding only. With stride s a frame ends on its newest sample.
        self.pad = (k - 1) * dilation - (stride - 1)
        self.conv = nn.Conv1d(i, o, k, stride, dilation=dilation, groups=groups, bias=False)
        self.norm = nn.BatchNorm1d(o)

    def forward(self, x):
        return self.norm(self.conv(F.pad(x, (self.pad, 0))))


class Block(nn.Module):
    def __init__(self, c, dilation, drop):
        super().__init__()
        self.a = Causal(c, c, 3, dilation=dilation)
        self.b = Causal(c, c, 1)
        self.drop = nn.Dropout1d(drop)

    def forward(self, x):
        return F.relu(x + self.drop(self.b(F.relu(self.a(x)))))


class Net(nn.Module):
    def __init__(self, classes, c=96, dilations=(1, 2, 4, 8, 16, 1, 2, 4, 8, 16), drop=0.1):
        super().__init__()
        self.stem1 = Causal(6, 48, 6, stride=2)
        self.stem2 = Causal(48, c, 6, stride=2)
        self.blocks = nn.ModuleList(Block(c, d, drop) for d in dilations)
        self.active = nn.Conv1d(c, 1, 1)
        self.kind = nn.Conv1d(c, classes, 1)
        self.rep = nn.Conv1d(c, 1, 1)
        self.phase = nn.Conv1d(c, 2, 1)   # training aid only, not exported

    def forward(self, x):
        """x: (batch, 6, frames at 25 Hz). Returns logits at 6.25 Hz."""
        x = x * SCALE.to(x)[None, :, None]
        x = F.relu(self.stem2(F.relu(self.stem1(x))))
        for b in self.blocks:
            x = b(x)
        out = self.active(x)[:, 0], self.kind(x), self.rep(x)[:, 0]
        return (*out, self.phase(x)) if self.training else out
