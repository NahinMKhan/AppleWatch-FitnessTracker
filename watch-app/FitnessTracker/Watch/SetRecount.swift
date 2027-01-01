import Foundation

/// Second-pass offline recount when a set closes (V6 fusion_specific).
/// Combines V3B edge features, 39 whole-set wave/autocorrelation features,
/// 3 calibrated rep-mass features, a 12-phase cycle-strided temporal network,
/// and confidence-gated exercise-specific adjustments for 17 exercises.
/// Never alters live counts, peak timestamps or exercise names; retains V3B when uncertain.
enum SetRecount {
    struct Evaluation {
        let features: [Double]
        let firstCycleRow: [Float]
        let probabilities: [Double]
        let specialistFactor: Double
        let delta: Int
    }

    private static let classes = [-2, -1, 0, 1, 2]
    private static let oneThreshold = 0.55
    private static let twoThreshold = 0.75
    private static let minResult = 2
    private static let residualScale = 0.5
    private static let gateConfidence = 0.50
    private static let gateFullConfidence = 0.85
    private static let slopeIndices = [0, 6, 7, 10, 11, 12, 13, 18, 21, 22, 62, 63, 64, 23, 49, 53, 40, 24]

    private struct Weights {
        let mu: [Double]                // 65
        let sd: [Double]                // 65
        let wave: [Double]              // 66 * 5 row-major
        let support: [Double]           // 29
        let specialistSlot: [Int]       // 29 -> -1 or 0..<17
        let expert: [Double]            // 17 * 19 * 5 row-major
        let filterWeight: [Float]       // 16 * 144 row-major
        let filterBias: [Float]         // 16
        let headWeight: [Float]         // 5 * 96 row-major
        let headBias: [Float]           // 5

