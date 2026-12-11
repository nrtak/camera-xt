import AVFoundation
import SwiftUI
import UIKit
import ImageIO

struct CameraPreview: UIViewRepresentable {
    let engine: CaptureSessionManager
    var onFocus: (CGPoint, Bool) -> Void
    var fillView = false
    var aspectRatio: PhotoAspectRatio = .full
    var alignsImageLeading = false
    var alignsImageTrailing = false
    var allowsFocus = true
    var secondary = false
    var showsFocusFeedback = true
    var focusState = "Auto focus"
    var exposureOnly = false
    var showsGrid = false
    var guideImage: UIImage?
    var onImageFrame: ((CGRect) -> Void)?
    var controlStripHeight: CGFloat = 0
    var topControlStripHeight: CGFloat = 0
    var focusExclusionRects: [CGRect] = []

    final class PreviewView: UIView {
        let previewLayer = AVCaptureVideoPreviewLayer()
        var alignsImageLeading = false
        var alignsImageTrailing = false
        var aspectRatio: PhotoAspectRatio = .full
        private let imageMask = CAShapeLayer()
        override init(frame: CGRect) {
            super.init(frame: frame)
            layer.addSublayer(previewLayer)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        let grid = CAShapeLayer()
        let guide = UIImageView()
        private var gridFrame = CGRect.null
        private(set) var visibleImageFrame = CGRect.zero
        weak var focusMarker: UILabel?
        private var markerBounds = CGRect.null
        var imageFrameChanged: ((CGRect) -> Void)?
        var orientationChanged: ((AVCaptureVideoOrientation) -> Void)?
        private var lastOrientation: UIInterfaceOrientation = .unknown
        override func layoutSubviews() {
            super.layoutSubviews()
            if markerBounds != bounds {
                clearFocusMarker()
                markerBounds = bounds
            }
            if let orientation = window?.windowScene?.interfaceOrientation,
               orientation != .unknown, orientation != lastOrientation {
                clearFocusMarker()
                lastOrientation = orientation
                orientationChanged?(CameraOrientation.capture(orientation))
            }
            updateOverlays()
        }
        // A visual marker belongs to the old preview geometry, not the camera lock.
        func clearFocusMarker() {
            focusMarker?.removeFromSuperview()
            focusMarker = nil
        }
        private func publishImageFrame(_ frame: CGRect) {
            let valid = PreviewGeometry.isValid(frame) ? frame : .zero
            guard visibleImageFrame != valid else { return }
            visibleImageFrame = valid
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.imageFrameChanged?(self.visibleImageFrame)
            }
        }
        func updateOverlays() {
            // Fit the selected composition, rather than cropping an already-small
            // full-frame preview. This lets 16:9 use the tall display honestly.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let localBounds = CGRect(origin: .zero, size: bounds.size)
            previewLayer.setAffineTransform(.identity)
            if previewLayer.bounds != localBounds { previewLayer.bounds = localBounds }
            let fitted = previewLayer.layerRectConverted(fromMetadataOutputRect: CGRect(x: 0, y: 0, width: 1, height: 1))
            let crop = aspectRatio.cropRect(in: fitted)
            var displayed = PreviewGeometry.fittedFrame(size: crop.size, bounds: bounds)
            guard PreviewGeometry.isValid(crop), PreviewGeometry.isValid(displayed) else {
                previewLayer.isHidden = true
                CATransaction.commit()
                grid.path = nil; guide.frame = .zero; gridFrame = .null
                clearFocusMarker(); publishImageFrame(.zero)
                return
            }
            previewLayer.isHidden = false
            if aspectRatio == .full {
                let offset = alignsImageLeading ? PreviewGeometry.leadingOffset(image: displayed, bounds: bounds) :
                    alignsImageTrailing ? PreviewGeometry.trailingOffset(image: displayed, bounds: bounds) : 0
                displayed = displayed.offsetBy(dx: offset, dy: 0)
            }
            let scale = displayed.width / crop.width
            previewLayer.position = CGPoint(x: displayed.minX + (localBounds.midX - crop.minX) * scale,
                                            y: displayed.minY + (localBounds.midY - crop.minY) * scale)
            previewLayer.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
            if aspectRatio == .full { previewLayer.mask = nil }
            else {
                imageMask.frame = localBounds
                imageMask.path = UIBezierPath(rect: crop).cgPath
                previewLayer.mask = imageMask
            }
            CATransaction.commit()
            if grid.superlayer == nil { layer.addSublayer(grid) }
            if guide.superview == nil { guide.isUserInteractionEnabled = false; guide.contentMode = .scaleAspectFit; addSubview(guide) }
            let frame = previewLayer.convert(crop, to: layer)
            guard PreviewGeometry.isValid(frame) else {
                clearFocusMarker()
                grid.path = nil; guide.frame = .zero; gridFrame = .null
                publishImageFrame(.zero)
                return
            }
            publishImageFrame(frame.intersection(bounds))
            guard gridFrame != frame else { return }
            clearFocusMarker()
            gridFrame = frame
            guide.frame = frame
            guide.clipsToBounds = true
            guide.contentMode = .scaleAspectFill
            let path = UIBezierPath()
            for fraction in [CGFloat(1.0 / 3), CGFloat(2.0 / 3)] {
                let x = frame.minX + frame.width * fraction, y = frame.minY + frame.height * fraction
                path.move(to: CGPoint(x: x, y: frame.minY)); path.addLine(to: CGPoint(x: x, y: frame.maxY))
                path.move(to: CGPoint(x: frame.minX, y: y)); path.addLine(to: CGPoint(x: frame.maxX, y: y))
            }
            grid.path = path.cgPath; grid.strokeColor = UIColor.white.withAlphaComponent(0.3).cgColor
            grid.lineWidth = 0.5
        }
    }
    final class Coordinator: NSObject {
        let engine: CaptureSessionManager
        var allowsFocus = true
        var showsFocusFeedback = true
        var onFocus: (CGPoint, Bool) -> Void
        var exposureOnly = false
        var controlStripHeight: CGFloat = 0
        var topControlStripHeight: CGFloat = 0
        var focusExclusionRects: [CGRect] = []
        weak var marker: UILabel?
        init(engine: CaptureSessionManager, onFocus: @escaping (CGPoint, Bool) -> Void) { self.engine = engine; self.onFocus = onFocus }
        @objc func tap(_ gesture: UITapGestureRecognizer) { focus(gesture, locked: false) }
        @objc func hold(_ gesture: UILongPressGestureRecognizer) {
            if gesture.state == .began { focus(gesture, locked: true) }
        }
        @discardableResult
        func requestFocus(at devicePoint: CGPoint, locked: Bool) -> Bool {
            guard allowsFocus, (0...1).contains(devicePoint.x), (0...1).contains(devicePoint.y) else { return false }
            onFocus(devicePoint, locked)
            return true
        }
        private func focus(_ gesture: UIGestureRecognizer, locked: Bool) {
            guard allowsFocus, let view = gesture.view as? PreviewView else { return }
            let point = gesture.location(in: view)
            // Overlay controls own this strip, including gaps and disabled buttons.
            guard PreviewGeometry.acceptsFocus(at: point, bounds: view.bounds, controlStripHeight: controlStripHeight,
                topControlStripHeight: topControlStripHeight, exclusionRects: focusExclusionRects) else { return }
            let videoRect = view.visibleImageFrame
            guard PreviewGeometry.isValid(videoRect), point.x.isFinite, point.y.isFinite, videoRect.contains(point) else { return }
            let layerPoint = view.previewLayer.convert(point, from: view.layer)
            let devicePoint = view.previewLayer.captureDevicePointConverted(fromLayerPoint: layerPoint)
            guard requestFocus(at: devicePoint, locked: locked) else { return }
            view.clearFocusMarker()
            guard showsFocusFeedback else { return }
            let visibleFrame = videoRect.intersection(view.bounds)
            guard let markerFrame = PreviewGeometry.focusRect(at: point, in: visibleFrame) else { return }
            let marker = UILabel(frame: markerFrame)
            marker.text = exposureOnly ? "EV" : nil
            marker.font = .preferredFont(forTextStyle: .caption2)
            marker.textAlignment = .center; marker.textColor = .white
            marker.backgroundColor = .clear
            marker.isUserInteractionEnabled = false
            marker.layer.borderColor = exposureOnly ? UIColor.white.cgColor : UIColor(CameraAppearance.selection).cgColor
            marker.layer.borderWidth = 1
            view.addSubview(marker); self.marker = marker; view.focusMarker = marker
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak marker] in
                guard let marker, marker.text != "Locked" else { return }
                UIView.animate(withDuration: 0.2) { marker.alpha = 0 } completion: { _ in marker.removeFromSuperview() }
            }

        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(engine: engine, onFocus: onFocus) }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: PreviewView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height,
              width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        // The preview layer has no intrinsic content size. Always use the space
        // offered by SwiftUI; resizeAspect preserves the complete sensor frame.
        return CGSize(width: width, height: height)
    }
    static func dismantleUIView(_ view: PreviewView, coordinator: Coordinator) {
        coordinator.engine.detachPreview(view.previewLayer)
    }
    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView(frame: .zero)
        view.orientationChanged = { [weak engine, weak view] orientation in
            engine?.setInterfaceOrientation(orientation) { view?.updateOverlays() }
        }
        view.clipsToBounds = true
        view.alignsImageLeading = alignsImageLeading
        view.alignsImageTrailing = alignsImageTrailing
        view.aspectRatio = aspectRatio
        view.imageFrameChanged = onImageFrame
        view.previewLayer.videoGravity = fillView ? .resizeAspectFill : .resizeAspect
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:)))
        let hold = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.hold(_:)))
        tap.require(toFail: hold)
        view.addGestureRecognizer(tap); view.addGestureRecognizer(hold)
        engine.attachPreview(view.previewLayer, secondary: secondary)
        return view
    }
    func updateUIView(_ view: PreviewView, context: Context) {
        view.alignsImageLeading = alignsImageLeading
        view.alignsImageTrailing = alignsImageTrailing
        view.aspectRatio = aspectRatio
        let gravity: AVLayerVideoGravity = fillView ? .resizeAspectFill : .resizeAspect
        if view.previewLayer.videoGravity != gravity { view.previewLayer.videoGravity = gravity }
        context.coordinator.onFocus = onFocus
        context.coordinator.allowsFocus = allowsFocus
        view.gestureRecognizers?.forEach { $0.isEnabled = allowsFocus }
        view.imageFrameChanged = onImageFrame
        context.coordinator.showsFocusFeedback = showsFocusFeedback
        context.coordinator.exposureOnly = exposureOnly
        context.coordinator.controlStripHeight = controlStripHeight
        context.coordinator.topControlStripHeight = topControlStripHeight
        context.coordinator.focusExclusionRects = focusExclusionRects
        context.coordinator.marker?.isHidden = !showsFocusFeedback
        if focusState == "Focus locked" { context.coordinator.marker?.text = "Locked" }
        else if focusState == "Auto focus" || focusState == "Fixed focus", context.coordinator.marker?.text == "Locked" { view.clearFocusMarker() }
        if view.guide.image !== guideImage { view.guide.image = guideImage }
        view.grid.isHidden = !showsGrid
        view.updateOverlays()
    }
}

