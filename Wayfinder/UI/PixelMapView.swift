import SwiftUI

/// Pan/zoom map with the track, the hiker, and the "I'm here" correction mode.
struct PixelMapView: View {
    let map: OfflineMap?
    let hike: HikeSession?
    /// True heading for the hiker marker.
    let trueHeading: Double?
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
                MapLayer(map: map, hike: hike, viewport: viewport).equatable()
                if let hike {
                    marker(hike: hike, viewport: viewport)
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
        .clipShape(NotchedRectangle())
        .pixelPanel(Palette.paper)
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

    private func marker(hike: HikeSession, viewport: MapViewport) -> some View {
        let p = viewport.screenPixel(hike.position)
        let half = Double(HikerSprite.size) / 2
        return PixelImage(image: HikerSprite.render(trueHeading: hike.isActive ? trueHeading : nil))
            .offset(
                x: ((p.x - half).rounded()) * Pixel.size,
                y: ((p.y - half).rounded()) * Pixel.size
            )
            .allowsHitTesting(false)
    }

    private var crosshair: some View {
        ZStack {
            Rectangle().fill(Palette.ink.color).frame(width: Pixel.size, height: Pixel.size * 9)
            Rectangle().fill(Palette.ink.color).frame(width: Pixel.size * 9, height: Pixel.size)
            Rectangle().fill(Palette.red.color).frame(width: Pixel.size, height: Pixel.size)
        }
        .allowsHitTesting(false)
    }

    // MARK: - Controls

    private var zoomControls: some View {
        VStack(spacing: 6) {
            MapButton(label: "+") { zoom(by: 0.5) }
            MapButton(label: "−") { zoom(by: 2) }
            if hike != nil {
                MapButton(label: "◎", active: following) {
                    following = true
                }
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
                    .buttonStyle(PixelButtonStyle(fill: Palette.panel))
                Button("SET HERE") {
                    onCorrect(center)
                    correcting = false
                    following = true
                }
                .buttonStyle(PixelButtonStyle(fill: Palette.red))
            }
            .padding(10)
        } else if hike?.isActive == true {
            HStack {
                Button("I'M HERE") {
                    center = hike?.position ?? .zero
                    following = false
                    correcting = true
                }
                .buttonStyle(PixelButtonStyle(fill: Palette.panel))
                .fixedSize()
                .accessibilityHint("Move the map under the crosshair to where you really are, then tap Set Here.")
                Spacer()
                attribution
            }
            .padding(8)
        } else if map != nil {
            HStack { Spacer(); attribution }.padding(8)
        }
    }

    private var attribution: some View {
        Text("© OpenStreetMap contributors")
            .font(.system(size: 9, weight: .semibold, design: .monospaced))
            .foregroundStyle(Palette.ink.color)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(Palette.paper.color.opacity(0.85))
    }

    private func scaleLabel(_ vp: MapViewport) -> some View {
        let spacing = MapRenderer.gridSpacing(metersPerPixel: vp.metersPerPixel)
        let text = spacing >= 1_000 ? "GRID \(String(format: "%g", spacing / 1_000)) KM" : "GRID \(Int(spacing)) M"
        return Text(text)
            .font(.pixel(10))
            .foregroundStyle(Palette.ink.color)
            .padding(8)
            .allowsHitTesting(false)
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

/// The rendered bitmap. Equatable so a compass tick (which only moves the
/// marker) doesn't re-render the whole map.
private struct MapLayer: View, Equatable {
    let map: OfflineMap?
    let hike: HikeSession?
    let viewport: MapViewport

    nonisolated static func == (a: MapLayer, b: MapLayer) -> Bool {
        a.viewport == b.viewport
            && a.map?.downloadedAt == b.map?.downloadedAt
            && a.hike?.id == b.hike?.id
            && a.hike?.points.count == b.hike?.points.count
    }

    var body: some View {
        PixelImage(image: MapRenderer.render(map: map, hike: hike, viewport: viewport))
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
                .foregroundStyle((active ? Palette.paper : Palette.ink).color)
                .frame(width: 36, height: 36)
                .pixelPanel(active ? Palette.red : Palette.paper)
        }
        .buttonStyle(.plain)
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
