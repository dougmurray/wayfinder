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
        .background(Palette.ink.color.ignoresSafeArea())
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

    /// A dotted rule, one art pixel tall.
    private var divider: some View {
        DitherFill()
            .frame(height: Pixel.size)
            .accessibilityHidden(true)
    }

    // MARK: - Header: stopwatch + sun

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Stopwatch(hike: controller.hike)
            Spacer()
            sunLabel(rising: true, controller.hike?.sun.sunrise)
            sunLabel(rising: false, controller.hike?.sun.sunset)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func sunLabel(rising: Bool, _ date: Date?) -> some View {
        HStack(spacing: 4) {
            PixelImage(image: SunSprite.image(rising: rising))
            Text(sunText(date, controller.hike?.sun.kind))
                .font(.pixel(15))
                .foregroundStyle(Palette.paper.color)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(rising ? "Sunrise" : "Sunset") \(sunText(date, controller.hike?.sun.kind))")
    }

    private func sunText(_ date: Date?, _ kind: SunTimes.Kind?) -> String {
        switch kind {
        case .polarDay: "ALL DAY"
        case .polarNight: "NONE"
        default: date?.formatted(date: .omitted, time: .shortened) ?? "--:--"
        }
    }

    // MARK: - Map

    @ViewBuilder
    private var mapArea: some View {
        ZStack {
            if let hike = controller.hike {
                PixelMapView(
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
                Text(message.uppercased())
                    .font(.pixel(16))
                    .foregroundStyle(Palette.paper.color)
                    .padding(14)
                    .pixelPanel()
            }
        }
        .frame(maxHeight: .infinity)
    }

    /// Tracking starts before the map arrives; this says where the map is.
    @ViewBuilder
    private func mapStatusChip(_ hike: HikeSession) -> some View {
        switch hike.mapStatus {
        case .downloading where controller.map == nil:
            Text("DOWNLOADING MAP…")
                .font(.pixel(12))
                .foregroundStyle(Palette.paper.color)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .pixelPanel()
                .padding(.top, 10)
                .accessibilityLabel("Map downloading. Tracking has already started.")
        case .failed:
            Button {
                controller.retryMap()
            } label: {
                VStack(spacing: 2) {
                    Text("NO MAP · TAP TO RETRY")
                        .font(.pixel(12))
                    if let reason = controller.mapFailureReason {
                        Text(reason)
                            .font(.pixel(9))
                            .multilineTextAlignment(.center)
                    }
                }
                .foregroundStyle(Palette.ink.color)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .pixelPanel(Palette.paper, border: Palette.ink)
            }
            .buttonStyle(.plain)
            .padding(.top, 10)
            .padding(.horizontal, 56)
        default:
            EmptyView()
        }
    }

    private var placeholder: some View {
        VStack(spacing: 18) {
            Spacer()
            CompassView(heading: controller.heading.magneticHeading)
            Text("Press START at the trailhead.\nWayfinder takes one GPS fix and\nstarts tracking your steps.\nThe map downloads meanwhile.")
                .font(.pixel(12))
                .multilineTextAlignment(.center)
                .foregroundStyle(Palette.paper.color.opacity(0.75))
            if !controller.pedometerAvailable {
                Text("Step counting isn't available on this device.")
                    .font(.pixel(11))
                    .foregroundStyle(Palette.paper.color)
            }
            Spacer()
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Footer: stats + start/stop

    private var footer: some View {
        VStack(spacing: 10) {
            HStack {
                stat(distanceText, "MI")
                Spacer()
                stat((controller.hike?.steps ?? 0).formatted(), "STP")
                Spacer()
                stat(headingText, nil)
            }
            actionButton
        }
        .padding(.horizontal, 14)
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
            Button("START") { controller.start() }
                .buttonStyle(PixelButtonStyle())
        case .stopped:
            Button("START") { confirmRestart = true }
                .buttonStyle(PixelButtonStyle())
        case .starting:
            Button("CANCEL") { controller.cancelStart() }
                .buttonStyle(PixelButtonStyle(filled: false))
        case .tracking:
            HoldToStopButton { Task { await controller.stop() } }
        }
    }

    private func stat(_ value: String, _ unit: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(value)
                .font(.pixel(18))
                .foregroundStyle(Palette.paper.color)
            if let unit {
                Text(unit)
                    .font(.pixel(11))
                    .foregroundStyle(Palette.paper.color.opacity(0.6))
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
            .font(.pixel(24))
            .foregroundStyle(Palette.paper.color)
            .monospacedDigit()
    }
}

/// 9×6 sun on a horizon, with an up or down arrow. White on black.
private enum SunSprite {
    static func image(rising: Bool) -> CGImage? {
        rising ? rise : set
    }

    private static let rise = draw(rising: true)
    private static let set = draw(rising: false)

    private static func draw(rising: Bool) -> CGImage? {
        let rows = rising ? [
            "....A....",
            "...AAA...",
            ".........",
            "..S.S.S..",
            ".S.S.S.S.",
            "HHHHHHHHH",
        ] : [
            "..S.S.S..",
            ".S.S.S.S.",
            "HHHHHHHHH",
            ".........",
            "...AAA...",
            "....A....",
        ]
        var canvas = PixelCanvas(width: 9, height: rows.count)
        for (y, row) in rows.enumerated() {
            for (x, ch) in row.enumerated() where ch != "." {
                canvas[x, y] = Palette.paper
            }
        }
        return canvas.makeImage()
    }
}
