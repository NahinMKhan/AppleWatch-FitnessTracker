// Synthetic signals and exact Python reference parity checks for V6 SetRecount.
// From the repository root, run bash watch-app/Tests/V6/verify.sh.
import Foundation

struct MotionNet {
    struct Output {
        let active: Float
        let names: [Float]
        let rep: Float
        let features: [Float]
        let motion: [Float]
    }
}

precondition(SetRecount.isLoaded, "Failed to decode embedded V6R1 weights")

// 1. Decision rule thresholds (0.55 for +/-1/0, 0.75 for +/-2), minResult == 2, and V3B fallback.
precondition(SetRecount.decide(probabilities: [0.80, 0.05, 0.10, 0.03, 0.02], streamingCount: 6, v3bDelta: 0) == -2)
precondition(SetRecount.decide(probabilities: [0.74, 0.06, 0.15, 0.03, 0.02], streamingCount: 6, v3bDelta: -1) == -1)
precondition(SetRecount.decide(probabilities: [0.85, 0.05, 0.05, 0.03, 0.02], streamingCount: 3, v3bDelta: -1) == -1)
precondition(SetRecount.decide(probabilities: [0.02, 0.03, 0.10, 0.05, 0.80], streamingCount: 5, v3bDelta: 0) == 2)
precondition(SetRecount.decide(probabilities: [0.02, 0.03, 0.15, 0.06, 0.74], streamingCount: 5, v3bDelta: 1) == 1)
precondition(SetRecount.decide(probabilities: [0.02, 0.60, 0.30, 0.05, 0.03], streamingCount: 4, v3bDelta: 0) == -1)
precondition(SetRecount.decide(probabilities: [0.02, 0.05, 0.30, 0.60, 0.03], streamingCount: 4, v3bDelta: 0) == 1)
precondition(SetRecount.decide(probabilities: [Double.nan, 0, 1, 0, 0], streamingCount: 5, v3bDelta: 1) == 1)

// 2. End-to-end streaming SetTracker + SetRecount parity (Squats set with missed internal rep at frame 77: V3B=0, V6=+1).
let logitsSquats: [Float] = [
    -7.5153675, -7.5153675, -7.5153675, -7.5153675, -7.5153675, -7.5153675,
    -7.5153675, -7.5153675, -7.5153675, -7.5153675, -7.5153675, -7.5153675,
    -7.5153675, -7.5153675, -7.5153675, -7.5153675, -7.5153675, -0.015367508,
    -7.5153675, -7.5153675, -7.5153675, -7.5153675, -7.5153675, -7.5153675,
    -7.5153675, -7.5153675, -7.5153675, -7.5153675, -7.5153675
]
let truePeaksSq: Set<Int> = [35, 49, 63, 77, 91, 105, 119]
var tracker = SetTracker()
var closedSq: SetTracker.Open?
for t in 0..<175 {
    let inSet = (24...127).contains(t)
    let act: Float = inSet ? 0.96 : 0.02
    let ph = 2.0 * Double.pi * Double(t - 35) / 14.0
    let mot: [Float]
    if inSet || (21...133).contains(t) {
        mot = [
            Float(0.45 * sin(ph)), Float(0.30 * cos(ph)), Float(0.15 * cos(2 * ph)),
            Float(1.80 * cos(ph)), Float(-1.40 * sin(ph)), Float(0.60 * sin(2 * ph))
        ]
    } else {
        mot = [0, 0, 0, 0, 0, 0]
    }
    var rep: Float = 0.02
    if truePeaksSq.contains(t) {
        rep = (t == 77) ? 0.08 : 0.92
    }
    if let s = tracker.add(MotionNet.Output(active: act, names: logitsSquats, rep: rep, features: [0, 0], motion: mot)) {
        closedSq = s
    }
}
guard let sqSet = closedSq else { fatalError("Expected streaming Squats set to close") }
precondition(sqSet.reps == [35, 49, 63, 91, 105, 119], "Unexpected kept chain: \(sqSet.reps)")
precondition(sqSet.countDelta == 1, "Expected V6 to recover missed internal rep (+1), got \(sqSet.countDelta)")

