import SwiftUI

struct ContentView: View {
    let controller: HikeController

    @State private var confirmStop = false
    @State private var confirmRestart = false

    var body: some View {
        VStack(spacing: 10) {
            header
            mapArea
            footer
        }
        .padding(10)
        .background(Palette.night.color.ignoresSafeArea())
        .alert(
            "Something went wrong",
            isPresented: Binding(get: { controller.errorMessage != nil }, set: { if !$0 { controller.errorMessage = nil } }),
            presenting: controller.errorMessage
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
        .confirmationDialog("Stop tracking this hike?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Stop", role: .destructive) { Task { await controller.stop() } }
        }
        .confirmationDialog("Start a new hike? Your last track will be replaced.", isPresented: $confirmRestart, titleVisibility: .visible) {
            Button("Start new hike") { controller.start() }
        }
    }

    // MARK: - Header: stopwatch + sun

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                caption("TIME")
                Stopwatch(hike: controller.hike)
            }
            Spacer()
            sunColumn("RISE", controller.hike?.sun.sunrise, polar: controller.hike?.sun.kind)
            sunColumn("SET", controller.hike?.sun.sunset, polar: controller.hike?.sun.kind)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .pixelPanel()
    }

    private func sunColumn(_ title: String, _ date: Date?, polar: SunTimes.Kind?) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            HStack(spacing: 4) {
                PixelImage(image: SunSprite.image(rising: title == "RISE"))
                caption(title)
            }
            Text(sunText(date, polar))
                .font(.pixel(16))
                .foregroundStyle(Palette.sun.color)
        }
        .accessibilityElement(children: .combine)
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
                    hike: hike,
                    trueHeading: controller.heading.magneticHeading.map { Bearing.normalized($0 + hike.declination) },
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
                    .pixelPanel(Palette.ink, border: Palette.paper)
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
                .pixelPanel(Palette.ink, border: Palette.paper)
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
                .foregroundStyle(Palette.paper.color)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .pixelPanel(Palette.redDark, border: Palette.ink)
            }
            .buttonStyle(.plain)
            .padding(.top, 10)
            .padding(.horizontal, 56)
        default:
            EmptyView()
        }
    }

    private var placeholder: some View {
        VStack(spacing: 12) {
            Text("NO MAP YET")
                .font(.pixel(20))
            Text("Press START at the trailhead.\nWayfinder takes one GPS fix and\nstarts tracking your steps.\nThe map downloads meanwhile.")
                .font(.pixel(12))
                .multilineTextAlignment(.center)
            if !controller.pedometerAvailable {
                Text("Step counting isn't available on this device.")
                    .font(.pixel(11))
                    .foregroundStyle(Palette.redDark.color)
            }
        }
        .foregroundStyle(Palette.ink.color)
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .pixelPanel(Palette.paper)
    }

    // MARK: - Footer: compass, stats, start/stop

    private var footer: some View {
        HStack(alignment: .center, spacing: 12) {
            CompassView(heading: controller.heading.magneticHeading)
            VStack(alignment: .leading, spacing: 8) {
                stat("DIST", distanceText)
                stat("STEPS", (controller.hike?.steps ?? 0).formatted())
                actionButton
            }
        }
        .padding(10)
        .pixelPanel()
    }

    private var distanceText: String {
        let miles = (controller.hike?.distanceWalked ?? 0) / 1_609.344
        return String(format: "%.2f MI", miles)
    }

    @ViewBuilder
    private var actionButton: some View {
        switch controller.phase {
        case .idle:
            Button("START") { controller.start() }
                .buttonStyle(PixelButtonStyle(fill: Palette.green))
        case .stopped:
            Button("START") { confirmRestart = true }
                .buttonStyle(PixelButtonStyle(fill: Palette.green))
        case .starting:
            Button("CANCEL") { controller.cancelStart() }
                .buttonStyle(PixelButtonStyle(fill: Palette.panel))
        case .tracking:
            Button("STOP") { confirmStop = true }
                .buttonStyle(PixelButtonStyle(fill: Palette.red))
        }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            caption(title)
            Spacer()
            Text(value)
                .font(.pixel(18))
                .foregroundStyle(Palette.paper.color)
        }
        .accessibilityElement(children: .combine)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.pixel(11))
            .foregroundStyle(Palette.paperDark.color)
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

/// 9×9 sun on a horizon, with an up or down arrow.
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
            "..SSSSS..",
            ".SSSSSSS.",
            "HHHHHHHHH",
        ] : [
            "..SSSSS..",
            ".SSSSSSS.",
            "HHHHHHHHH",
            ".........",
            "...AAA...",
            "....A....",
        ]
        var canvas = PixelCanvas(width: 9, height: rows.count)
        for (y, row) in rows.enumerated() {
            for (x, ch) in row.enumerated() {
                switch ch {
                case "S": canvas[x, y] = Palette.sun
                case "H": canvas[x, y] = Palette.paperDark
                case "A": canvas[x, y] = Palette.paper
                default: break
                }
            }
        }
        return canvas.makeImage()
    }
}
