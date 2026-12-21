import AVFoundation
import SwiftUI

/// Where the camera bubble sits on the slide, as pure geometry. The audience's slide and the presenter's
/// preview both use it, so the preview shows exactly what the audience sees.
enum CameraPlacement {
    /// The bubble's width as a share of the slide's width.
    static let sizes = 0.1...0.5
    static let presets: [(label: String, size: Double)] = [("Small", 0.14), ("Medium", 0.2), ("Large", 0.3), ("Extra large", 0.42)]
    /// Gap to the slide's edge in a corner, and how close to a corner a drag snaps, as shares of the slide's width.
    static let margin = 0.025, snap = 0.05

    static func clamp(_ size: Double) -> Double { min(max(size, sizes.lowerBound), sizes.upperBound) }

    /// The bubble's frame. `spot` is its centre (0...1 across and down) once dragged; nil means in the corner.
    static func frame(in slide: CGSize, size: Double, corner: CameraModel.Corner, spot: CGPoint?) -> CGRect {
        let d = min(slide.width * clamp(size), slide.height * 0.9)
        let inset = min(slide.width * margin, (slide.height - d) / 2)
        var x = corner.isLeft ? inset : slide.width - inset - d
        var y = corner.isTop ? inset : slide.height - inset - d
        if let spot {
            x = min(max(spot.x * slide.width - d / 2, 0), slide.width - d)
            y = min(max(spot.y * slide.height - d / 2, 0), slide.height - d)
        }
        return CGRect(x: x, y: y, width: d, height: d)
    }

    /// The corner a bubble centred here snaps to, if it's close to one.
    static func corner(near center: CGPoint, in slide: CGSize, size: Double) -> CameraModel.Corner? {
        CameraModel.Corner.allCases.first {
            let f = frame(in: slide, size: size, corner: $0, spot: nil)
            return hypot(f.midX - center.x, f.midY - center.y) < slide.width * snap
        }
    }

    /// The resize handle sits on the rim, on the side facing the middle of the slide.
    static func handle(of frame: CGRect, in slide: CGSize) -> CGPoint {
        let side = inward(frame, in: slide), r = frame.width / 2 * 0.7071
        return CGPoint(x: frame.midX + side.x * r, y: frame.midY + side.y * r)
    }

    /// The size after pulling the handle. In a corner the bubble grows from that corner, elsewhere from its centre.
    static func size(start: CGRect, drag: CGSize, in slide: CGSize, anchored: Bool) -> Double {
        let side = inward(start, in: slide)
        let pull = (drag.width * side.x + drag.height * side.y) / 2
        return clamp((start.width + pull / (anchored ? 0.8536 : 0.3536)) / max(slide.width, 1))
    }

    private static func inward(_ frame: CGRect, in slide: CGSize) -> CGPoint {
        CGPoint(x: frame.midX < slide.width / 2 ? 1 : -1, y: frame.midY < slide.height / 2 ? 1 : -1)
    }
}

/// The round camera picture itself.
struct CameraFace: View {
    let session: AVCaptureSession
    let diameter: CGFloat

    var body: some View {
        CameraPreview(session: session)
            .frame(width: diameter, height: diameter)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(.white, lineWidth: max(1.5, diameter * 0.02)))
            .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
    }
}

/// The audience's camera bubble on the presenter's slide, where it can be moved and resized. While a
/// pointer tool is on it only shows, so drawing and pointing work across it.
struct CameraBubbleOnPreview: View {
    @EnvironmentObject private var model: PresenterModel
    @ObservedObject private var camera = CameraModel.shared

    var body: some View {
        if camera.enabled {
            CameraBubbleEditor(camera: camera, editable: model.tool == .none) { model.laserPoint = nil }
        }
    }
}

struct CameraBubbleEditor: View {
    @ObservedObject var camera: CameraModel
    var editable = true
    /// Called when a drag starts, so the audience's arrow doesn't stay behind.
    var began: () -> Void = {}
    @State private var start: CGRect?
    private static let space = "camera-slide"

    var body: some View {
        GeometryReader { geo in
            let slide = geo.size
            let frame = CameraPlacement.frame(in: slide, size: camera.size, corner: camera.corner, spot: camera.spot)
            ZStack(alignment: .topLeading) {
                Color.clear.allowsHitTesting(false)
                CameraFace(session: camera.session, diameter: frame.width)
                    .overlay {
                        Circle().fill(.clear).contentShape(Circle())
                            .gesture(move(frame, slide))
                            .onContinuousHover { phase in
                                if case .active = phase { NSCursor.openHand.set() } else { NSCursor.arrow.set() }
                            }
                            .contextMenu { CameraBubbleMenu(camera: camera) }
                            .help("Your camera, as the audience sees it. Drag to move, pull the handle to resize, right-click for corners and sizes.")
                            .accessibilityLabel("Your camera on the slide")
                    }
                    .position(x: frame.midX, y: frame.midY)
                if editable {
                    let handle = CameraPlacement.handle(of: frame, in: slide)
                    Circle().fill(Theme.accent)
                        .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                        .frame(width: 14, height: 14)
                        .padding(6).contentShape(Circle())
                        .gesture(resize(frame, slide))
                        .help("Drag to resize your camera")
                        .accessibilityLabel("Resize your camera")
                        .position(handle)
                }
            }
            .coordinateSpace(name: Self.space)
        }
        .allowsHitTesting(editable)
    }

    private func move(_ frame: CGRect, _ slide: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.space))
            .onChanged { drag in
                let from = begin(frame)
                camera.move(to: CGPoint(x: from.midX + drag.translation.width, y: from.midY + drag.translation.height), in: slide)
            }
            .onEnded { _ in start = nil }
    }

    private func resize(_ frame: CGRect, _ slide: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.space))
            .onChanged { drag in
                camera.size = CameraPlacement.size(start: begin(frame), drag: drag.translation, in: slide, anchored: camera.spot == nil)
            }
            .onEnded { _ in start = nil }
    }

    private func begin(_ frame: CGRect) -> CGRect {
        if let start { return start }
        start = frame
        began()
        return frame
    }
}

/// Corner, size and on/off for the audience's camera bubble: the self view's menu and the bubble's right-click menu.
struct CameraBubbleMenu: View {
    @ObservedObject var camera: CameraModel

    var body: some View {
        Toggle("Show my camera to the audience", isOn: $camera.enabled)
        Picker("Position", selection: $camera.cornerChoice) {
            ForEach(CameraModel.Corner.allCases) { Text($0.label).tag(Optional($0)) }
        }
        .pickerStyle(.inline)
        Picker("Size", selection: $camera.size) {
            ForEach(CameraPlacement.presets, id: \.size) { Text($0.label).tag($0.size) }
        }
        .pickerStyle(.inline)
    }
}
