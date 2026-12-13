import SwiftUI

/// Pan/zoom fog-of-war map, with the compass drawn on the hiker and the
/// "I'm here" correction mode.
struct PixelMapView: View {
    let map: OfflineMap?
    let elevation: ElevationGrid?
    let hike: HikeSession?
    /// Magnetic heading of the phone, for the travel beam; nil without a compass.
    let magneticHeading: Double?
    var onCorrect: (MeterPoint) -> Void

    @State private var center: MeterPoint = .zero
    @State private var metersPerPixel: Double = 6
    @State private var following = true
    @State private var correcting = false
    @State private var dragStartCenter: MeterPoint?
    @State private var zoomStart: Double?

    private static let zoomRange = 1.0...120.0

    var body: some View {
        GeometryReader { geo in
            let viewport = viewport(for: geo.size)
            ZStack(alignment: .topLeading) {
                MapLayer(map: map, elevation: elevation, hike: hike, viewport: viewport).equatable()
                if let hike {
                    compass(hike: hike, viewport: viewport)
                }
                if correcting {
                    crosshair.position(x: geo.size.width / 2, y: geo.size.height / 2)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .clipped()
            .contentShape(Rectangle())
            .gesture(panGesture.simultaneously(with: zoomGesture))
            .overlay(alignment: .topTrailing) { zoomControls }
            .overlay(alignment: .bottom) { bottomControls }
            .overlay(alignment: .topLeading) { scaleLabel(viewport) }
        }
        .background(Palette.ink.color)
    }

    // MARK: - Layers

    private func viewport(for size: CGSize) -> MapViewport {
        let base = following ? (hike?.position ?? .zero) : center
        // Snap the centre to whole art pixels so lines don't shimmer while panning.
        let snapped = MeterPoint(
            x: (base.x / metersPerPixel).rounded() * metersPerPixel,
            y: (base.y / metersPerPixel).rounded() * metersPerPixel
        )
        return MapViewport(
            center: snapped,
            metersPerPixel: metersPerPixel,
            width: Int((size.width / Pixel.size).rounded(.up)),
            height: Int((size.height / Pixel.size).rounded(.up))
        )
    }

    /// The compass sits on the hiker. The needle is a real compass: it points to magnetic
    /// north from wherever the phone faces (−heading), so it turns with the phone. The map is
    /// north-up, so the ring's N marker sits at magnetic north on the map (`declination`
    /// clockwise from up), and the tick and beam show the facing direction on the map.
    private func compass(hike: HikeSession, viewport: MapViewport) -> some View {
        let p = viewport.screenPixel(hike.position)
        let half = Double(CompassSprite.center)
        let travel = hike.isActive ? magneticHeading.map { Bearing.normalized($0 + hike.declination) } : nil
        let needle = magneticHeading.map { -$0 } ?? hike.declination
        return PixelImage(image: CompassSprite.render(needleAngle: needle, northAngle: hike.declination, travelAngle: travel, beam: true))
            .offset(
                x: ((p.x - half).rounded(.down)) * Pixel.size,
                y: ((p.y - half).rounded(.down)) * Pixel.size
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var crosshair: some View {
        ZStack {
            Rectangle().fill(Palette.ink.color).frame(width: Pixel.size * 3, height: Pixel.size * 11)
            Rectangle().fill(Palette.ink.color).frame(width: Pixel.size * 11, height: Pixel.size * 3)
            Rectangle().fill(Palette.paper.color).frame(width: Pixel.size, height: Pixel.size * 9)
            Rectangle().fill(Palette.paper.color).frame(width: Pixel.size * 9, height: Pixel.size)
        }
        .allowsHitTesting(false)
    }

    // MARK: - Controls

    private var zoomControls: some View {
        VStack(spacing: 6) {
            MapButton(label: "+") { zoom(by: 0.5) }
                .accessibilityLabel("Zoom in")
            MapButton(label: "−") { zoom(by: 2) }
                .accessibilityLabel("Zoom out")
            if hike != nil {
                MapButton(label: "◎", active: following) { following = true }
                    .accessibilityLabel("Follow me")
            }
        }
        .padding(8)
    }

    @ViewBuilder
    private var bottomControls: some View {
        if correcting {
            HStack(spacing: 8) {
                Button("CANCEL") { correcting = false }
                    .buttonStyle(PixelButtonStyle(filled: false))
                Button("SET HERE") {
                    onCorrect(center)
                    correcting = false
                    following = true
                }
                .buttonStyle(PixelButtonStyle())
            }
            .padding(10)
        } else {
            HStack(alignment: .bottom) {
                if hike?.isActive == true {
                    Button("I'M HERE") {
                        center = hike?.position ?? .zero
                        following = false
                        correcting = true
                    }
                    .buttonStyle(PixelButtonStyle(filled: false))
                    .fixedSize()
                    .accessibilityHint("Move the map under the crosshair to where you really are, then tap Set Here.")
                }
                Spacer()
                if map != nil || elevation != nil { attribution }
            }
            .padding(8)
        }
    }

    private var attribution: some View {
        VStack(alignment: .trailing, spacing: 1) {
            if map != nil { Text("© OpenStreetMap") }
            if elevation != nil { Text("Terrain: Mapzen") }
        }
        .font(.system(size: 10, weight: .semibold, design: .monospaced))
        .foregroundStyle(Palette.paper.color)
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .background(Palette.ink.color)
    }

    private func scaleLabel(_ vp: MapViewport) -> some View {
        let meters = MapRenderer.gridSpacing(metersPerPixel: vp.metersPerPixel)
        let text = meters >= 1_000 ? "\(String(format: "%g", meters / 1_000)) KM" : "\(Int(meters)) M"
        let barWidth = meters / vp.metersPerPixel * Pixel.size
        return VStack(alignment: .leading, spacing: 3) {
            Text(text).font(.pixel(11))
            Rectangle().frame(width: barWidth, height: Pixel.size)
        }
        .foregroundStyle(Palette.paper.color)
        .padding(6)
        .background(Palette.ink.color)
        .padding(8)
        .allowsHitTesting(false)
        .accessibilityLabel("Scale \(text)")
    }

    // MARK: - Gestures

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                if dragStartCenter == nil {
                    dragStartCenter = following ? (hike?.position ?? .zero) : center
                    following = false
                }
                guard let start = dragStartCenter else { return }
                let scale = metersPerPixel / Pixel.size
                center = MeterPoint(
                    x: start.x - value.translation.width * scale,
                    y: start.y + value.translation.height * scale
                )
            }
            .onEnded { _ in dragStartCenter = nil }
    }

    private var zoomGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if zoomStart == nil { zoomStart = metersPerPixel }
                guard let start = zoomStart else { return }
                metersPerPixel = (start / value.magnification).clamped(to: Self.zoomRange)
            }
            .onEnded { _ in zoomStart = nil }
    }

