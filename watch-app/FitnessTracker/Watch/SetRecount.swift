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

    // Binary V6R1 payload (28,060 bytes, SHA-256 9694bffb6772e9d6590ba9181cb177e9d2a307836b79cc01d191aa6fc8317fb2).
    private static let payload = """
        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
        a2YCvemhXDx2m9G8W1xAPQ==
"""
}