/// Reject transient invalid camera geometry before assigning CALayer/UIView frames.
enum PreviewGeometry {
    static func fittedFrame(size: CGSize, bounds: CGRect) -> CGRect {
        guard isValid(bounds), size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return .zero }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let width = size.width * scale, height = size.height * scale
        return CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
    }

    static func lensControlFrame(image: CGRect, bounds: CGRect, topInset: CGFloat, bottomInset: CGFloat,
                                 height: CGFloat = 44, obscured: CGRect = .zero) -> CGRect {
        let visible = image.intersection(bounds)
        guard isValid(visible), visible.width >= 56 else { return .zero }
        let column = CGRect(x: visible.minX, y: bounds.minY, width: visible.width, height: bounds.height)
        let preferred = controlFrame(image: visible, bounds: column, topInset: topInset, bottomInset: bottomInset, height: height, atTop: false)
        guard isValid(preferred), preferred.height + 0.5 >= height else { return .zero }
        if !preferred.intersects(obscured) { return preferred }
        let alternate = controlFrame(image: visible, bounds: column, topInset: topInset, bottomInset: bottomInset, height: height, atTop: true)
        return isValid(alternate) && alternate.height + 0.5 >= height && !alternate.intersects(obscured) ? alternate : .zero
    }

    /// Position is a fraction of the remaining travel, so it survives rotations and lens swaps.
    static func companionFrame(in area: CGRect, aspect: CGFloat, scale: CGFloat,
                               position: CGPoint, translation: CGSize = .zero) -> CGRect {
        guard isValid(area), aspect.isFinite, aspect > 0, scale.isFinite,
              position.x.isFinite, position.y.isFinite,
              translation.width.isFinite, translation.height.isFinite else { return .zero }
        let width = min(area.width, area.height * aspect, max(96, area.width * min(0.62, max(0.30, scale))))
        let height = width / aspect
        let travelX = max(0, area.width - width), travelY = max(0, area.height - height)
        let x = min(travelX, max(0, position.x * travelX + translation.width))
        let y = min(travelY, max(0, position.y * travelY + translation.height))
        return CGRect(x: area.minX + x, y: area.minY + y, width: width, height: height)
    }

    /// Keep the main camera's rail clear of the inset camera, in either right corner.
    static func avoidingOverlay(rail: CGRect, overlay: CGRect) -> CGRect {
        guard isValid(rail), isValid(overlay), rail.intersects(overlay) else { return rail }
        let above = max(0, min(rail.maxY, overlay.minY - 6) - rail.minY)
        let belowTop = max(rail.minY, overlay.maxY + 6)
        let below = max(0, rail.maxY - belowTop)
        let height = max(above, below)
        guard height >= 44 else { return .zero }
        return CGRect(x: rail.minX, y: above >= below ? rail.minY : belowTop, width: rail.width, height: height)
    }

    /// Favor space for the controls while retaining at least a quarter of the
    /// horizontal letterboxing on each side. Never shift more than 32 points.
    static func leadingOffset(image: CGRect, bounds: CGRect) -> CGFloat {
        guard isValid(image), isValid(bounds), bounds.contains(image) else { return 0 }
        let centerOffset = bounds.midX - image.midX
        let shift = min(32, max(0, bounds.width - image.width) / 4)
        return centerOffset - shift
    }

    static func trailingOffset(image: CGRect, bounds: CGRect) -> CGFloat {
        guard isValid(image), isValid(bounds), bounds.contains(image) else { return 0 }
        let centerOffset = bounds.midX - image.midX
        let shift = min(32, max(0, bounds.width - image.width) / 4)
        return centerOffset + shift
    }

    static func sideRailFrame(bounds: CGRect, topInset: CGFloat, bottomInset: CGFloat, onLeft: Bool = false) -> CGRect {
        guard isValid(bounds), topInset.isFinite, bottomInset.isFinite else { return .zero }
        let top = min(bounds.maxY, bounds.minY + max(0, topInset) + 6)
        let bottom = max(top, bounds.maxY - max(0, bottomInset) - 6)
        let width = min(52, max(0, bounds.width - 12))
        guard bottom > top, width > 0 else { return .zero }
        return CGRect(x: onLeft ? bounds.minX + 6 : bounds.maxX - width - 6, y: top, width: width, height: bottom - top)
    }

    /// Prefer letterbox space, then move onto the image, clear of global controls.
    static func controlFrame(image: CGRect, bounds: CGRect, topInset: CGFloat, bottomInset: CGFloat,
                             height: CGFloat, atTop: Bool) -> CGRect {
        guard isValid(bounds), topInset.isFinite, bottomInset.isFinite, height.isFinite, height > 0 else { return .zero }
        let top = min(bounds.maxY, bounds.minY + max(0, topInset))
        let bottom = max(top, bounds.maxY - max(0, bottomInset))
        guard bottom > top else { return .zero }
        let visible = image.intersection(bounds)
        let frame = isValid(visible) ? visible : bounds
        let controlHeight = min(height, bottom - top)
        let y: CGFloat
        if atTop {
            y = frame.minY - top >= controlHeight + 6 ? top : max(top, frame.minY + 6)
        } else {
            y = bottom - frame.maxY >= controlHeight + 6 ? frame.maxY + 6 : min(bottom, frame.maxY - 6) - controlHeight
        }
        let sideInset = min(6, bounds.width / 4)
        return CGRect(x: bounds.minX + sideInset, y: min(max(top, y), bottom - controlHeight),
                      width: bounds.width - 2 * sideInset, height: controlHeight)
    }

    static func acceptsFocus(at point: CGPoint, bounds: CGRect, controlStripHeight: CGFloat, topControlStripHeight: CGFloat = 0, exclusionRects: [CGRect] = []) -> Bool {
        guard isValid(bounds), point.x.isFinite, point.y.isFinite,
              controlStripHeight.isFinite, topControlStripHeight.isFinite, bounds.contains(point) else { return false }
        return point.y >= bounds.minY + max(0, topControlStripHeight) && point.y < bounds.maxY - max(0, controlStripHeight) &&
            !exclusionRects.contains(where: { $0.contains(point) })
    }

    static func panelRect(image: CGRect, bounds: CGRect, preferredHeight: CGFloat, sidePanel: Bool = false) -> CGRect {
        guard isValid(bounds) else { return .zero }
        let intersection = image.intersection(bounds)
        let visible = isValid(intersection) ? intersection : bounds
        let inset = visible.insetBy(dx: min(10, visible.width / 4), dy: min(10, visible.height / 4))
        let height = min(inset.height, max(0, preferredHeight))
        let sideWidth = min(340, inset.width * 0.48)
        // Leave room for Back, title, Help and Close; Square must not create a tiny side panel.
        let useSidePanel = sidePanel && sideWidth >= 320
        let width = useSidePanel ? sideWidth : inset.width
        return CGRect(x: useSidePanel ? inset.maxX - width : inset.minX, y: inset.maxY - height, width: width, height: height)
    }

    static func focusRect(at point: CGPoint, in frame: CGRect) -> CGRect? {
        guard isValid(frame), point.x.isFinite, point.y.isFinite, frame.contains(point) else { return nil }
        let width = min(64, frame.width), height = min(64, frame.height)
        return CGRect(x: min(max(frame.minX, point.x - width / 2), frame.maxX - width),
                      y: min(max(frame.minY, point.y - height / 2), frame.maxY - height),
                      width: width, height: height)
    }

    static func isValid(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite && !rect.isEmpty &&
        rect.origin.x.isFinite && rect.origin.y.isFinite && rect.width.isFinite && rect.height.isFinite &&
        rect.width > 0 && rect.height > 0
    }

    static func editorFits(bounds: CGRect, topInset: CGFloat, bottomInset: CGFloat, height: CGFloat) -> Bool {
        let available = controlFrame(image: .zero, bounds: bounds, topInset: topInset,
                                     bottomInset: bottomInset, height: height, atTop: true)
        return isValid(available) && available.height + 0.5 >= height && available.width >= 220
    }

    static func editorFits(frame: CGRect, height: CGFloat) -> Bool {
        isValid(frame) && height.isFinite && height > 0 && frame.height + 0.5 >= height && frame.width >= 220
    }
}

