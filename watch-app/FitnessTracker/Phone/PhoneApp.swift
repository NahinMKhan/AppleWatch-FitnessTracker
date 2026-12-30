import SwiftUI
import UIKit

@main
struct FitnessPhoneApp: App {
    @Environment(\.scenePhase) private var phase
    // Opt in for a single development launch. Never persist this preference.
    private let keepAwake = ProcessInfo.processInfo.environment["FITNESS_TEST_AWAKE"] == "1"
    @StateObject private var sync = RecordingSync.shared
    @StateObject private var store = HistoryStore.shared

    init() { RecordingSync.shared.activate() }

    var body: some Scene {
        WindowGroup {
            MobileHome(store: store)
                .alert("Sync issue", isPresented: Binding(get: { sync.error != nil }, set: { _ in sync.error = nil })) {
                    Button("OK") {}
                } message: { Text(sync.error ?? "") }
                .alert("History", isPresented: Binding(get: { store.error != nil }, set: { _ in store.error = nil })) {
                    Button("OK") {}
                } message: { Text(store.error ?? "") }
                .onChange(of: phase, initial: true) { _, state in
                    UIApplication.shared.isIdleTimerDisabled = keepAwake && state == .active
                    if state == .active {
                        store.importRecordings()
                        WorkoutActivityController.shared.receive(sync.liveWorkout, mayStart: true)
                    }
                }
                .onChange(of: sync.liveWorkout?.updated) {
                    WorkoutActivityController.shared.receive(sync.liveWorkout, mayStart: phase == .active)
                }
                .tint(Style.accent)
                .preferredColorScheme(.dark)
        }
    }
}

private struct MobileHome: View {
    private enum Page: String, CaseIterable {
        case home = "Home"
        case profile = "Profile"

        var icon: String { self == .home ? "house" : "person.crop.circle" }
    }

    @ObservedObject var store: HistoryStore
    @AppStorage("mobileDisplayName") private var displayName = ""
    @AppStorage("mobileParticipant") private var participant: String?
    @State private var page: Page = .home
    @State private var feedScope: FeedScope = .all
    @State private var showingStart = false

    private var profilePerson: String? {
        if let participant, store.history.people.contains(participant) { return participant }
        // The earliest watch workout supplies the initial profile. Local phone
        // entries must not take that place when the first watch data arrives.
        return store.workouts.reversed().first { $0.sets[0].person != Style.phonePerson }?.sets[0].person
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Style.canvas.ignoresSafeArea()

            TabView(selection: $page) {
                WorkoutsView(store: store, displayName: displayName, participant: profilePerson,
                             scope: $feedScope)
                    .tag(Page.home)
                ProfileView(store: store, displayName: $displayName, participant: $participant,
                            profilePerson: profilePerson)
                    .tag(Page.profile)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .background(.clear)

            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: Style.dockBackdrop.opacity(0.94), location: 0.38),
                    .init(color: Style.dockBackdrop, location: 0.55)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 128)
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            dock
                .padding(.bottom, 8)
        }
        .onOpenURL { url in
            if url == WorkoutActivityAttributes.homeURL { page = .home }
        }
        .sheet(isPresented: $showingStart) {
            StartWorkoutView(store: store, person: profilePerson ?? Style.phonePerson) {
                feedScope = .mine
                page = .home
            }
        }
    }

    private var dock: some View {
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                ForEach(Page.allCases, id: \.self) { tab in
                    Button {
                        withAnimation(.smooth(duration: 0.28)) { page = tab }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: tab.icon).imageScale(.medium)
                            Text(tab.rawValue)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .foregroundStyle(page == tab ? Style.accent : Style.muted)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 48)
                        .background {
                            if page == tab { Capsule().fill(.white.opacity(0.08)) }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(page == tab ? .isSelected : [])
                }
            }
            .padding(4)
            .phoneGlass(interactive: true)

            Button {
                showingStart = true
            } label: {
                Image(systemName: "plus")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Style.accent)
                    .frame(width: 56, height: 56)
                    .phoneGlass(interactive: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Start workout")
        }
        .padding(.horizontal, 20)
    }
}

enum Style {
    static let accent = Color(red: 0.74, green: 0.98, blue: 0.65)
    static let negative = Color(red: 1, green: 0.40, blue: 0.39)
    static let muted = Color(white: 0.67)
    static let surface = Color(red: 0.10, green: 0.104, blue: 0.117)
    static let edge = Color.white.opacity(0.12)
    static let line = Color.white.opacity(0.09)
    static let dockBackdrop = Color(white: 0.035)
    static let phonePerson = "local-phone"

    static let screenTitle = Font.system(.largeTitle, weight: .bold)
    static let cardTitle = Font.system(.title2, weight: .semibold)
    static let metricLarge = Font.system(.title2, design: .rounded, weight: .semibold)
    static let body = Font.system(.body)
    static let caption = Font.system(.caption)

    static let canvas = LinearGradient(
        colors: [Color(red: 0.093, green: 0.099, blue: 0.115),
                 Color(red: 0.046, green: 0.048, blue: 0.058), Color(white: 0.035)],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )
    static let panel = LinearGradient(
        colors: [Color(red: 0.145, green: 0.151, blue: 0.171), surface],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )

    static func name(_ displayName: String) -> String {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "You" : trimmed
    }
}

struct PhoneHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(Style.screenTitle)
                .tracking(-0.5)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 16)
        .background(alignment: .top) {
            Rectangle()
                .fill(.ultraThinMaterial)
                .overlay(Style.canvas.opacity(0.75))
                .mask(alignment: .top) {
                    Rectangle().overlay(alignment: .bottom) {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                            .frame(height: 24)
                            .blendMode(.destinationOut)
                    }
                    .compositingGroup()
                }
                .ignoresSafeArea(edges: .top)
        }
    }
}

struct PhoneMetric: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label.uppercased())
                .font(Style.caption.weight(.semibold))
                .tracking(0.5)
                .foregroundStyle(Style.muted)
            Text(value)
                .font(Style.metricLarge)
                .monospacedDigit()
                .tracking(-0.4)
                .lineLimit(1)
                .minimumScaleFactor(0.66)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

extension View {
    func phonePanel(radius: CGFloat = 24) -> some View {
        background(Style.panel, in: RoundedRectangle(cornerRadius: radius))
            .overlay {
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(Style.edge, lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }

    @ViewBuilder
    func phoneGlass(interactive: Bool = false) -> some View {
        if #available(iOS 26, *) {
            glassEffect(interactive ? .regular.interactive() : .regular, in: Capsule())
        } else {
            background(.ultraThinMaterial, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(
                        LinearGradient(colors: [.white.opacity(0.22), Style.edge],
                                       startPoint: .top, endPoint: .bottom),
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
                }
        }
    }

    func phoneBackdrop() -> some View {
        background(Style.canvas.ignoresSafeArea())
    }
}
