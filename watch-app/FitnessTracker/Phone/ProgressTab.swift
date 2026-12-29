import Charts
import SwiftUI

/// Every exercise with its latest result. Tap one for its chart.
struct ProgressTab: View {
    @ObservedObject var store: HistoryStore

    private var names: [String] {
        var seen = Set<String>()
        return store.workouts.flatMap { $0.exercises.map(\.name) }.filter { seen.insert($0).inserted }
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.workouts.isEmpty {
                    ContentUnavailableView("Nothing to compare yet", systemImage: "chart.xyaxis.line",
                                           description: Text("Your progress on each exercise appears after your first workout."))
                } else {
                    List(names, id: \.self) { name in
                        let points = History.progress(of: name, in: store.workouts)
                        NavigationLink(value: name) {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(name).font(.headline)
                                    if let last = points.last {
                                        Text(last.weight > 0 ? "\(last.weight.formatted()) lb" : "\(last.reps) reps")
                                            .font(.subheadline).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if points.count > 1 { change(points) }
                            }
                        }
                        .listRowBackground(Style.surface)
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Progress")
            .navigationDestination(for: String.self) { name in
                ExerciseProgress(name: name, points: History.progress(of: name, in: store.workouts))
            }
        }
    }

    /// Change since the first workout, in weight or, without any, in repetitions.
    private func change(_ points: [ProgressPoint]) -> some View {
        let weighted = points.contains { $0.weight > 0 }
        let first = weighted ? points.first!.weight : Double(points.first!.reps)
        let last = weighted ? points.last!.weight : Double(points.last!.reps)
        let sign = last > first ? "+" : last < first ? "−" : ""
        return Text(last == first ? "Same" : "\(sign)\(abs(last - first).formatted()) \(weighted ? "lb" : "reps")")
            .font(.subheadline.weight(.semibold)).monospacedDigit()
            .foregroundStyle(last > first ? .green : .secondary)
    }
}

struct ExerciseProgress: View {
    private enum Measure: String, CaseIterable { case weight = "Top weight", reps = "Most reps", volume = "Total" }

    let name: String
    let points: [ProgressPoint]
    @State private var chosen: Measure?
    @State private var selected: Date?

    private var weighted: Bool { points.contains { $0.weight > 0 } }
    private var measure: Measure { chosen ?? (weighted ? .weight : .reps) }

    private func value(_ p: ProgressPoint) -> Double {
        switch measure {
        case .weight: p.weight
        case .reps: Double(p.reps)
        case .volume: p.volume
        }
    }

    private func text(_ p: ProgressPoint) -> String {
        "\(value(p).formatted(.number.precision(.fractionLength(0...1)))) \(measure == .reps ? "reps" : "lb")"
    }

    private var focus: ProgressPoint? {
        guard let selected else { return points.last }
        return points.min { abs($0.date.timeIntervalSince(selected)) < abs($1.date.timeIntervalSince(selected)) }
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    if weighted {
                        Picker("Measure", selection: Binding { measure } set: { chosen = $0 }) {
                            ForEach(Measure.allCases, id: \.self) { Text($0.rawValue) }
                        }
                        .pickerStyle(.segmented)
                    }
                    if let focus {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(text(focus)).font(.system(.title, design: .rounded, weight: .bold))
                            Text(focus.date, format: .dateTime.weekday().month().day()).font(.subheadline).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if points.count > 1 { chart } else {
                        Text("Do it again to see a trend.").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)
            }
            .listRowBackground(Style.surface)
            Section("Workouts") {
                ForEach(points.reversed()) { p in
                    HStack {
                        Text(p.date, format: .dateTime.weekday().month().day())
                        Spacer()
                        Text(text(p)).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
            .listRowBackground(Style.surface)
        }
        .scrollContentBackground(.hidden)
        .background(Color.black.ignoresSafeArea())
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var chart: some View {
        Chart {
            ForEach(points) { p in
                LineMark(x: .value("Date", p.date), y: .value(measure.rawValue, value(p)))
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .foregroundStyle(.green)
            }
            if selected != nil, let focus {
                RuleMark(x: .value("Date", focus.date)).lineStyle(StrokeStyle(lineWidth: 1)).foregroundStyle(.white.opacity(0.35))
            }
            if let focus {
                PointMark(x: .value("Date", focus.date), y: .value(measure.rawValue, value(focus)))
                    .symbolSize(90).foregroundStyle(.green)
            }
        }
        .chartXSelection(value: $selected)
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) { AxisValueLabel(format: .dateTime.month().day()) } }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) {
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(.white.opacity(0.15))
                AxisValueLabel()
            }
        }
        .frame(height: 200)
    }
}
