"""Features for a frozen set after the real-time decoder closes it (6.25 Hz).

Only the observed prefix through closure is available. This code never receives
a target, exercise annotation, person ID, or reference set boundary.
"""
import numpy as np

FIELDS = [
    "log_kept", "motion_rms", "motion_gyro_fraction", "motion_active_mean",
    "core_mass_excess", "core_scaled_mass_excess", "active_duration_excess",
    "early_mass", "late_mass", "outer_mass_before", "outer_mass_after",
    "first_cycle_coverage", "next_cycle_coverage", "prior_cycle_match",
    "next_cycle_match", "early_peak_support", "late_peak_support",
    "mean_cycle_match", "worst_cycle_match", "cycle_match_std",
    "extra_periods", "shortest_interval", "extra_fast_intervals",
    "weakest_internal_peak", "strongest_unused_internal", "sum_unused_internal",
    "long_gap_split_support", "long_gap_same_halves", "long_gap_weak_peak",
    "max_gap_mass", "double_peak_merge_support", "merge_shape_gain",
    "merge_weak_peak", "autocorr_strength", "autocorr_period_ratio",
    "autocorr_count_excess", "autocorr_at_gap", "autocorr_half_advantage",
    "autocorr_double_advantage",
]


def _shape(x, left, right):
    # Twelve phase bins per interval. Both halves of a possible missed
    # cycle are tested against each other as well as against the template.
    t = left[:, None] + (right-left)[:, None] * np.linspace(0., 1., 12)
    t = np.clip(t, 0., len(x)-1)
    j = np.minimum(t.astype(int), len(x)-2)
    u = x[j] + (x[j+1]-x[j]) * (t-j)[..., None]
    v = (u-u.mean(axis=1, keepdims=True)).reshape(len(left), -1)
    return v / np.sqrt(np.sum(v*v, axis=1, keepdims=True) + 1e-6)