enum CameraChromePolicy {
    static func headerNeedsSecondRow(width: CGFloat, photo: Bool, panorama: Bool, smoothingWidth: CGFloat = 56) -> Bool {
        guard width.isFinite, width > 0, smoothingWidth.isFinite, smoothingWidth >= 44 else { return true }
        let center: CGFloat = photo ? 160 : 200
        let flash: CGFloat = photo && !panorama ? 44 : 0
        let framing: CGFloat = photo ? (panorama ? 60 : 52) : 0
        // Two spacers keep the center group balanced; fixed buttons retain 44-point targets.
        let gaps: CGFloat = photo && !panorama ? 36 : photo ? 30 : 24
        let required = 24 + center + flash + framing + smoothingWidth + 44 + gaps
        return width < required
    }

    static func pinsEssentials(height: CGFloat, count: Int) -> Bool {
        guard height.isFinite, count > 0 else { return false }
        let pinnedHeight = CGFloat(count) * 44 + CGFloat(count - 1) * 4
        return height >= pinnedHeight + 68
    }

    static func showsMessage(collapsed: Bool, brief: Bool, busy: Bool, pending: Bool) -> Bool {
        !collapsed || !brief || busy || pending
    }

    static func collapsed(after translation: CGSize, current: Bool, canCollapse: Bool) -> Bool {
        guard translation.width.isFinite, translation.height.isFinite,
              abs(translation.height) >= 28, abs(translation.height) > abs(translation.width) * 1.3 else { return current }
        return translation.height > 0 ? (canCollapse ? true : current) : false
    }
}

