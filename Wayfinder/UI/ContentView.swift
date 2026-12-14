import SwiftUI

struct ContentView: View {
    let controller: HikeController

    @State private var confirmRestart = false

    var body: some View {
        VStack(spacing: 0) {
            header
            divider
            mapArea
            divider
            footer
        }
        .background(Palette.ground.color.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .alert(
            "Something went wrong",
            isPresented: Binding(get: { controller.errorMessage != nil }, set: { if !$0 { controller.errorMessage = nil } }),
            presenting: controller.errorMessage
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
        .confirmationDialog("Start a new hike? Your last track will be replaced.", isPresented: $confirmRestart, titleVisibility: .visible) {
            Button("Start new hike") { controller.start() }
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(Palette.rule.color)
            .frame(height: 1)
            .accessibilityHidden(true)
    }

    // MARK: - Header: stopwatch + sun

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Stopwatch(hike: controller.hike)
            Spacer()
            sunLabel(rising: true, controller.hike?.sun.sunrise)
            sunLabel(rising: false, controller.hike?.sun.sunset)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func sunLabel(rising: Bool, _ date: Date?) -> some View {
        HStack(spacing: 5) {
            Image(systemName: rising ? "sunrise" : "sunset")
                .font(.system(size: 13))
            Text(sunText(date, controller.hike?.sun.kind))
                .font(.hud(14))
        }
        .foregroundStyle(Palette.sun.color)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(rising ? "Sunrise" : "Sunset") \(sunText(date, controller.hike?.sun.kind))")
    }

    private func sunText(_ date: Date?, _ kind: SunTimes.Kind?) -> String {
        switch kind {
        case .polarDay: "All day"
        case .polarNight: "None"
        default: date?.formatted(date: .omitted, time: .shortened) ?? "--:--"
        }
    }

    // MARK: - Map

    @ViewBuilder
    private var mapArea: some View {
        ZStack {
            if let hike = controller.hike {
                HikeMapView(
                    map: controller.map,
                    elevation: controller.elevation,
                    hike: hike,
                    magneticHeading: controller.heading.magneticHeading,
                    onCorrect: controller.correctPosition(to:)
                )
                .overlay(alignment: .top) { mapStatusChip(hike) }
            } else {
                placeholder
            }
            if case .starting(let message) = controller.phase {
                MapChip {
                    Text(message).font(.hud(16))
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    /// Tracking starts before the map arrives; this says where the map is.
    @ViewBuilder
    private func mapStatusChip(_ hike: HikeSession) -> some View {
        switch hike.mapStatus {
        case .downloading where controller.map == nil:
            MapChip { Text("Downloading map…") }
                .padding(.top, 10)
                .accessibilityLabel("Map downloading. Tracking has already started.")
        case .failed:
            Button {
                controller.retryMap()
            } label: {
                MapChip(tint: Palette.accentText) {
                    VStack(spacing: 2) {
                        Text("No map · tap to retry")
                        if let reason = controller.mapFailureReason {
                            Text(reason)
                                .font(.hud(10))
                                .foregroundStyle(Palette.textDim.color)
                                .multilineTextAlignment(.center)
                        }
                    }
                }
            }
            .buttonStyle(.plain)
            .padding(.top, 10)
            .padding(.horizontal, 60)
        default:
            EmptyView()
        }
    }

    private var placeholder: some View {
        VStack(spacing: 20) {
            Spacer()
            CompassView(heading: controller.heading.magneticHeading)
            Text("Press Start at the trailhead.\nWayfinder takes one GPS fix and\nstarts tracking your steps.\nThe map downloads meanwhile.")
                .font(.hud(12))
                .multilineTextAlignment(.center)
                .foregroundStyle(Palette.textDim.color)
            if !controller.pedometerAvailable {
                Text("Step counting isn't available on this device.")
                    .font(.hud(11))
                    .foregroundStyle(Palette.accentText.color)
            }
            Spacer()
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Footer: stats + start/stop

    private var footer: some View {
        VStack(spacing: 12) {
            HStack {
                stat(distanceText, "mi")
                Spacer()
                stat((controller.hike?.steps ?? 0).formatted(), "stp")
                Spacer()
                stat(headingText, nil)
            }
            actionButton
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var distanceText: String {
        String(format: "%.2f", (controller.hike?.distanceWalked ?? 0) / 1_609.344)
    }

    private var headingText: String {
        guard let m = controller.heading.magneticHeading else { return "---°" }
        return String(format: "%03d° %@", Int(m.rounded()) % 360, Bearing.compassPoint(m))
    }

    @ViewBuilder
    private var actionButton: some View {
        switch controller.phase {
        case .idle:
            Button("Start") { controller.start() }
                .buttonStyle(HUDButtonStyle())
        case .stopped:
            Button("Start") { confirmRestart = true }
                .buttonStyle(HUDButtonStyle())
        case .starting:
            Button("Cancel") { controller.cancelStart() }
                .buttonStyle(HUDButtonStyle(filled: false))
        case .tracking:
            HoldToStopButton { Task { await controller.stop() } }
        }
    }

    private func stat(_ value: String, _ unit: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(value)
                .font(.hud(20))
                .foregroundStyle(Palette.text.color)
            if let unit {
                Text(unit)
                    .font(.hud(13))
                    .foregroundStyle(Palette.textDim.color)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Elapsed hike time. Ticks once a second only while a hike is running and the
/// app is on screen (TimelineView pauses in the background).
private struct Stopwatch: View {
    let hike: HikeSession?

    var body: some View {
        if let hike, hike.isActive {
            TimelineView(.periodic(from: hike.startDate, by: 1)) { context in
                label(hike.elapsed(at: context.date))
            }
        } else {
            label(hike?.elapsed(at: Date()) ?? 0)
        }
    }

    private func label(_ seconds: TimeInterval) -> some View {
        let s = Int(max(0, seconds))
        return Text(String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60))
            .font(.hud(26, weight: .light))
            .tracking(1)
            .foregroundStyle(Palette.text.color)
            .monospacedDigit()
    }
}