def _period(x, gap, n):
    # No network evidence in lag selection. Normalize using only samples
    # present on both sides. Restrict the scan to <=60 lags and >=2 cycles.
    top = min(len(x)//2, 60)
    if top < 4:
        return [0.] * 6
    x = x - x.mean(0)
    energy = np.r_[0., np.cumsum(np.sum(x*x, 1))]
    lag = np.arange(top+1)
    y = np.pad(x, ((0, top), (0, 0)))
    dots = np.einsum('tc,tcl->l', x, np.lib.stride_tricks.sliding_window_view(y, top+1, axis=0))
    rho = dots / np.sqrt(energy[len(x)-lag]*(energy[-1]-energy[lag])+1e-6)
    maxima = np.flatnonzero((lag >= 3) & (rho > np.roll(rho, 1)) &
                            (rho >= np.r_[rho[1:], -2.]) & (rho > .15))
    nearby = np.interp(gap*np.array([1., .5, 2.]), lag, rho, right=0.)
    base, half, twice = nearby
    result = [0., 0., 0., base, half-base, twice-base]
    if len(maxima):
        k = maxima[rho[maxima] >= .85*rho[maxima].max()][0]
        # Sub-frame parabolic refinement around a local maximum.
        delta = 0.
        if k < top:
            delta = .5*(rho[k+1]-rho[k-1])/max(1e-8, 2*rho[k]-rho[k-1]-rho[k+1])
        period = k + np.clip(delta, -.5, .5)
        result[:3] = [rho[k], np.clip(period/gap-1, -.8, 2.),
                      np.clip((len(x)-1)/period-(n-1), -3., 3.)]
    return result


def describe(motion, active, rep, kept, peaks):
    """Describe a single predicted set with its observed opening/closing context.

    motion is Tracker.motion (smoothed and normalized). active and rep are
    probabilities. kept and peaks are zero-based frame indices relative to
    this clip. A missing final smoothed frame may be repeated at closure.
    """
    x = np.asarray(motion, dtype=np.float64)
    a = np.asarray(active, dtype=np.float64).reshape(-1)
    r = np.asarray(rep, dtype=np.float64).reshape(-1)
    p = np.asarray(kept, dtype=int).reshape(-1)
    q = np.asarray(peaks, dtype=int).reshape(-1)
    T = min(len(a), len(r))
    if T < 3 or x.ndim != 2 or x.shape[1]!=6 or len(x)<T-1:
        raise ValueError("Expected aligned motion, active and rep signals")
    if len(x) == T-1:
        x = np.vstack((x, x[-1]))
    x, a, r = x[:T], a[:T], r[:T]
    if not (np.isfinite(x).all() and np.isfinite(a).all() and np.isfinite(r).all()):
        raise ValueError("Non-finite model signals")
    n = len(p)
    if n < 3:
        return np.zeros(len(FIELDS), dtype=np.float64)
    gaps = np.diff(p)
    if p[0]<0 or p[-1]>=T or np.any(gaps<=0):
        raise ValueError("Invalid kept indices")
    g = float(np.median(gaps))
    start, stop = p[0], p[-1]
    t = np.arange(T)
    # Include subthreshold local maxima discarded by the original decoder.
    local = np.flatnonzero((r[1:-1]>r[:-2]) & (r[1:-1]>=r[2:])) + 1
    unused = np.zeros(T, bool)
    unused[q[(q>=0)&(q<T)]] = True
    unused[local] = True
    unused[p] = False
    alt = np.flatnonzero(unused)
    internal = alt[(alt>start)&(alt<stop)]
    def peak_at(f):
        return np.max(r[alt]*np.maximum(0., 1.-np.abs(alt-f)/(.55*g)), initial=0.)
    w = int(np.ceil(g*.5))
    core = (t>=start-w) & (t<=stop+w)
    early, late = (t<start-w), (t>stop+w)
    pre, post = (t>=start-1.6*g), (t<=stop+1.6*g)
    # Integrated response is measured against the training label mass
    # and against the observed mass near a typical retained peak.
    mass = np.r_[0., np.cumsum(r)]
    radii = min(2,max(1,int(g//3)))
    m = mass[np.minimum(T,p+radii+1)]-mass[np.maximum(0,p-radii)]
    area = r[core].sum()
    region = x[start:stop+1]
    power = np.var(region, axis=0)
    all_cycles = _shape(x,p[:-1],p[1:])
    template = np.median(all_cycles,axis=0)
    template /= np.sqrt(template@template+1e-6)
    def similarity(waves):
        return (waves*template).sum(1)
    agreement = similarity(all_cycles)
    edge = similarity(_shape(x,np.array([start-2*g,stop]),np.array([start-g,stop+g])))
    left_cov = np.clip(start/g,0.,1.)
    right_cov = np.clip((T-1-stop)/g,0.,1.)
    # Split long gaps. The intermediate peak need not be in the retained chain.
    mid = (p[1:]+p[:-1])*.5
    u = _shape(x,p[:-1],mid)
    v = _shape(x,mid,p[1:])
    same = (u*v).sum(1)
    long = np.clip(gaps/g-1.15,0.,1.)
    weak = np.zeros_like(long)
    if len(internal):
        idx = np.searchsorted(p,internal)-1
        np.maximum.at(weak,idx,r[internal]*np.maximum(0.,1.-np.abs(internal-mid[idx])/(.4*gaps[idx])))
    split = long*(same+.5*(similarity(u)+similarity(v))+weak)
    # Try deleting each interior peak and measure whether the waveform fits better.
    merged = similarity(_shape(x,p[:-2],p[2:]))
    gain = merged - .5*(agreement[1:]+agreement[:-1])
    fast = np.clip(1.65-(p[2:]-p[:-2])/g,0.,1.)
    low = 1.-r[p[1:-1]]
    vals = [
        np.log(n), np.sqrt(power.sum()), power[3:].sum()/(power.sum()+1e-6),
        a[start:stop+1].mean(), area/2.-n, area/max(.35,np.median(m))-n,
        a[(t>=start-2*g)&(t<=stop+g)].sum()/g-n,
        r[early&pre].sum(),r[late&post].sum(),r[early&~pre].sum(),r[late&~post].sum(),
        left_cov,right_cov,edge[0]*np.clip(start/g-1,0.,1.),edge[1]*right_cov,
        peak_at(start-g),peak_at(stop+g),
        agreement.mean(),agreement.min(),agreement.std(),
        long.sum(),gaps.min()/g,np.maximum(0.,.85-gaps/g).sum(),
        r[p[1:-1]].min(),r[internal].max(initial=0.),r[internal].sum(),
        split.max(initial=0.),(long*same).max(initial=0.),(long*weak).max(initial=0.),
        (mass[p[1:]]-mass[p[:-1]+1]).max(initial=0.),
        (fast*(merged+gain+low)).max(initial=0.),(fast*gain).max(initial=0.),
        (fast*low).max(initial=0.),
        *_period(region,g,n),
    ]
    out = np.asarray(vals,dtype=np.float64)
    if len(out)!=len(FIELDS) or not np.isfinite(out).all():
        raise ValueError("Invalid wave features")
    return out