/// Logarithmic spacing gives the same gesture distance to 1–2× and 2–4×.
enum ZoomDialScale {
    static func clamped(_ value: Double, minimum: Double, maximum: Double) -> Double {
        guard minimum.isFinite, maximum.isFinite, minimum > 0, maximum >= minimum else { return 1 }
        guard value.isFinite else { return minimum }
        return min(maximum, max(minimum, value))
    }

    static func value(start: Double, translation: Double, pointsPerOctave: Double,
                      minimum: Double, maximum: Double) -> Double {
        let base = clamped(start, minimum: minimum, maximum: maximum)
        guard translation.isFinite, pointsPerOctave.isFinite, pointsPerOctave > 0,
              minimum.isFinite, maximum.isFinite, minimum > 0, maximum >= minimum else { return base }
        // Clamp in log space before exponentiation, including very long drags.
        let exponent = min(log2(maximum), max(log2(minimum), log2(base) - translation / pointsPerOctave))
        return clamped(pow(2, exponent), minimum: minimum, maximum: maximum)
    }
}

enum CameraOrientation {
    static func capture(_ orientation: UIInterfaceOrientation) -> AVCaptureVideoOrientation {
        switch orientation {
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        case .portraitUpsideDown: return .portraitUpsideDown
        default: return .portrait
        }
    }

    static func vision(_ orientation: AVCaptureVideoOrientation) -> CGImagePropertyOrientation {
        switch orientation {
        case .landscapeRight: return .up
        case .landscapeLeft: return .down
        case .portraitUpsideDown: return .left
        default: return .right
        }
    }

    static func sensorPoint(x: CGFloat, y: CGFloat, orientation: AVCaptureVideoOrientation) -> CGPoint {
        switch orientation {
        case .landscapeRight: return CGPoint(x: x, y: 1 - y)
        case .landscapeLeft: return CGPoint(x: 1 - x, y: y)
        case .portraitUpsideDown: return CGPoint(x: y, y: x)
        default: return CGPoint(x: 1 - y, y: 1 - x)
        }
    }
}