// 3. Direct 65-feature, 144-phase temporal tensor, and 5-class probability parity on -1 Deadlifts fixture.
let edgeMean: [Double] = [
    2.6694613521443187, 0.08062933347503559, 1.1708040153832044, 0.9919856201582524,
    1.0184423562947151, 1.6435088867492358, -0.20551869930143524, -0.5645868641772133,
    0.8246834863310681, 0.9482136639028877, 0.238530411300808, 0.29644235292767074,
    0.7801806208100308, 0.6578336226031388, 0.17973337187315444, 0.06113710859643798,
    0.06394910121541932, 0.02413797985627748, 0.7218346029436291, 0.09893822393822393,
    0.013513513513513514, 0.07239382239382239, 0.028474903474903474
]
var mot1 = [[Float]](repeating: [Float](repeating: 0, count: 6), count: 140)
var act1 = [Float](repeating: 0.02, count: 140)
var rep1 = [Float](repeating: 0.01, count: 140)
for t in 34...106 {
    let ph = 2.0 * Double.pi * Double(t - 36) / 16.0
    mot1[t] = [Float(0.8 * sin(ph)), Float(0.5 * cos(ph)), 0, Float(1.1 * cos(ph)), 0, 0]
    act1[t] = 0.96
}
let kept1 = [20, 36, 52, 68, 84, 100]
for pk in kept1 { rep1[pk] = (pk == 20) ? 0.22 : 0.92 }
var old1 = edgeMean
old1[6] = -2.2
old1[8] = 0.05
old1[12] = -0.2
let probs1: [Double] = [
    0.0021428572945296764, 0.0021428572945296764, 0.0021428572945296764, 0.0021428572945296764,
    0.0021428572945296764, 0.0021428572945296764, 0.0021428572945296764, 0.0021428572945296764,
    0.0021428572945296764, 0.0021428572945296764, 0.0021428572945296764, 0.0021428572945296764,
    0.0021428572945296764, 0.0021428572945296764, 0.0021428572945296764, 0.0021428572945296764,
    0.0021428572945296764, 0.0021428572945296764, 0.940000057220459, 0.0021428572945296764,
    0.0021428572945296764, 0.0021428572945296764, 0.0021428572945296764, 0.0021428572945296764,
    0.0021428572945296764, 0.0021428572945296764, 0.0021428572945296764, 0.0021428572945296764,
    0.0021428572945296764
]
let eval1 = SetRecount.evaluate(motion: mot1, active: act1, rep: rep1, kept: kept1, peaks: kept1,
                                v3bFeatures: old1, v3bDelta: 0, probabilities: probs1)!
let expectedX1: [Double] = [
    2.6694613521443187, 0.08062933347503559, 1.1708040153832044, 0.9919856201582524,
    1.0184423562947151, 1.6435088867492358, -2.2, -0.5645868641772133,
    0.05, 0.9482136639028877, 0.238530411300808, 0.29644235292767074,
    -0.2, 0.6578336226031388, 0.17973337187315444, 0.06113710859643798,
    0.06394910121541932, 0.02413797985627748, 0.7218346029436291, 0.09893822393822393,
    0.013513513513513514, 0.07239382239382239, 0.028474903474903474, 1.791759469228055,
    0.935683315279734, 0.5846986431116241, 0.7975308463713269, -3.1349999690428376,
    -0.031250033711936354, -1.5650000991299748, 0.11999999731779099, 0.1699999962002039,
    0.0, 0.13999999687075615, 1.0, 1.0,
    0.0, 0.6622750968000426, 0.0, 0.0,
    0.8943490371369126, 0.4717473444344466, 0.21130084635123303, 0.0,
    1.0, 0.0, 0.9200000166893005, 0.0,
    0.0, -0.0, -0.0, 0.0,
    0.14999999664723873, -0.0, -0.0, 0.0,
    0.8889123507308463, 0.0007190037732636156, -0.0035924358913570487, 0.8889123507308463,
    -1.8295109910669294, -0.039168051211527555, 0.14953270507427338, 0.16822429320855756,
    -0.5794392634970267
]
let expectedCyc1: [Float] = [
    0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0,
    0.024962492, -0.037665509, 0, -0.082864113, 0, 0,
    -0.95999998, -0.98000002, -0.018762702, 0, 0, 1,
    0.024962492, -0.037665509, 0, -0.082864113, 0, 0,
    -0.95999998, -0.98000002, -0.03769502, 0, 0, 1,
    0.024962492, -0.037665509, 0, -0.082864113, 0, 0,
    -0.95999998, -0.98000002, -0.041027695, 0, 0, 1
]
let expectedProbs1: [Double] = [
    0.0029729265203018943, 0.8833859334649536, 0.11296099568598915, 0.00011082521068630737,
    0.0005693191180689304
]
precondition(eval1.features.count == 65 && eval1.firstCycleRow.count == 144)
for i in 0..<65 {
    precondition(abs(eval1.features[i] - expectedX1[i]) < 1e-9,
                 "Feature \(i) mismatch: \(eval1.features[i]) vs \(expectedX1[i])")
}
for i in 0..<144 {
    precondition(abs(eval1.firstCycleRow[i] - expectedCyc1[i]) < 1e-5,
                 "Temporal cycle[0][\(i)] mismatch: \(eval1.firstCycleRow[i]) vs \(expectedCyc1[i])")
}
for i in 0..<5 {
    precondition(abs(eval1.probabilities[i] - expectedProbs1[i]) < 1e-6,
                 "Probability[\(i)] mismatch: \(eval1.probabilities[i]) vs \(expectedProbs1[i])")
}
precondition(eval1.delta == -1, "Expected -1 recount, got \(eval1.delta)")

