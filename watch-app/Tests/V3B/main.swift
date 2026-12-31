// Synthetic signals and expected features from the reference Python implementation.
// From the repository root, run bash watch-app/Tests/V3B/verify.sh.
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

precondition(V3B.delta(nil) == 0)
precondition(V3B.delta([Double.nan]) == 0)
precondition(V3B.delta([0.0]) == 0)

// Synthetic classifier probe -1
precondition(V3B.delta([
    1.7458824816012977, 0.25873582892315405, 1.2198507434603503, 1.2874890162826538,
    1.1332350460821339, 1.8587377971926142, -1.4714800946103117, -0.08334432880777665,
    0.536283581477794, 0.7490432389165588, -0.05177665311161911, -0.7086011776183454,
    0.5276399058235777, 0.09017256937194962, 0.6722051276503163, 0.6582807812325037,
    0.42664098955193697, 0.2585523672018952, 0.9741289168653531, 0.0,
    0.0, 0.0, 0.0
]) == -1)

// Synthetic classifier probe 0
precondition(V3B.delta([
    1.8969872023189944, 0.2762803160802211, 0.9432181324906899, 1.069708327282799,
    0.7748637391886782, 1.8662713272516431, 0.12277182519511898, -3.6781334489511677,
    0.8733414038724713, 0.7025600837810219, 0.6122211773432517, 0.4278531939614352,
    0.40598340927559645, 0.1462632580891119, 0.16410551186886252, -0.32428600778026817,
    -0.09339312261222145, -0.1306305927803671, 4.174678692229344, 1.0,
    0.0, 0.0, 0.0
]) == 0)

// Synthetic classifier probe 1
precondition(V3B.delta([
    2.9137728952494006, 0.2329666782885546, 0.7211345651453953, 0.7426498489752859,
    0.9283993149202154, 1.0629990607852409, -1.2778907583044397, -0.7318280855633771,
    0.5485343487240311, 1.2230305580963297, 0.1770481210417237, 0.4921375900329522,
    0.31419615795985506, 1.3442735213437234, -0.009162458486408787, 0.6344832340924376,
    -0.03329808024114836, 0.09011319071618679, 1.3350659379868373, 1.0,
    0.0, 0.0, 1.0
]) == 1)

// Synthetic classifier probe abstain
precondition(V3B.delta([
    2.5298617462990975, -0.003204033459744099, 1.5332622499375095, 0.8431065895808112,
    0.5382131630775846, 1.909144891576659, 0.553961019301441, -1.016231571937317,
    0.29887036559111313, 0.887946440959436, 0.5081752482839806, 0.15952238215646347,
    0.7535353908640221, 0.09434193963277016, -0.3659498508370508, 0.20803667005776824,
    -0.08222073691320027, -0.1359796058010046, 0.6943095254329159, 0.0,
    0.0, 0.0, 1.0
]) == 0)

var track = Track()
for i in 0..<100 {
    let x = Float(i % 13 - 6) / 8
    let y = Float(i % 7) / 16
    track.add([x, y, 0, 0, -2 * x, 0], Float(i % 11) / 16, keep: nil)
}
let heights: [Float] = [0.3, 0.7, 0.8, 0.9, 0.6, 0.4]
let all = zip([16, 30, 43, 57, 72, 85], heights).map {
    SetTracker.Peak(frame: $0.0, height: $0.1)
}

// 1. Abstention when fewer than 3 retained peaks
precondition(V3B.features(kept: Array(all[1...2]), raw: Array(all.prefix(3)), all: all, lean: 0, track: track, points: 12) == nil)
precondition(V3B.features(kept: Array(all[1...1]), raw: Array(all.prefix(2)), all: all, lean: 0, track: track, points: 12) == nil)

// 2. Exact Python parity for 4-peak kept set (all[1...4])
let actual4 = V3B.features(kept: Array(all[1...4]), raw: Array(all.prefix(5)), all: all, lean: 1, track: track, points: 12)!
let expected4: [Double] = [
    2.6390573296152584, 0.05832118435198043, 1.0714285714285714, 0.9285714285714286,
    1.0714285714285714, 1.1163795431991281, -0.2694150173551316, -0.7111643045199929,
    0.32589285714285715, 0.2875, 0.2857142857142857, 0.3392857142857143,
    0.9162790871438999, 0.5177387980359899, 0.6033348342297519, -0.10850779819514174,
    0.30000001192092896, 0.34285714796611244, 0.40521523867913517, 1.0,
    0.0, 0.0, 1.0
]
precondition(actual4.count == expected4.count)
for i in expected4.indices {
    precondition(abs(actual4[i] - expected4[i]) < 1e-8, "4-peak feature mismatch at \(i): \(actual4[i]) vs \(expected4[i])")
}

// 3. Exact Python parity for minimum-eligible 3-peak kept set (all[1...3])
let actual3 = V3B.features(kept: Array(all[1...3]), raw: Array(all.prefix(4)), all: all, lean: -1, track: track, points: 12)!
let expected3: [Double] = [
    2.6026896854443837, 0.037037037037037035, 1.037037037037037, 0.9629629629629629,
    1.037037037037037, 1.3857945605542599, -0.5388300347102634, 0.8104302517775521,
    0.32589285714285715, 0.29464285714285715, 0.2980769230769231, 0.28846153846153844,
    0.9840462964476594, 0.9264452073199861, 0.9065401245294135, 0.7260683962981528,
    0.27777778881567494, 0.46666668521033394, 0.8469645258439965, 1.0,
    0.0, 1.0, 0.0
]
precondition(actual3.count == expected3.count)
for i in expected3.indices {
    precondition(abs(actual3[i] - expected3[i]) < 1e-8, "3-peak feature mismatch at \(i): \(actual3[i]) vs \(expected3[i])")
}
precondition(V3B.delta(actual3) == 1, "Expected 3-peak delta == 1, got \(V3B.delta(actual3))")

print("V3B extended parity checks passed (2-peak abstain, 3-peak parity, 4-peak parity, 4 classifier probes)")
