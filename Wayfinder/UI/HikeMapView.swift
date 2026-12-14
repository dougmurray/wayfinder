import SwiftUI

/// Pan/zoom relief map, with the compass drawn on the hiker and the "I'm here" correction mode.
struct HikeMapView: View {
    let map: OfflineMap?
    let elevation: ElevationGrid?
    let hike: HikeSession?
    /// Magnetic heading of the phone; nil without a compass.
    let magneticHeading: Double?
    var onCorrect: (MeterPoint) -> Void

    @State private var center: MeterPoint = .zero
    @State private var metersPerPixel: Double = 6
    @State private var following = true
    @State private var correcting = false
    @State private var dragStartCenter: MeterPoint?
    @State private var zoomStart: Double?

    private static let zoomRange = 1.0...120.0
    private var ppp: CGFloat { MapRenderer.pointsPerPixel }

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
        .background(Palette.fog.color)
    }

    // MARK: - Layers

    private func viewport(for size: CGSize) -> MapViewport {
        let base = following ? (hike?.position ?? .zero) : center
        // Snap the centre to whole terrain pixels so the terrain doesn't shimmer while panning.
        let snapped = MeterPoint(
            x: (base.x / metersPerPixel).rounded() * metersPerPixel,
            y: (base.y / metersPerPixel).rounded() * metersPerPixel
        )
        return MapViewport(
            center: snapped,
            metersPerPixel: metersPerPixel,
            width: Int((size.width / ppp).rounded(.up)),
            height: Int((size.height / ppp).rounded(.up))
        )
    }

    /// The compass sits on the hiker; see `CompassAngles.onMap` for what each part points at.
    private func compass(hike: HikeSession, viewport: MapViewport) -> some View {
        let p = viewport.screenPoint(hike.position)
        let angles = CompassAngles.onMap(magneticHeading: magneticHeading, declination: hike.declination, tracking: hike.isActive)
        return CompassDial(angles: angles)
            .fixedSize()
            .position(p)
            .accessibilityHidden(true)
    }

    private var crosshair: some View {
        ZStack {
            Rectangle().fill(Palette.ground.color).frame(width: 4, height: 30)
            Rectangle().fill(Palette.ground.color).frame(width: 30, height: 4)
            Rectangle().fill(Palette.accent.color).frame(width: 2, height: 26)
            Rectangle().fill(Palette.accent.color).frame(width: 26, height: 2)
        }
        .allowsHitTesting(false)
    }

    // MARK: - Controls

    private var zoomControls: some View {
        VStack(spacing: 8) {
            MapButton(symbol: "plus") { zoom(by: 0.5) }
                .accessibilityLabel("Zoom in")
            MapButton(symbol: "minus") { zoom(by: 2) }
                .accessibilityLabel("Zoom out")
            if hike != nil {
                MapButton(symbol: "location.fill", active: following) { following = true }
                    .accessibilityLabel("Follow me")
            }
        }
        .padding(10)
    }

    @ViewBuilder
    private var bottomControls: some View {
        if correcting {
            HStack(spacing: 8) {
                Button("Cancel") { correcting = false }
                    .buttonStyle(HUDButtonStyle(filled: false))
                Button("Set here") {
                    onCorrect(center)
                    correcting = false
                    following = true
                }
                .buttonStyle(HUDButtonStyle())
            }
            .padding(10)
        } else {
            HStack(alignment: .bottom) {
                if hike?.isActive == true {
                    Button("I'm here") {
                        center = hike?.position ?? .zero
                        following = false
                        correcting = true
                    }
                    .buttonStyle(HUDButtonStyle(filled: false))
                    .fixedSize()
                    .accessibilityHint("Move the map under the crosshair to where you really are, then tap Set Here.")
                }
                Spacer()
                if map != nil || elevation != nil { attribution }
            }
            .padding(10)
        }
    }

    private var attribution: some View {
        VStack(alignment: .trailing, spacing: 1) {
            if map != nil { Text("© OpenStreetMap") }
            if elevation != nil { Text("Terrain: Mapzen") }
        }
        .font(.hud(10))
        .foregroundStyle(Palette.textDim.color)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 4).fill(Palette.ground.color.opacity(0.75)))
    }

    private func scaleLabel(_ vp: MapViewport) -> some View {
        let meters = MapRenderer.gridSpacing(metersPerPixel: vp.metersPerPixel)
        let text = meters >= 1_000 ? "\(String(format: "%g", meters / 1_000)) km" : "\(Int(meters)) m"
        let barWidth = meters / vp.metersPerPixel * ppp
        return MapChip {
            VStack(alignment: .leading, spacing: 4) {
                Text(text)
                Rectangle().fill(Palette.text.color).frame(width: barWidth, height: 1.5)
            }
        }
        .padding(10)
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
                let scale = metersPerPixel / ppp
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

/// The rendered map: terrain bitmap plus the vector line layer. Equatable so a compass tick
/// (which only redraws the compass) doesn't re-render the map.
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
        let size = CGSize(width: CGFloat(viewport.width) * MapRenderer.pointsPerPixel,
                          height: CGFloat(viewport.height) * MapRenderer.pointsPerPixel)
        let lines = map.map { MapRenderer.lines(map: $0, viewport: viewport) }
        ZStack(alignment: .topLeading) {
            if let terrain = MapRenderer.terrain(map: map, elevation: elevation, hike: hike, viewport: viewport) {
                Image(decorative: terrain, scale: 1)
                    .resizable()
                    .interpolation(.medium)
                    .frame(width: size.width, height: size.height)
            }
            Canvas { ctx, _ in
                MapRenderer.drawOverlay(&ctx, lines: lines, hike: hike, viewport: viewport)
            }
            .frame(width: size.width, height: size.height)
        }
        .allowsHitTesting(false)
    }
}

private struct MapButton: View {
    let symbol: String
    var active = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle((active ? Palette.ground : Palette.text).color)
                .frame(width: 40, height: 40)
                .background(Circle().fill(active ? Palette.accentDeep.color : Palette.ground.color.opacity(0.85)))
                .overlay(Circle().strokeBorder(active ? .clear : Palette.rule.color, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