// 4. Unsupported exercise (Other -> specialistFactor == 0) + specialist uncertain prediction retains V3B fallback (+1 or -1).
var motU = [[Float]](repeating: [Float](repeating: 0, count: 6), count: 95)
var actU = [Float](repeating: 0.03, count: 95)
var repU = [Float](repeating: 0.02, count: 95)
for t in 0..<95 {
    let ph = 2.0 * Double.pi * Double(t - 24) / 24.0
    motU[t] = [Float(0.9 * sin(ph)), Float(0.6 * cos(ph)), 0, Float(1.2 * cos(ph)), Float(-1.1 * sin(ph)), 0]
    if (20...48).contains(t) { actU[t] = 0.95 }
}
let keptU = [20, 31, 42]
for pk in keptU { repU[pk] = (pk == 31) ? 0.14 : 0.93 }
let probsOther: [Double] = [
    0.0014285714132711291, 0.0014285714132711291, 0.0014285714132711291, 0.0014285714132711291,
    0.0014285714132711291, 0.0014285714132711291, 0.0014285714132711291, 0.0014285714132711291,
    0.0014285714132711291, 0.0014285714132711291, 0.0014285714132711291, 0.0014285714132711291,
    0.0014285714132711291, 0.0014285714132711291, 0.0014285714132711291, 0.0014285714132711291,
    0.0014285714132711291, 0.0014285714132711291, 0.0014285714132711291, 0.0014285714132711291,
    0.0014285714132711291, 0.0014285714132711291, 0.0014285714132711291, 0.0014285714132711291,
    0.0014285714132711291, 0.0014285714132711291, 0.0014285714132711291, 0.0014285714132711291,
    0.9599999785423279
]
let evalOther = SetRecount.evaluate(motion: motU, active: actU, rep: repU, kept: keptU, peaks: keptU,
                                    v3bFeatures: edgeMean, v3bDelta: 0, probabilities: probsOther)!
let expectedProbsOther: [Double] = [
    0.016445987902444552, 0.02007580754050999, 0.7089149726578833, 0.24635297730370448,
    0.008210254595457711
]
precondition(evalOther.specialistFactor == 0, "Expected Other specialistFactor == 0, got \(evalOther.specialistFactor)")
for i in 0..<5 {
    precondition(abs(evalOther.probabilities[i] - expectedProbsOther[i]) < 1e-6,
                 "Other probability[\(i)] mismatch: \(evalOther.probabilities[i]) vs \(expectedProbsOther[i])")
}
precondition(evalOther.delta == 0)

let probsDlU: [Double] = [
    0.0021428572945296764, 0.0021428572945296764, 0.0021428572945296764, 0.0021428572945296764,
    0.0021428572945296764, 0.0021428572945296764, 0.0021428572945296764, 0.0021428572945296764,
    0.0021428572945296764, 0.0021428572945296764, 0.0021428572945296764, 0.0021428572945296764,
    0.0021428572945296764, 0.0021428572945296764, 0.0021428572945296764, 0.0021428572945296764,
    0.0021428572945296764, 0.0021428572945296764, 0.940000057220459, 0.0021428572945296764,
    0.0021428572945296764, 0.0021428572945296764, 0.0021428572945296764, 0.0021428572945296764,
    0.0021428572945296764, 0.0021428572945296764, 0.0021428572945296764, 0.0021428572945296764,
    0.0021428572945296764
]
let evalUPlus = SetRecount.evaluate(motion: motU, active: actU, rep: repU, kept: keptU, peaks: keptU,
                                    v3bFeatures: edgeMean, v3bDelta: 1, probabilities: probsDlU)!
let evalUMinus = SetRecount.evaluate(motion: motU, active: actU, rep: repU, kept: keptU, peaks: keptU,
                                     v3bFeatures: edgeMean, v3bDelta: -1, probabilities: probsDlU)!
let expectedProbsU: [Double] = [
    0.007255103349213302, 0.029302100476025977, 0.4385380390856409, 0.5209318253413144,
    0.0039729317478054225
]
precondition(evalUPlus.specialistFactor > 0.8, "Expected Deadlifts specialistFactor > 0.8")
for i in 0..<5 {
    precondition(abs(evalUPlus.probabilities[i] - expectedProbsU[i]) < 1e-6,
                 "Uncertain probability[\(i)] mismatch: \(evalUPlus.probabilities[i]) vs \(expectedProbsU[i])")
}
precondition(evalUPlus.delta == 1 && evalUMinus.delta == -1, "Uncertain V6 must retain v3bDelta")

// 5. Ineligible (< 3 kept peaks or NaN) returns nil so caller retains V3B.
precondition(SetRecount.evaluate(motion: motU, active: actU, rep: repU, kept: [20, 31], peaks: [20, 31],
                                 v3bFeatures: edgeMean, v3bDelta: 0, probabilities: probsOther) == nil)
var nanOld = edgeMean
nanOld[0] = .nan
precondition(SetRecount.evaluate(motion: motU, active: actU, rep: repU, kept: keptU, peaks: keptU,
                                 v3bFeatures: nanOld, v3bDelta: 0, probabilities: probsOther) == nil)

print("V6 SetRecount parity checks passed (thresholds, streaming +1 recovery, 65-feature/144-cycle/5-class parity, Other routing, V3B fallback)")