        init?(_ data: Data) {
            guard data.count == 28_060,
                  data[0] == 0x56, data[1] == 0x36, data[2] == 0x52, data[3] == 0x31 else { return nil }
            let mask = data.withUnsafeBytes {
                UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
            }
            var offset = 8
            func readDoubles(_ count: Int) -> [Double] {
                defer { offset += count * 8 }
                return data.withUnsafeBytes { raw in
                    (0..<count).map {
                        Double(bitPattern: UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset + $0 * 8, as: UInt64.self)))
                    }
                }
            }
            func readFloats(_ count: Int) -> [Float] {
                defer { offset += count * 4 }
                return data.withUnsafeBytes { raw in
                    (0..<count).map {
                        Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset + $0 * 4, as: UInt32.self)))
                    }
                }
            }
            mu = readDoubles(65)
            sd = readDoubles(65)
            wave = readDoubles(66 * 5)
            support = readDoubles(29)
            var slots = [Int](repeating: -1, count: 29)
            var activeCount = 0
            for c in 0..<29 where (mask & (UInt32(1) << c)) != 0 {
                slots[c] = activeCount
                activeCount += 1
            }
            guard activeCount == 17 else { return nil }
            specialistSlot = slots
            expert = readDoubles(17 * 19 * 5)
            filterWeight = readFloats(16 * 144)
            filterBias = readFloats(16)
            headWeight = readFloats(5 * 96)
            headBias = readFloats(5)
            guard offset == data.count else { return nil }
        }
    }

    private static let weights: Weights? = {
        guard let data = Data(base64Encoded: payload, options: .ignoreUnknownCharacters) else { return nil }
        return Weights(data)
    }()

    static var isLoaded: Bool { weights != nil }

    static func decide(probabilities s: [Double], streamingCount: Int, v3bDelta: Int) -> Int {
        guard s.count == classes.count, s.allSatisfy(\.isFinite),
              let best = s.indices.max(by: { s[$0] < s[$1] }) else { return v3bDelta }
        let action = classes[best]
        let proposed = streamingCount + action
        let needed = abs(action) == 2 ? twoThreshold : oneThreshold
        return (s[best] >= needed && proposed >= minResult) ? action : v3bDelta
    }

    static func delta(set: SetTracker.Open, all: [SetTracker.Peak], v3bFeatures: [Double]?,
                      v3bDelta: Int, track: Track) -> Int {
        guard let old = v3bFeatures, old.count == 23,
              set.reps.count >= 3, !all.isEmpty,
              set.score.count == 29, set.weight > 0 else { return v3bDelta }
        let gaps = zip(set.reps.dropFirst(), set.reps).map { Double($0 - $1) }
        guard gaps.allSatisfy({ $0 > 0 }) else { return v3bDelta }
        let medGap = median(gaps)
        let pad = min(125, max(12, Int(ceil(medGap * 2.0))))
        let rawLo = max(0, min(set.start, min(all[0].frame, set.reps[0] - pad)))
        guard let win = track.recountWindow(from: rawLo) else { return v3bDelta }
        let lo = win.offset
        let kept = set.reps.map { $0 - lo }
        let peaks = all.map { $0.frame - lo }
        let denom = max(1e-6, set.weight)
        let lp = set.score.map { $0 / denom }
        guard let topLP = lp.max() else { return v3bDelta }
        let exps = lp.map { exp($0 - topLP) }
        let sumExp = exps.reduce(0.0, +)
        guard sumExp > 0, sumExp.isFinite else { return v3bDelta }
        // Match Capture.close float32 probability storage before fit6 float64 readback.
        let probs = exps.map { Double(Float($0 / sumExp)) }
        return evaluate(motion: win.motion, active: win.active, rep: win.rep,
                        kept: kept, peaks: peaks, v3bFeatures: old,
                        v3bDelta: v3bDelta, probabilities: probs)?.delta ?? v3bDelta
    }

    static func evaluate(motion: [[Float]], active: [Float], rep: [Float],
                         kept: [Int], peaks: [Int], v3bFeatures old: [Double],
                         v3bDelta: Int, probabilities probs: [Double]) -> Evaluation? {
        guard let w = weights else { return nil }
        let T = min(active.count, rep.count)
        let n = kept.count
        guard T >= 3, n >= 3, old.count == 23, probs.count == 29,
              motion.count >= T - 1, motion.prefix(min(motion.count, T)).allSatisfy({ $0.count == 6 }) else {
            return nil
        }
        var xMotion = Array(motion.prefix(T))
        if xMotion.count == T - 1 { xMotion.append(xMotion[T - 2]) }
        let aSlice = Array(active.prefix(T))
        let rSlice = Array(rep.prefix(T))
        guard old.allSatisfy(\.isFinite), probs.allSatisfy(\.isFinite),
              aSlice.allSatisfy(\.isFinite), rSlice.allSatisfy(\.isFinite),
              xMotion.allSatisfy({ $0.allSatisfy(\.isFinite) }) else { return nil }
        let gapsInt = zip(kept.dropFirst(), kept).map { $0 - $1 }
        guard kept[0] >= 0, kept[n - 1] < T, gapsInt.allSatisfy({ $0 > 0 }) else { return nil }

        guard let waveFeats = describeWaves(motion: xMotion, active: aSlice, rep: rSlice, kept: kept, peaks: peaks),
              let cycles = temporalCycles(motion: xMotion, active: aSlice, rep: rSlice, kept: kept, peaks: peaks) else {
            return nil
        }

        let gaps = gapsInt.map(Double.init)
        let period = median(gaps)
        let r64 = rSlice.map(Double.init)
        var mass = [Double](repeating: 0, count: T + 1)
        for t in 0..<T { mass[t + 1] = mass[t] + r64[t] }
        func area(_ left: Double, _ right: Double) -> Double {
            let lo = min(T, max(0, Int(left.rounded(.toNearestOrEven))))
            let hi = min(T, max(0, Int(right.rounded(.toNearestOrEven))))
            return hi > lo ? mass[hi] - mass[lo] : 0
        }
        let a0 = Double(kept[0]), b0 = Double(kept[n - 1])
        let interior = area(a0 + 0.5 * period, b0 - 0.5 * period) / Double(max(1, n - 2))
        let denom = max(0.25, interior)
        let extra = [
            area(a0 - 1.35 * period, a0 - 0.25 * period) / denom,
            area(b0 + 0.25 * period, b0 + 1.35 * period) / denom,
            area(a0 - 0.75 * period, b0 + 0.75 * period) / denom - Double(n)
        ]

        let X = old + waveFeats + extra
        guard X.count == 65, X.allSatisfy(\.isFinite) else { return nil }

        // 1. V3B prior padded to 5 classes [-2, -1, 0, +1, +2].
        let oldLogits = V3B.rawLogits(old)
        guard let maxOld = oldLogits.max() else { return nil }
        var pred = [-5.2, oldLogits[0] - maxOld, oldLogits[1] - maxOld, oldLogits[2] - maxOld, -5.2]

        // 2. Standardized 65-feature wave + mass linear residual.
        var z = [Double](repeating: 0, count: 65)
        for i in 0..<65 {
            z[i] = min(4.0, max(-4.0, (X[i] - w.mu[i]) / w.sd[i]))
        }
        for k in 0..<5 {
            var acc = w.wave[k]
            for i in 0..<65 {
                acc += z[i] * w.wave[(i + 1) * 5 + k]
            }
            pred[k] += residualScale * acc
        }

        // 3. 12-phase cycle-strided temporal network residual.
        let tLogits = inferTemporal(cycles: cycles, weights: w)
        for k in 0..<5 {
            pred[k] += residualScale * Double(tLogits[k])
        }

        // 4. Shrunken exercise-specific interaction slopes (top predicted class only).
        var bestClass = 0
        for i in 1..<29 where probs[i] > probs[bestClass] { bestClass = i }
        let h = min(1.0, max(0.0, (probs[bestClass] - gateConfidence) / (gateFullConfidence - gateConfidence)))
        let factor = w.support[bestClass] * h
        let slot = w.specialistSlot[bestClass]
        if factor > 0, slot >= 0 {
            let baseOffset = slot * 19 * 5
            for k in 0..<5 {
                var acc = factor * w.expert[baseOffset + k]
                for (rIdx, colIdx) in slopeIndices.enumerated() {
                    acc += (factor * z[colIdx]) * w.expert[baseOffset + (rIdx + 1) * 5 + k]
                }
                pred[k] += acc
            }
        }

        guard pred.allSatisfy(\.isFinite), let maxPred = pred.max() else { return nil }
        let expPred = pred.map { exp($0 - maxPred) }
        let sumPred = expPred.reduce(0.0, +)
        guard sumPred > 0, sumPred.isFinite else { return nil }
        let s = expPred.map { $0 / sumPred }
        let chosenDelta = decide(probabilities: s, streamingCount: n, v3bDelta: v3bDelta)
        return Evaluation(features: X, firstCycleRow: cycles[0], probabilities: s,
                          specialistFactor: factor, delta: chosenDelta)
    }

    private static func median(_ values: [Double]) -> Double {
        let s = values.sorted(), n = s.count
        return 0.5 * (s[(n - 1) / 2] + s[n / 2])
    }

    private static func describeWaves(motion: [[Float]], active: [Float], rep: [Float],
                                      kept: [Int], peaks: [Int]) -> [Double]? {
        let T = active.count, n = kept.count
        let x = motion.map { $0.map(Double.init) }
        let a = active.map(Double.init)
        let r = rep.map(Double.init)
        let gaps = zip(kept.dropFirst(), kept).map { Double($0 - $1) }
        let g = median(gaps)
        let start = kept[0], stop = kept[n - 1]

        func shape(_ lefts: [Double], _ rights: [Double]) -> [[Double]] {
            zip(lefts, rights).map { (lVal, rVal) in
                var u = [[Double]](repeating: [Double](repeating: 0, count: 6), count: 12)
                var means = [Double](repeating: 0, count: 6)
                for ph in 0..<12 {
                    let tf = min(max(0.0, lVal + (rVal - lVal) * (Double(ph) / 11.0)), Double(T - 1))
                    let j = min(Int(tf), T - 2)
                    let frac = tf - Double(j)
                    for c in 0..<6 {
                        let val = x[j][c] + (x[j + 1][c] - x[j][c]) * frac
                        u[ph][c] = val
                        means[c] += val / 12.0
                    }
                }
                var vec = [Double]()
                vec.reserveCapacity(72)
                var ss = 0.0
                for ph in 0..<12 {
                    for c in 0..<6 {
                        let d = u[ph][c] - means[c]
                        vec.append(d)
                        ss += d * d
                    }
                }
                let inv = 1.0 / (ss + 1e-6).squareRoot()
                return vec.map { $0 * inv }
            }
        }

        var unused = [Bool](repeating: false, count: T)
        for q in peaks where q >= 0 && q < T { unused[q] = true }
        if T >= 3 {
            for t in 1..<(T - 1) where r[t] > r[t - 1] && r[t] >= r[t + 1] {
                unused[t] = true
            }
        }
        for pk in kept { unused[pk] = false }
        var alt = [Int]()
        for t in 0..<T where unused[t] { alt.append(t) }
        let internalPeaks = alt.filter { $0 > start && $0 < stop }

        func peakAt(_ target: Double) -> Double {
            var best = 0.0
            for t in alt {
                let wVal = max(0.0, 1.0 - abs(Double(t) - target) / (0.55 * g))
                best = max(best, r[t] * wVal)
            }
            return best
        }

        let wHalf = Int(ceil(g * 0.5))
        var mass = [Double](repeating: 0, count: T + 1)
        for t in 0..<T { mass[t + 1] = mass[t] + r[t] }
        let radii = min(2, max(1, Int(floor(g / 3.0))))
        let mPeaks = kept.map { mass[min(T, $0 + radii + 1)] - mass[max(0, $0 - radii)] }
        let coreLo = max(0, start - wHalf), coreHi = min(T - 1, stop + wHalf)
        let areaCore = coreHi >= coreLo ? mass[coreHi + 1] - mass[coreLo] : 0.0

        let regLen = stop - start + 1
        let invRegLen = 1.0 / Double(regLen)
        var regMean = [Double](repeating: 0, count: 6)
        for t in start...stop {
            for c in 0..<6 { regMean[c] += x[t][c] * invRegLen }
        }
        var power = [Double](repeating: 0, count: 6)
        for t in start...stop {
            for c in 0..<6 {
                let d = x[t][c] - regMean[c]
                power[c] += (d * d) * invRegLen
            }
        }
        let powerSum = power.reduce(0.0, +)

        let keptF = kept.map(Double.init)
        let allCycles = shape(Array(keptF.dropLast()), Array(keptF.dropFirst()))
        var template = (0..<72).map { d in median(allCycles.map { $0[d] }) }
        let tNorm = 1.0 / (template.reduce(0.0) { $0 + $1 * $1 } + 1e-6).squareRoot()
        for d in 0..<72 { template[d] *= tNorm }

        func similarity(_ wavesList: [[Double]]) -> [Double] {
            wavesList.map { wv in
                var dot = 0.0
                for d in 0..<72 { dot += wv[d] * template[d] }
                return dot
            }
        }

        let agreement = similarity(allCycles)
        let edge = similarity(shape([Double(start) - 2.0 * g, Double(stop)],
                                    [Double(start) - g, Double(stop) + g]))
        let leftCov = min(1.0, max(0.0, Double(start) / g))
        let rightCov = min(1.0, max(0.0, Double(T - 1 - stop) / g))

        let mids = (0..<(n - 1)).map { 0.5 * Double(kept[$0 + 1] + kept[$0]) }
        let uShapes = shape(Array(keptF.dropLast()), mids)
        let vShapes = shape(mids, Array(keptF.dropFirst()))
        let same = (0..<(n - 1)).map { i -> Double in
            var dot = 0.0
            for d in 0..<72 { dot += uShapes[i][d] * vShapes[i][d] }
            return dot
        }
        let longGaps = gaps.map { min(1.0, max(0.0, $0 / g - 1.15)) }
        var weak = [Double](repeating: 0, count: n - 1)
        for t in internalPeaks {
            var idx = 0
            for i in 0..<(n - 1) where kept[i] < t && t < kept[i + 1] {
                idx = i
                break
            }
            let cand = r[t] * max(0.0, 1.0 - abs(Double(t) - mids[idx]) / (0.4 * gaps[idx]))
            if cand > weak[idx] { weak[idx] = cand }
        }
        let simU = similarity(uShapes), simV = similarity(vShapes)
        let split = (0..<(n - 1)).map { i in
            longGaps[i] * (same[i] + 0.5 * (simU[i] + simV[i]) + weak[i])
        }

        let merged = similarity(shape(Array(keptF.prefix(n - 2)), Array(keptF.suffix(n - 2))))
        let gain = (0..<(n - 2)).map { i in merged[i] - 0.5 * (agreement[i + 1] + agreement[i]) }
        let fast = (0..<(n - 2)).map { i in min(1.0, max(0.0, 1.65 - Double(kept[i + 2] - kept[i]) / g)) }
        let low = (0..<(n - 2)).map { i in 1.0 - r[kept[i + 1]] }

        // Autocorrelation period analysis on region x[start...stop].
        let top = min(regLen / 2, 60)
        var periodFeats = [Double](repeating: 0, count: 6)
        if top >= 4 {
            let regCentered = (0..<regLen).map { t in
                (0..<6).map { c in x[start + t][c] - regMean[c] }
            }
            var energy = [Double](repeating: 0, count: regLen + 1)
            for t in 0..<regLen {
                energy[t + 1] = energy[t] + regCentered[t].reduce(0.0) { $0 + $1 * $1 }
            }
            var rho = [Double](repeating: 0, count: top + 1)
            for l in 0...top {
                var dot = 0.0
                for t in 0..<(regLen - l) {
                    let aRow = regCentered[t], bRow = regCentered[t + l]
                    dot += aRow[0] * bRow[0] + aRow[1] * bRow[1] + aRow[2] * bRow[2]
                        + aRow[3] * bRow[3] + aRow[4] * bRow[4] + aRow[5] * bRow[5]
                }
                rho[l] = dot / (energy[regLen - l] * (energy[regLen] - energy[l]) + 1e-6).squareRoot()
            }
            let maxima = (3...top).filter { l in
                rho[l] > rho[l - 1] && rho[l] >= (l < top ? rho[l + 1] : -2.0) && rho[l] > 0.15
            }
            func interpRho(_ xq: Double) -> Double {
                if xq > Double(top) { return 0 }
                if xq <= 0 { return rho[0] }
                let j = min(Int(xq), top - 1)
                return rho[j] + (rho[j + 1] - rho[j]) * (xq - Double(j))
            }
            let baseR = interpRho(g), halfR = interpRho(0.5 * g), twiceR = interpRho(2.0 * g)
            periodFeats = [0, 0, 0, baseR, halfR - baseR, twiceR - baseR]
            if let bestRho = maxima.map({ rho[$0] }).max(),
               let kLag = maxima.first(where: { rho[$0] >= 0.85 * bestRho }) {
                var delta = 0.0
                if kLag < top {
                    delta = 0.5 * (rho[kLag + 1] - rho[kLag - 1]) / max(1e-8, 2.0 * rho[kLag] - rho[kLag - 1] - rho[kLag + 1])
                }
                let per = Double(kLag) + min(0.5, max(-0.5, delta))
                periodFeats[0] = rho[kLag]
                periodFeats[1] = min(2.0, max(-0.8, per / g - 1.0))
                periodFeats[2] = min(3.0, max(-3.0, Double(regLen - 1) / per - Double(n - 1)))
            }
        }

        var earlyPre = 0.0, latePost = 0.0, earlyOuter = 0.0, lateOuter = 0.0, actSpan = 0.0
        let preBound = Double(start) - 1.6 * g, postBound = Double(stop) + 1.6 * g
        let actLo = Double(start) - 2.0 * g, actHi = Double(stop) + g
        for t in 0..<T {
            let tf = Double(t)
            if t < start - wHalf {
                if tf >= preBound { earlyPre += r[t] } else { earlyOuter += r[t] }
            } else if t > stop + wHalf {
                if tf <= postBound { latePost += r[t] } else { lateOuter += r[t] }
            }
            if tf >= actLo && tf <= actHi { actSpan += a[t] }
        }

        let agMean = agreement.reduce(0.0, +) / Double(agreement.count)
        let agStd = (agreement.reduce(0.0) { $0 + ($1 - agMean) * ($1 - agMean) } / Double(agreement.count)).squareRoot()
        let actCoreMean = a[start...stop].reduce(0.0, +) * invRegLen
        let minInteriorPeak = kept[1..<(n - 1)].map { r[$0] }.min() ?? 0.0
        let maxInternal = internalPeaks.map { r[$0] }.max() ?? 0.0
        let sumInternal = internalPeaks.reduce(0.0) { $0 + r[$1] }
        let maxLongSame = (0..<(n - 1)).map { longGaps[$0] * same[$0] }.max() ?? 0.0
        let maxLongWeak = (0..<(n - 1)).map { longGaps[$0] * weak[$0] }.max() ?? 0.0
        let maxGapMass = (0..<(n - 1)).map { mass[kept[$0 + 1]] - mass[kept[$0] + 1] }.max() ?? 0.0
        let maxMergeSupport = (0..<(n - 2)).map { fast[$0] * (merged[$0] + gain[$0] + low[$0]) }.max() ?? 0.0
        let maxMergeGain = (0..<(n - 2)).map { fast[$0] * gain[$0] }.max() ?? 0.0
        let maxMergeLow = (0..<(n - 2)).map { fast[$0] * low[$0] }.max() ?? 0.0

        let out: [Double] = [
            log(Double(n)),
            powerSum.squareRoot(),
            (power[3] + power[4] + power[5]) / (powerSum + 1e-6),
            actCoreMean,
            areaCore / 2.0 - Double(n),
            areaCore / max(0.35, median(mPeaks)) - Double(n),
            actSpan / g - Double(n),
            earlyPre, latePost, earlyOuter, lateOuter,
            leftCov, rightCov,
            edge[0] * min(1.0, max(0.0, Double(start) / g - 1.0)),
            edge[1] * rightCov,
            peakAt(Double(start) - g), peakAt(Double(stop) + g),
            agMean, agreement.min() ?? 0.0, agStd,
            longGaps.reduce(0.0, +),
            (gaps.min() ?? 0.0) / g,
            gaps.reduce(0.0) { $0 + max(0.0, 0.85 - $1 / g) },
            minInteriorPeak, maxInternal, sumInternal,
            split.max() ?? 0.0, maxLongSame, maxLongWeak, maxGapMass,
            maxMergeSupport, maxMergeGain, maxMergeLow
        ] + periodFeats

        return (out.count == 39 && out.allSatisfy(\.isFinite)) ? out : nil
    }

    private static func temporalCycles(motion: [[Float]], active: [Float], rep: [Float],
                                       kept: [Int], peaks: [Int]) -> [[Float]]? {
        let T = active.count, n = kept.count
        let gapsK = zip(kept.dropFirst(), kept).map { Double($0 - $1) }
        let g = median(gapsK)
        var bounds = [Double(kept[0]) - 2.0 * g, Double(kept[0]) - g]
        bounds.append(contentsOf: kept.map(Double.init))
        bounds.append(Double(kept[n - 1]) + g)
        let S = bounds.count - 1
        let gaps = (0..<S).map { bounds[$0 + 1] - bounds[$0] }

        var inBounds = [[Bool]](repeating: [Bool](repeating: false, count: 12), count: S)
        var jIdx = [[Int]](repeating: [Int](repeating: 0, count: 12), count: S)
        var v = [[[Float]]](repeating: [[Float]](repeating: [Float](repeating: 0, count: 8), count: 12), count: S)

        for s in 0..<S {
            for ph in 0..<12 {
                let tf = bounds[s] + gaps[s] * (Double(ph) / 11.0)
                inBounds[s][ph] = (tf >= 0.0 && tf <= Double(T - 1))
                let tc = min(max(0.0, tf), Double(T - 1))
                let j = min(Int(tc), T - 2)
                jIdx[s][ph] = j
                let frac = tc - Double(j)
                for c in 0..<6 {
                    let x0 = Double(motion[j][c]), x1 = Double(motion[j + 1][c])
                    v[s][ph][c] = Float(x0 + (x1 - x0) * frac)
                }
                let a0 = Double(active[j]), a1 = Double(active[j + 1])
                v[s][ph][6] = Float(a0 + (a1 - a0) * frac)
                let r0 = Double(rep[j]), r1 = Double(rep[j + 1])
                v[s][ph][7] = Float(r0 + (r1 - r0) * frac)
            }
        }

        let start = kept[0], stop = kept[n - 1]
        let bLen = Float(stop - start + 1)
        var bodyMean = [Float](repeating: 0, count: 6)
        for t in start...stop {
            for c in 0..<6 { bodyMean[c] += motion[t][c] }
        }
        for c in 0..<6 { bodyMean[c] /= bLen }

        var varSum: Float = 0
        for c in 0..<6 {
            var acc: Float = 0
            let bm = bodyMean[c]
            for t in start...stop {
                let d = motion[t][c] - bm
                acc += d * d
            }
            varSum += acc / bLen
        }
        let scale = (varSum / 6.0 + 0.04).squareRoot()

        var normMotion = [[[Float]]](repeating: [[Float]](repeating: [Float](repeating: 0, count: 6), count: 12), count: S)
        for s in 0..<S {
            for ph in 0..<12 {
                for c in 0..<6 {
                    normMotion[s][ph][c] = min(4.0, max(-4.0, (v[s][ph][c] - bodyMean[c]) / scale))
                }
            }
        }

        let midCount = Float(S - 3)
        var template = [[Float]](repeating: [Float](repeating: 0, count: 6), count: 12)
        for ph in 0..<12 {
            for c in 0..<6 {
                var acc: Float = 0
                for s in 2..<(S - 1) { acc += normMotion[s][ph][c] }
                template[ph][c] = acc / midCount
            }
        }

        var rejected = [Float](repeating: 0, count: T)
        for q in peaks where q >= 0 && q < T { rejected[q] = rep[q] }
        for pk in kept { rejected[pk] = 0 }

        var zSlots = [[Float]]()
        zSlots.reserveCapacity(S)
        for s in 0..<S {
            let lenVal = Float(min(2.0, max(-1.0, gaps[s] / g - 1.0)))
            var row = [Float]()
            row.reserveCapacity(144)
            for ph in 0..<12 {
                if !inBounds[s][ph] {
                    row.append(contentsOf: repeatElement(Float(0), count: 12))
                } else {
                    var ag: Float = 0
                    for c in 0..<6 { ag += normMotion[s][ph][c] * template[ph][c] }
                    ag = min(3.0, max(-3.0, ag / 6.0))
                    let j = jIdx[s][ph]
                    let alt = max(rejected[j], rejected[j + 1])
                    row.append(contentsOf: normMotion[s][ph])
                    row.append(v[s][ph][6] * 2.0 - 1.0)
                    row.append(v[s][ph][7] * 2.0 - 1.0)
                    row.append(ag)
                    row.append(alt * 2.0)
                    row.append(lenVal)
                    row.append(1.0)
                }
            }
            zSlots.append(row)
        }

        var ordered = [zSlots[0], zSlots[1], zSlots[S - 2], zSlots[S - 1]]
        for s in 2..<(S - 1) { ordered.append(zSlots[s]) }
        return ordered
    }

    private static func inferTemporal(cycles: [[Float]], weights w: Weights) -> [Float] {
        let hidden = cycles.map { row -> [Float] in
            (0..<16).map { o in
                var sum = w.filterBias[o]
                let base = o * 144
                for i in 0..<144 { sum += w.filterWeight[base + i] * row[i] }
                return Float(tanh(Double(sum)))
            }
        }
        let midCount = hidden.count - 4
        var avg = [Float](repeating: 0, count: 16)
        var top = [Float](repeating: -2.0, count: 16)
        for mIdx in 4..<hidden.count {
            for d in 0..<16 {
                let val = hidden[mIdx][d]
                avg[d] += val
                if val > top[d] { top[d] = val }
            }
        }
        let invMid = 1.0 / Float(midCount)
        for d in 0..<16 { avg[d] *= invMid }

        var cat = [Float]()
        cat.reserveCapacity(96)
        for r in 0..<4 { cat.append(contentsOf: hidden[r]) }
        cat.append(contentsOf: avg)
        cat.append(contentsOf: top)

        return (0..<5).map { k in
            var sum = w.headBias[k]
            let base = k * 96
            for i in 0..<96 { sum += w.headWeight[base + i] * cat[i] }
            return sum
        }
    }

    // Binary V6R1 payload (28,060 bytes, OOF-stacked specialist weights, SHA-256 1645582bdb6cb07845484a21a6b3c3894001dc686ede8a5fa415d26fc998725b).
    private static let payload = """
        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
        a2YCvemhXDx2m9G8W1xAPQ==
"""
}