    private func zoom(by factor: Double) {
        metersPerPixel = (metersPerPixel * factor).clamped(to: Self.zoomRange)
    }
}

/// The rendered bitmap. Equatable so a compass tick (which only redraws the
/// compass sprite) doesn't re-render the whole map.
private struct MapLayer: View, Equatable {
    let map: OfflineMap?
    let elevation: ElevationGrid?
    let hike: HikeSession?
    let viewport: MapViewport

    nonisolated static func == (a: MapLayer, b: MapLayer) -> Bool {
        a.viewport == b.viewport
            && a.map?.downloadedAt == b.map?.downloadedAt
            && a.elevation?.origin == b.elevation?.origin
            && a.elevation?.size == b.elevation?.size
            && a.hike?.id == b.hike?.id
            && a.hike?.points.count == b.hike?.points.count
    }

    var body: some View {
        PixelImage(image: MapRenderer.render(map: map, elevation: elevation, hike: hike, viewport: viewport))
            .allowsHitTesting(false)
    }
}

private struct MapButton: View {
    let label: String
    var active = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.pixel(18))
                .foregroundStyle((active ? Palette.ink : Palette.paper).color)
                .frame(width: 38, height: 38)
                .pixelPanel(active ? Palette.paper : Palette.ink, border: Palette.paper)
        }
        .buttonStyle(.plain)
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
