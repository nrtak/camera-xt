import SwiftUI
import AVFoundation
import PhotosUI
import CoreImage
import ImageIO
import Darwin

enum CameraAppearance {
    static let selection = Color(red: 0.51, green: 0.92, blue: 0.62)
    static let controlIcon = Font.body.weight(.medium)
    static let transition = Animation.easeInOut(duration: 0.2)
}

/// An exclusive hold explains a control without also firing its tap action.
private struct CameraControlHintStyle: PrimitiveButtonStyle {
    let message: String
    let show: (String) -> Void
    let hide: () -> Void
    var holdAction = "Explain control"
    func makeBody(configuration: Configuration) -> some View {
        HintBody(configuration: configuration, message: message, show: show, hide: hide, holdAction: holdAction)
    }
    private struct HintBody: View {
        @Environment(\.isEnabled) private var enabled
        let configuration: PrimitiveButtonStyleConfiguration
        let message: String
        let show: (String) -> Void
        let hide: () -> Void
        let holdAction: String
        var body: some View {
            configuration.label
                .contentShape(Rectangle())
                .gesture(LongPressGesture(minimumDuration: 0.45, maximumDistance: 12)
                    .exclusively(before: TapGesture())
                    .onEnded { value in
                        guard enabled else { return }
                        switch value {
                        case .first: show(message)
                        case .second: hide(); configuration.trigger()
                        }
                    })
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { if enabled { hide(); configuration.trigger() } }
                .accessibilityAction(named: Text(holdAction)) { if enabled { show(message) } }
        }
    }
}

struct CameraView: View {
    init() { CameraLaunchPreferences.prepareOnce() }
    @StateObject private var model = CameraViewModel()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var textSize
    @AppStorage("camera.quickAccess") private var quickAccess = false
    @AppStorage("camera.showQuickControls") private var showQuickControls = true
    @AppStorage("camera.adaptiveLayout") private var adaptiveLayout = true
    @AppStorage("camera.sceneHints") private var sceneHints = true
    @AppStorage("camera.rememberSetup") private var rememberSetup = true
    @AppStorage("camera.toolbarItems") private var toolbarItems = ToolbarItemChoice.initial
    @AppStorage("camera.pin1") private var pin1 = "Exposure"
    @AppStorage("camera.pin2") private var pin2 = "Timer"
    @AppStorage("camera.pin3") private var pin3 = "Shot styles"
    @AppStorage("camera.captureDetails") private var showCaptureDetails = false
    @AppStorage("pixda.dualTipDismissed") private var dualTipDismissed = false
    @AppStorage("pixda.floatingTipDismissed") private var floatingTipDismissed = false
    @State private var showSupport = false
    @State private var showLibrary = false
    @State private var confirmDiscard = false
    @AppStorage("camera.showsGrid") private var showsGrid = true
    @AppStorage("camera.horizon") private var showHorizon = false
    @AppStorage("camera.dimControls") private var dimControls = true
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @State private var controlsDimmed = false
    @State private var lastInteraction = 0
    @State private var lastSelectionTime = -Double.infinity
    @State private var toolPath: [CameraToolPage] = []
    @State private var showsCaptureInfo = false
    @State private var showsZoom = false
    @State private var zoomDismissTask: Task<Void, Never>?
    @GestureState private var pinching = false
    @State private var pinch = CameraPinch()
    @AppStorage("camera.dualLayout") private var dualLayout = 0
    @AppStorage("camera.dualCorner") private var dualCorner = 1
    @AppStorage("camera.dualPositionX") private var companionX = -1.0
    @AppStorage("camera.dualPositionY") private var companionY = -1.0
    @AppStorage("camera.dualScale") private var companionScale = 0.38
    @State private var expandedCompanion = false
    @AppStorage("camera.showHelp") private var showHelp = false
    @State private var showsRecent = false
    @State private var confirmDuplicateSave = false
    @State private var captureControlsHeight: CGFloat = 160
    @State private var controlsCollapsed = false
    @State private var controlHint: String?
    @State private var controlHintDismissTask: Task<Void, Never>?
    @State private var viewport = CGSize.zero
    @State private var dismissedSceneAdvice: String?
    @State private var dismissedStatus: String?
    @State private var dismissedModeAdvice: String?
    @State private var measuredHeaderHeight: CGFloat = 52
    @State private var captureStatusHeight: CGFloat = 44
    @State private var brightnessEditorHeight: CGFloat = 112
    @State private var brightnessTarget: Int?
    @State private var brightnessDismissTask: Task<Void, Never>?
    @State private var localImageFrame = CGRect.zero
    private var imageFrame: CGRect { localImageFrame.offsetBy(dx: 0, dy: previewTopInset) }
    @State private var dualImageFrames = [CGRect.zero, CGRect.zero]
    @State private var selectedDualIndex = 0
    @State private var visibleTransition: String?
    private var transitionLabel: String? {
        if let mode = model.preparingMode { return "Preparing \(mode.rawValue)…" }
        return model.configuring ? "Preparing camera…" : nil
    }
    private var panelOpen: Bool { showsCaptureInfo || showsRecent || model.reviewingBurst }
    private var enlargedDualIndex: Int? {
        get { (0...1).contains(dualLayout) ? dualLayout : nil }
        nonmutating set { dualLayout = newValue ?? -1 }
    }
    private var hasAdjustments: Bool {
        model.photoAspect != .full || model.panoramaSelected || model.captureStyle != "Auto" || model.timerSeconds > 0 || model.burstEnabled ||
        model.depthActive || model.camera.eyeFocusEnabled || model.exposurePointOnly ||
        model.camera.focusLocked || model.camera.analysisMode != "Off" || model.controls != CameraControls() ||
        abs(model.exposureBias) > 0.05 || model.dualBrightness.contains { abs($0) > 0.05 }
    }

    private let ink = Color.white
    private var overlayColor: Color { .black.opacity(reduceTransparency ? 1 : contrast == .increased ? 0.85 : 0.72) }
    private var menuBackground: Color { .black.opacity(reduceTransparency ? 1 : 0.96) }
    private var portraitDeck: Bool { viewport.width > 0 && viewport.height >= viewport.width && !textSize.isAccessibilitySize }
    private var separateControlBands: Bool { portraitDeck || textSize.isAccessibilitySize }
    private var largeDualIndex: Int? {
        enlargedDualIndex.map { expandedCompanion ? 1 - $0 : $0 }
    }
    private var companionPosition: CGPoint {
        CGPoint(x: companionX >= 0 ? companionX : (dualCorner % 2 == 0 ? 0 : 1),
                y: companionY >= 0 ? companionY : (dualCorner < 2 ? 0 : 1))
    }

    private func companionArea(in bounds: CGRect) -> CGRect {
        guard let index = largeDualIndex else { return .zero }
        let image = dualImageFrames[index]
        let frame = PreviewGeometry.isValid(image) ? PreviewGeometry.fittedFrame(size: image.size, bounds: bounds) : bounds
        let top = max(frame.minY + 6, dualTopInset - previewTopInset)
        let bottom = min(frame.maxY - 6, bounds.maxY - overlaidFooterHeight) - (chromeVisible ? 50 : 0)
        return CGRect(x: frame.minX + 6, y: top, width: max(0, frame.width - 12), height: max(0, bottom - top))
    }

    private func companionPlacement(in bounds: CGRect) -> FloatingLensPlacement {
        let image = dualImageFrames[1 - (largeDualIndex ?? 0)]
        let aspect = PreviewGeometry.isValid(image) ? image.width / image.height : (bounds.height >= bounds.width ? 0.75 : 4.0 / 3.0)
        return FloatingLensPlacement(area: companionArea(in: bounds), aspect: aspect,
                                     scale: CGFloat(companionScale), position: companionPosition)
    }

    private func pinCompanion(_ corner: Int) {
        guard model.countdown == 0 else { return }
        withAnimation(controlAnimation) {
            dualCorner = corner
            companionX = -1
            companionY = -1
        }
        selectionFeedback()
    }

    private func savePlacement(_ placement: FloatingLensPlacement, after motion: FloatingLensPlacement.Motion) {
        guard model.canConfigure, PreviewGeometry.isValid(placement.frame) else { return }
        if showFloatingTip { floatingTipDismissed = true }
        lastInteraction &+= 1
        if placement.scale != CGFloat(companionScale) { companionScale = Double(placement.scale) }
        if let corner = placement.snapCorner(after: motion) {
            pinCompanion(corner)
            return
        }
        let old = companionPosition
        if abs(placement.position.x - old.x) > 0.000001 || abs(placement.position.y - old.y) > 0.000001 {
            companionX = Double(placement.position.x)
            companionY = Double(placement.position.y)
        }
    }

    private var headerHeight: CGFloat { controlsCollapsed ? 0 : measuredHeaderHeight }
    private var quickPanelVisible: Bool {
        showsCaptureInfo && toolPath.isEmpty && !showsRecent && !model.reviewingBurst && !textSize.isAccessibilitySize
    }
    private var showsQuickToolbar: Bool {
        portraitDeck && quickPanelVisible && viewport.height > toolPanelHeight + headerHeight + 20
    }
    private var keepControlsOpen: Bool { voiceOver || switchControl }
    private var chromeVisible: Bool { !panelOpen && !controlsCollapsed }
    private var canCollapseControls: Bool { !panelOpen && model.countdown == 0 && !(model.panoramaRunning && model.panoramaMethod == .stitch) }
    private var panoramaStatusVisible: Bool {
        model.mode == .photo && model.panoramaSelected && (!controlsCollapsed || model.panoramaRunning)
    }
    private var visibleModeAdvice: String? {
        model.mode == .photo && model.modeAdvice != dismissedModeAdvice ? model.modeAdvice : nil
    }

    private var visibleSceneAdvice: String? {
        sceneHints && model.sceneAdvice != dismissedSceneAdvice ? model.sceneAdvice : nil
    }

    private var visibleStatusMessage: String? {
        guard let message = model.message ?? visibleModeAdvice,
              message != dismissedStatus, !panoramaStatusVisible,
              !showPairConfirmation,
              CameraChromePolicy.showsMessage(collapsed: controlsCollapsed, brief: CameraViewModel.isBriefStatus(message), busy: model.busy, pending: model.hasPendingCapture) else { return nil }
        return message
    }
    private var previewTopInset: CGFloat { separateControlBands ? headerHeight : 0 }
    private var previewBottomInset: CGFloat {
        if controlsCollapsed && portraitDeck { return 0 }
        return separateControlBands ? captureControlsHeight + (portraitDeck ? 2 : 8) : 0
    }
    private var overlaidFooterHeight: CGFloat {
        if separateControlBands && !(portraitDeck && controlsCollapsed) { return 0 }
        return captureControlsHeight + 8
    }
    private var statusTop: CGFloat { headerHeight + 8 + (!model.camera.dualEnabled ? inlineBrightnessHeight : 0) }
    private var dualTopInset: CGFloat { max(headerHeight + 8, statusTop + captureStatusHeight + 6) }
    private let selection = CameraAppearance.selection
    private var dialHeight: CGFloat { textSize.isAccessibilitySize ? 176 : 140 }
    private var compactZoomPresentation: Bool {
        if portraitDeck || textSize.isAccessibilitySize { return true }
        return editorNeedsSheet(height: dialHeight, target: model.camera.dualEnabled ? selectedDualIndex : nil)
    }
    private var compactBrightnessPresentation: Bool {
        guard let target = brightnessTarget else { return false }
        return textSize.isAccessibilitySize || editorNeedsSheet(height: brightnessEditorHeight, target: target == -1 ? nil : target)
    }
    private var inlineBrightnessHeight: CGFloat {
        brightnessTarget != nil && !compactBrightnessPresentation ? brightnessEditorHeight + 8 : 0
    }
    private func editorNeedsSheet(height: CGFloat, target: Int?) -> Bool {
        guard viewport.width > 0, viewport.height > 0 else { return false }
        if model.camera.dualEnabled, let index = target {
            let landscape = adaptiveLayout && viewport.width > viewport.height
            let inset = largeDualIndex != nil && largeDualIndex != index
            var size = CGSize(width: viewport.width, height: max(0, viewport.height - previewTopInset - previewBottomInset))
            let bounds = CGRect(origin: .zero, size: size)
            let insetFrame = expandedCompanion ? .zero : companionPlacement(in: bounds).frame
            if enlargedDualIndex == nil {
                if landscape { size.width = (size.width - 4) / 2 }
                else { size.height = (size.height - 4) / 2 }
            } else if inset { size = insetFrame.size }
            let top = !inset && (landscape || index == 0 || enlargedDualIndex != nil) ? dualTopInset - previewTopInset : 8
            let bottom: CGFloat = !inset && (landscape || index == 1 || enlargedDualIndex != nil) ? overlaidFooterHeight : 0
            let required = height + 50 // Per-lens button row and its spacing.
            let frame = PreviewGeometry.lensControlFrame(image: dualImageFrames[index], bounds: CGRect(origin: .zero, size: size),
                topInset: top, bottomInset: bottom, height: required, obscured: !inset && enlargedDualIndex != nil ? insetFrame : .zero)
            return !PreviewGeometry.editorFits(frame: frame, height: required)
        }
        return !PreviewGeometry.editorFits(bounds: CGRect(origin: .zero, size: viewport), topInset: headerHeight + 8,
            bottomInset: captureControlsHeight + 8, height: height)
    }
    private var zoomControlsFrame: CGRect {
        guard !controlsCollapsed, !portraitDeck else { return .zero }
        return PreviewGeometry.controlFrame(image: imageFrame, bounds: CGRect(origin: .zero, size: viewport),
            topInset: headerHeight + 8, bottomInset: captureControlsHeight + 8,
            height: showsZoom && !compactZoomPresentation ? dialHeight : 44, atTop: false)
    }
    private var controlAnimation: Animation? { reduceMotion ? nil : CameraAppearance.transition }

    private var canDim: Bool {
        dimControls && chromeVisible && scenePhase == .active && !keepControlsOpen && contrast != .increased &&
        !reduceTransparency && !textSize.isAccessibilitySize && !showSupport && !showLibrary &&
        model.canConfigure && model.camera.running && !model.camera.previewUnavailable &&
        !model.panoramaSelected && model.countdown == 0 && !showsZoom && brightnessTarget == nil &&
        controlHint == nil && !showDualTip
    }
    private var secondaryOpacity: Double { controlsDimmed && canDim ? 0.65 : 1 }

    private var levelVisible: Bool {
        showHorizon && chromeVisible && scenePhase == .active && !showSupport && !showLibrary &&
        model.camera.running && !model.camera.cooling && !model.camera.previewUnavailable &&
        !model.panoramaSelected && !model.busy && model.countdown == 0
    }

    private func selectionFeedback() {
        guard model.haptics, scenePhase == .active, !model.restoring, !model.camera.recording,
              !model.busy, !model.camera.cooling else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastSelectionTime > 0.12 else { return }
        lastSelectionTime = now
        UISelectionFeedbackGenerator().selectionChanged()
    }
    private var menuShortcutsEnabled: Binding<Bool> {
        Binding(get: { quickAccess && showQuickControls }, set: { enabled in
            quickAccess = enabled; showQuickControls = enabled
        })
    }

    var body: some View {
        GeometryReader { geometry in
            cameraScreen(landscape: adaptiveLayout && geometry.size.width > geometry.size.height)
                .frame(width: geometry.size.width, height: geometry.size.height)
                .onAppear { viewport = geometry.size }
                .onChange(of: geometry.size) { _, size in viewport = size }
        }
    }

    private func cameraPreviewContent(landscape: Bool) -> some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if model.permission == .authorized {
                if model.camera.dualEnabled {
                    GeometryReader { geometry in
                        let bounds = CGRect(origin: .zero, size: geometry.size)
                        let placement = companionPlacement(in: bounds)
                        let split = enlargedDualIndex == nil
                        let width = split && landscape ? max(0, bounds.width - 4) / 2 : bounds.width
                        let height = split && !landscape ? max(0, bounds.height - 4) / 2 : bounds.height
                        ZStack(alignment: .topLeading) {
                            ForEach(0..<2, id: \.self) { index in
                                let inset = !split && largeDualIndex != index
                                let normal = CGRect(x: split && landscape ? CGFloat(index) * (width + 4) : 0,
                                                    y: split && !landscape ? CGFloat(index) * (height + 4) : 0,
                                                    width: width, height: height)
                                let preview = dualViewfinder(zoomText(zoomState(index).value), index: index,
                                    topInset: !inset && (landscape || index == 0 || !split) ? dualTopInset - previewTopInset : 8,
                                    bottomInset: !inset && (landscape || index == 1 || !split) ? overlaidFooterHeight : 0,
                                    obscuredRect: !inset && !expandedCompanion && !split ? placement.frame : .zero)
                                DualLensSurface(content: preview, normalFrame: normal,
                                    placement: inset ? placement : nil, name: dualLensName(index),
                                    showControls: chromeVisible && model.canConfigure, controlOpacity: secondaryOpacity, overlayColor: overlayColor,
                                    commit: savePlacement, swap: { swapCompanion(index) },
                                    expand: { expandCompanion(index) }, cycleSize: { cycleCompanionSize(placement) },
                                    nextCorner: {
                                        pinCompanion((dualCorner + 1) % 4)
                                    })
                                    .opacity(inset && expandedCompanion ? 0 : 1)
                                    .allowsHitTesting(!(inset && expandedCompanion) && model.canConfigure)
                                    .accessibilityHidden((inset && expandedCompanion) || !model.canConfigure)
                                    .zIndex(inset ? 1 : 0)
                            }
                            floatingTip(placement)
                        }
                        .frame(width: bounds.width, height: bounds.height, alignment: .topLeading)
                    }
                    .padding(.top, previewTopInset).padding(.bottom, previewBottomInset)
                    .allowsHitTesting(!panelOpen)
                    .accessibilityHidden(panelOpen)
                } else {
                    GuidedCameraPreview(guides: model.guides, engine: model.engine, onFocus: model.focus, fillView: false, aspectRatio: model.effectivePhotoAspect, allowsFocus: model.canConfigure && !panelOpen, showsFocusFeedback: model.canConfigure && !panelOpen, focusState: model.camera.focusStates.first ?? "Auto focus", exposureOnly: model.exposurePointOnly, showsGrid: showsGrid && (!panelOpen || quickPanelVisible), hidesGuides: panelOpen, onImageFrame: { localImageFrame = $0 }, controlStripHeight: overlaidFooterHeight, topControlStripHeight: (separateControlBands ? 0 : headerHeight) + (brightnessTarget == -1 ? inlineBrightnessHeight : 0), focusExclusionRects: [zoomControlsFrame.offsetBy(dx: 0, dy: -previewTopInset)])
                        .accessibilityLabel("Camera viewfinder")
                        .simultaneousGesture(zoomGesture(nil))
                        .overlay { if levelVisible { HorizonGuide() } }
                        .allowsHitTesting(!panelOpen)
                        .accessibilityHidden(panelOpen)
                        .padding(.top, previewTopInset)
                        .padding(.bottom, previewBottomInset)
                }
            }

            if !panelOpen, model.camera.message != nil, !model.camera.running || model.camera.previewUnavailable {
                cameraNotice.padding(.horizontal, 24).frame(maxWidth: .infinity)
            }
        }
    }

    // Keep permission, help and recovery actions reachable on small screens and at large text sizes.
    private var cameraAccess: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 16) {
                    cameraNotice
                    if model.canUseRecovery {
                        if let message = model.message { Text(message).font(.callout) }
                        saveRecovery
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
        }
        .background(Color.black.ignoresSafeArea())
    }

    private func cameraPresentation(landscape: Bool) -> some View {
        cameraPreviewContent(landscape: landscape)
        .overlay {
            LensTransitionShade(switching: model.switchingLens, largeLens: model.camera.dualEnabled ? largeDualIndex : nil)
        }
        .overlay(alignment: .topLeading) {
            if chromeVisible && !portraitDeck && !model.camera.dualEnabled && PreviewGeometry.isValid(zoomControlsFrame) {
                viewfinderControls
                    .frame(width: zoomControlsFrame.width, height: zoomControlsFrame.height)
                    .offset(x: zoomControlsFrame.minX, y: zoomControlsFrame.minY)
                    .animation(controlAnimation, value: showsZoom)
            }
        }

        .overlay(alignment: .bottom) {
            if (showsCaptureInfo && !textSize.isAccessibilitySize) || model.reviewingBurst || showsRecent {
                GeometryReader { geometry in
                    // The footer is hidden while a panel is open. Use the safe area even in square mode.
                    let bounds = CGRect(origin: .zero, size: geometry.size)
                    let panel = PreviewGeometry.panelRect(image: bounds, bounds: bounds, preferredHeight: toolPanelHeight,
                        sidePanel: landscape && !textSize.isAccessibilitySize && showsCaptureInfo)
                    Color.black.opacity(adjustingLiveImage || quickPanelVisible ? 0 : 0.25).contentShape(Rectangle()).onTapGesture {
                        if !model.reviewingBurst { showsCaptureInfo = false; showsRecent = false }
                    }.accessibilityHidden(true)
                    Group {
                        if showsRecent, let recent = model.recent {
                            RecentCaptureLoader(model: model, close: { showsRecent = false }, browse: browsePhotos).id(recent.date)
                                .background(menuBackground, in: RoundedRectangle(cornerRadius: 12))
                        } else if model.reviewingBurst {
                            BurstReview(model: model)
                                .background(menuBackground, in: RoundedRectangle(cornerRadius: 12))
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        } else { captureInfo }
                    }
                        .frame(width: panel.width, height: panel.height)
                        .clipped()
                        .contentShape(Rectangle())
                        .background { Rectangle().fill(Color.clear).contentShape(Rectangle()).onTapGesture {} }
                        .position(x: panel.midX, y: panel.midY)
                }
            }
        }
        .overlay(alignment: .top) {
            if !panelOpen {
                GeometryReader { geometry in
                    let top = statusTop
                    let bottom = !model.camera.dualEnabled && PreviewGeometry.isValid(zoomControlsFrame)
                        ? min(geometry.size.height - captureControlsHeight - 8, zoomControlsFrame.minY - 8)
                        : geometry.size.height - captureControlsHeight - 8
                    let available = max(0, bottom - top)
                    ScrollView(.vertical) {
                        captureStatus.fixedSize(horizontal: false, vertical: true)
                            .background { GeometryReader { content in
                                Color.clear.preference(key: CaptureStatusHeightKey.self, value: content.size.height)
                            } }
                    }
                    .frame(height: min(available, captureStatusHeight))
                    .padding(.top, top)
                }
            }
        }
        .overlay(alignment: .top) {
            if brightnessTarget == -1 && !panelOpen && !compactBrightnessPresentation {
                brightnessAdjustment(nil).padding(.horizontal, 16).padding(.top, headerHeight + 8)
            }
        }
        .overlay(alignment: .top) {
            if chromeVisible || showsQuickToolbar {
                captureHUD
                    .opacity(secondaryOpacity)
                    .background {
                        if separateControlBands { Color.black.ignoresSafeArea(edges: .top).allowsHitTesting(false) }
                    }
                    .background { GeometryReader { geometry in Color.clear.preference(key: CameraHeaderHeightKey.self, value: geometry.size.height) } }
            }
        }
        .overlay(alignment: .bottom) {
            if !panelOpen {
                captureControls(landscape: landscape)
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(key: CaptureControlsHeightKey.self, value: geometry.size.height)
                        }
                    }
            }
        }
    }

    private func cameraLayoutPreferences(landscape: Bool) -> some View {
        cameraPresentation(landscape: landscape)
        .onPreferenceChange(CaptureControlsHeightKey.self) { height in
            if height.isFinite && height > 0 { captureControlsHeight = height }
        }
        .onPreferenceChange(CameraHeaderHeightKey.self) { height in
            if height.isFinite && height > 0 { measuredHeaderHeight = height }
        }
        .onPreferenceChange(CaptureStatusHeightKey.self) { height in
            if height.isFinite && height >= 0 { captureStatusHeight = height }
        }
    }

    private func cameraCaptureChanges(landscape: Bool) -> some View {
        cameraLayoutPreferences(landscape: landscape)
        .onChange(of: model.camera.dualEnabled) { _, enabled in
            if enabled { dualTipDismissed = true }
            if showsCaptureInfo { toolPath = [] }
            expandedCompanion = false
            selectedDualIndex = enlargedDualIndex ?? 0
            dismissControlHint(); closeZoom(); closeBrightness()
        }
        .onChange(of: model.mode) { _, _ in
            if showsCaptureInfo { toolPath = [] }
            dismissControlHint(); closeBrightness(); closeZoom()
        }
        .onChange(of: model.panoramaSelected) { _, _ in
            if showsCaptureInfo { toolPath = [] }
            dismissControlHint(); closeBrightness(); closeZoom()
        }
        .onChange(of: model.effectivePhotoAspect) { _, _ in
            dismissControlHint(); closeBrightness(); closeZoom()
        }
        .onChange(of: viewport) { _, _ in
            dismissControlHint()
            if pinch.initial != nil { closeZoom() }
        }
        .onChange(of: model.panoramaRunning) { _, running in
            // Stitch needs its separate Finish and Undo actions within reach.
            if running && model.panoramaMethod == .stitch { setControlsCollapsed(false) }
        }
        .onChange(of: model.canConfigure) { _, ready in
            if !ready { closeZoom(); closeBrightness() }
        }
        .onChange(of: model.camera.running) { _, running in
            if !running { closeBrightness(); closeZoom() }
        }
        .onChange(of: model.camera.selectedID) { _, _ in
            closeBrightness(); closeZoom()
        }
    }

    private func cameraLensInteraction(landscape: Bool) -> some View {
        cameraCaptureChanges(landscape: landscape)
        // SwiftUI can cancel a gesture without calling onEnded.
        .onChange(of: pinching) { _, active in
            if !active && pinch.initial != nil { closeZoom() }
        }
        .onChange(of: showsZoom) { _, open in
            if open { closeBrightness() }
        }
        .onChange(of: enlargedDualIndex) { _, index in
            if pinch.initial != nil { closeZoom() }
            expandedCompanion = false
            if let index { selectedDualIndex = index }
            closeBrightness()
        }
        .onAppear { selectedDualIndex = largeDualIndex ?? 0 }
    }

    private func cameraFeedback(landscape: Bool) -> some View {
        cameraLensInteraction(landscape: landscape)
            // Observe completed taps without claiming drags, pinches or focus.
            .simultaneousGesture(SpatialTapGesture().onEnded { _ in
                if canDim { lastInteraction &+= 1 }
            })
            .onChange(of: canDim) { _, _ in lastInteraction &+= 1 }
            .onChange(of: model.switchingLens) { _, switching in
                if switching { selectionFeedback() }
            }
            .onChange(of: largeDualIndex) { old, new in
                if old != nil && new != nil && model.camera.dualEnabled { selectionFeedback() }
            }
            .onChange(of: deckZoom) { old, new in
                guard model.haptics, !old.deviceID.isEmpty, old.deviceID == new.deviceID, old.value != new.value else { return }
                if CameraChromePolicy.crossedStop(from: old.value, to: new.value, stops: availableZoomChoices.map(\.value)) {
                    selectionFeedback()
                }
            }
            .task(id: lastInteraction) {
                withAnimation(controlAnimation) { controlsDimmed = false }
                guard canDim else { return }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard !Task.isCancelled && canDim else { return }
                withAnimation(controlAnimation) { controlsDimmed = true }
            }
    }

    private func cameraInteraction(landscape: Bool) -> some View {
        cameraFeedback(landscape: landscape)
        .onChange(of: model.sceneAdvice) { _, _ in dismissedSceneAdvice = nil }
        .onChange(of: model.message) { _, _ in dismissedStatus = nil }
        .onChange(of: keepControlsOpen) { _, keepOpen in
            guard keepOpen else { return }
            controlHintDismissTask?.cancel()
            zoomDismissTask?.cancel()
            brightnessDismissTask?.cancel()
        }
        .onChange(of: model.modeAdvice) { _, _ in dismissedModeAdvice = nil }
        .task(id: transitionLabel) {
            visibleTransition = nil
            guard let label = transitionLabel else { return }
            do { try await Task.sleep(nanoseconds: 180_000_000) } catch { return }
            guard !Task.isCancelled, transitionLabel == label else { return }
            withAnimation(controlAnimation) { visibleTransition = label }
        }
        .onChange(of: panelOpen) { _, open in
            if open { dismissControlHint(); setControlsCollapsed(false); closeZoom(); closeBrightness() }
        }
    }

    private var adjustmentSheet: some View {
        let choices = availableZoomChoices
        let zoomHeight = dialHeight + (choices.isEmpty ? 0 : 48)
        let height = brightnessTarget != nil ? brightnessEditorHeight : zoomHeight
        return ScrollView {
            if let target = brightnessTarget {
                brightnessAdjustment(target == -1 ? nil : target).padding(16)
            } else {
                VStack(spacing: 4) {
                    zoomDial
                    if !choices.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 4) {
                                zoomChoices(choices, selectedID: selectedZoomID(choices))
                            }
                        }
                        .defaultScrollAnchor(.center)
                        .frame(height: 44)
                    }
                }.padding(16)
            }
        }
        .presentationDetents([.height(height + 32)])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
    }

    private func cameraScreen(landscape: Bool) -> some View {
        ZStack {
            if model.permission == .authorized { cameraInteraction(landscape: landscape) }
            else { cameraAccess }
        }
        .onDisappear { dismissControlHint(); closeZoom(); closeBrightness(); model.setActive(false) }
        .sheet(isPresented: Binding(get: { !panelOpen && ((showsZoom && compactZoomPresentation && pinch.initial == nil) || (brightnessTarget != nil && compactBrightnessPresentation)) }, set: { open in
            if !open { closeZoom(); closeBrightness() }
        })) {
            adjustmentSheet
        }
        .sheet(isPresented: Binding(get: { showsCaptureInfo && textSize.isAccessibilitySize }, set: { open in
            if !open { showsCaptureInfo = false }
        })) {
            captureInfo
                .presentationDetents([.large])
                .foregroundStyle(ink).tint(selection).preferredColorScheme(.dark)
        }
        .foregroundStyle(ink)
        .tint(selection)
        .preferredColorScheme(.dark)
        .task {
            model.setActive(scenePhase == .active)
        }
        .onChange(of: model.permission) { _, permission in
            if permission != .authorized {
                showLibrary = false
                showsRecent = false
                showsCaptureInfo = false
                closeBrightness()
                closeZoom()
            }
        }
        .onChange(of: scenePhase) {
            if $0 != .active { dismissControlHint(); closeBrightness(); closeZoom() }
            if $0 == .background { model.enteredBackground() }
            model.setActive($0 == .active)
        }
        .sheet(isPresented: $showSupport) {
            PixdaHelpSheet(model: model)
        }
        .sheet(isPresented: $showLibrary, onDismiss: { model.setBrowsingPhotos(false) }) {
            LibraryReview()
                .onAppear { model.setBrowsingPhotos(true) }
        }
        .confirmationDialog("This capture may already be saved", isPresented: $confirmDuplicateSave, titleVisibility: .visible) {
            Button("Save another copy") { Task { await model.retrySave(confirmPossibleDuplicate: true) } }
            Button("Cancel", role: .cancel) { }
        } message: { Text("Check the Photos app for this capture first. If it’s already there, cancel and discard the local recovery copy. Saving again may create a duplicate.") }
        .confirmationDialog("Discard the unsaved capture?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard capture", role: .destructive, action: model.discard)
        }
    }

    private func dualViewfinder(_ title: String, index: Int, topInset: CGFloat, bottomInset: CGFloat, obscuredRect: CGRect) -> some View {
        GeometryReader { geometry in
            let visibleImage = dualImageFrames[index]
            let bounds = CGRect(origin: .zero, size: geometry.size)
            let inlineBrightness = brightnessTarget == index && !compactBrightnessPresentation
            let editing = inlineBrightness || (!portraitDeck && showsZoom && selectedDualIndex == index && !compactZoomPresentation)
            let height = 44 + (editing ? (showsZoom ? dialHeight : brightnessEditorHeight) + 6 : 0)
            let isCompanion = largeDualIndex != nil && largeDualIndex != index
            let controls = controlsCollapsed || isCompanion ? CGRect.zero : PreviewGeometry.lensControlFrame(image: visibleImage, bounds: bounds,
                topInset: topInset, bottomInset: bottomInset, height: height, obscured: obscuredRect)
            CameraPreview(engine: model.engine, onFocus: { point, locked in
                guard !panelOpen, !isCompanion else { return }
                selectDualTarget(index)
                model.focusDual(at: point, index: index, locked: locked)
            }, fillView: false, aspectRatio: model.effectivePhotoAspect, allowsFocus: !isCompanion && !panelOpen && model.canConfigure, secondary: index == 1,
                showsFocusFeedback: !isCompanion && !panelOpen && model.canConfigure && (model.exposurePointOnly || (model.camera.dualFocusSupported.indices.contains(index) && model.camera.dualFocusSupported[index])),
                focusState: model.camera.focusStates.indices.contains(index) ? model.camera.focusStates[index] : "Auto focus",
                exposureOnly: model.exposurePointOnly, showsGrid: showsGrid && (!panelOpen || quickPanelVisible),
                onImageFrame: { dualImageFrames[index] = $0 }, controlStripHeight: bottomInset,
                topControlStripHeight: topInset, focusExclusionRects: [controls, obscuredRect])
                .background(.black)
                .simultaneousGesture(zoomGesture(index))
                .overlay {
                    if levelVisible && (largeDualIndex ?? selectedDualIndex) == index { HorizonGuide() }
                }
                .overlay(alignment: .topLeading) {
                    if chromeVisible && enlargedDualIndex == nil && selectedDualIndex == index && PreviewGeometry.isValid(visibleImage) {
                        Rectangle().strokeBorder(selection.opacity(0.8), lineWidth: 1)
                            .frame(width: visibleImage.width, height: visibleImage.height)
                            .offset(x: visibleImage.minX, y: visibleImage.minY)
                            .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if chromeVisible && model.countdown == 0 && PreviewGeometry.isValid(controls) {
                        VStack(spacing: 6) {
                            dualLensControls(title, index: index, compact: controls.width < 280)
                                .opacity(secondaryOpacity)
                            if inlineBrightness { brightnessAdjustment(index).transition(.opacity) }
                            if !portraitDeck && showsZoom && selectedDualIndex == index && !compactZoomPresentation { zoomDial.transition(.opacity) }
                        }
                        .frame(width: controls.width, height: controls.height, alignment: .top)
                        .offset(x: controls.minX, y: controls.minY)
                        .animation(controlAnimation, value: editing)
                        .contentShape(Rectangle()).onTapGesture {}
                        .buttonStyle(.plain).disabled(!model.canConfigure)
                    }
                }
                .accessibilityLabel("\(dualLensName(index)), \(title) live viewfinder. Tap to adjust \(model.exposurePointOnly ? "brightness" : "focus").")
        }
    }

    private func dualLensName(_ index: Int) -> String {
        let lens = model.camera.lenses.first { $0.id == zoomState(index).deviceID }
        if let name = lens?.name { return name == "Wide" ? "Main" : name }
        return index == 0 ? "Main" : "Ultra Wide"
    }

    private func selectDualTarget(_ index: Int) {
        guard selectedDualIndex != index else { return }
        // An open editor belongs to the lens that opened it.
        closeZoom()
        closeBrightness()
        selectedDualIndex = index
    }

    private func swapCompanion(_ index: Int) {
        guard model.canConfigure else { return }
        if showFloatingTip { floatingTipDismissed = true }
        closeZoom()
        closeBrightness()
        expandedCompanion = false
        enlargedDualIndex = index
        selectedDualIndex = index
    }

    private func expandCompanion(_ index: Int) {
        guard model.canConfigure else { return }
        selectedDualIndex = index
        closeBrightness(); closeZoom()
        expandedCompanion = true
    }

    private func cycleCompanionSize(_ placement: FloatingLensPlacement) {
        guard model.canConfigure, let next = placement.nextPreset else { return }
        if showFloatingTip { floatingTipDismissed = true }
        withAnimation(controlAnimation) { companionScale = Double(next) }
    }

    private func changePairedLayout(_ index: Int) {
        guard model.canConfigure else { return }
        closeBrightness(); closeZoom()
        if expandedCompanion {
            expandedCompanion = false
            selectedDualIndex = enlargedDualIndex ?? 0
        } else {
            selectedDualIndex = index
            enlargedDualIndex = enlargedDualIndex == index ? nil : index
        }
    }

    private func layoutActionTitle(_ index: Int) -> String {
        if expandedCompanion { return "Back to Dual" }
        return enlargedDualIndex == index ? "Show both cameras equally" : "Enlarge " + dualLensName(index)
    }

    private func openLensZoom(_ index: Int) {
        let range = zoomState(index)
        guard model.canConfigure, model.camera.running, range.maximum > range.minimum else { return }
        selectedDualIndex = index
        if !expandedCompanion, enlargedDualIndex != nil { enlargedDualIndex = index }
        closeBrightness(); zoomDismissTask?.cancel(); showsZoom = true
    }

    private func lensChip(_ title: String, index: Int) -> some View {
        return HStack(spacing: 4) {
            if selectedDualIndex == index { Circle().fill(selection).frame(width: 6, height: 6) }
            Text(dualLensName(index) + " · " + title).lineLimit(1).minimumScaleFactor(0.7)
            Image(systemName: "chevron.down").font(.caption2)
        }
        .font(.caption.weight(.semibold)).padding(.horizontal, 10).frame(minWidth: 44, minHeight: 30)
        .foregroundStyle(.white)
        .background(overlayColor, in: Capsule())
        .frame(minHeight: 44).contentShape(Rectangle())
    }

    @ViewBuilder private func dualLensControls(_ title: String, index: Int, compact: Bool) -> some View {
        if compact || (portraitDeck && enlargedDualIndex != nil) {
            HStack {
                Menu {
                    Button("Zoom", systemImage: "plus.magnifyingglass") { openLensZoom(index) }
                        .disabled(zoomState(index).maximum <= zoomState(index).minimum)
                    Button("Brightness", systemImage: "sun.max") { selectedDualIndex = index; openBrightness(index) }
                    if focusIsLocked(index) { Button("Unlock focus", systemImage: "lock.open") { model.unlockFocus(index) } }
                    Button(layoutActionTitle(index), systemImage: "arrow.up.left.and.arrow.down.right") { changePairedLayout(index) }
                } label: { lensChip(title, index: index) }
                    .buttonStyle(.plain).clipShape(Capsule())
                    .accessibilityLabel("\(dualLensName(index)) controls, \(title)")
                Spacer(minLength: 0)
            }
        } else {
            HStack(spacing: 6) {
                Button { openLensZoom(index) } label: { lensChip(title, index: index) }
                    .buttonStyle(hintStyle(dualLensName(index) + " · fine zoom dial"))
                    .accessibilityLabel("\(dualLensName(index)) zoom, \(title)")
                    .disabled(zoomState(index).maximum <= zoomState(index).minimum)
                Spacer(minLength: 0)
                if selectedDualIndex == index {
                    focusLockControl(index)
                    brightnessControl(index)
                    if !expandedCompanion { dualExpandControl(index) }
                }
            }
        }
    }

    private func openTool(_ page: CameraToolPage? = nil) {
        guard model.canConfigure, !model.panoramaRunning else { return }
        dismissControlHint()
        closeBrightness()
        closeZoom()
        toolPath = page.map { [$0] } ?? []
        withAnimation(controlAnimation) {
            showsRecent = false
            showsCaptureInfo = true
        }
    }

    private func setControlsCollapsed(_ collapsed: Bool) {
        guard !collapsed || canCollapseControls else { return }
        dismissControlHint()
        closeBrightness()
        closeZoom()
        withAnimation(controlAnimation) { controlsCollapsed = collapsed }
    }

    private func dismissControlHint() {
        controlHintDismissTask?.cancel()
        controlHint = nil
    }

    private func showControlHint(_ text: String) {
        controlHintDismissTask?.cancel()
        withAnimation(controlAnimation) { controlHint = text }
        guard !keepControlsOpen else { return }
        controlHintDismissTask = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            withAnimation(controlAnimation) { controlHint = nil }
        }
    }

    private func hintStyle(_ text: String) -> CameraControlHintStyle {
        CameraControlHintStyle(message: text, show: showControlHint, hide: dismissControlHint)
    }

    private func focusIsLocked(_ index: Int?) -> Bool {
        let target = index ?? 0
        return model.camera.focusStates.indices.contains(target) && model.camera.focusStates[target] == "Focus locked"
    }

    @ViewBuilder private func focusLockControl(_ index: Int?) -> some View {
        if focusIsLocked(index) {
            Button { model.unlockFocus(index) } label: {
                Image(systemName: "lock.fill").frame(width: 44, height: 44)
                    .foregroundStyle(selection).background(overlayColor, in: Circle())
            }.accessibilityLabel(index.map { dualLensName($0) + " focus locked. Unlock focus" } ?? "Focus locked. Unlock focus")
                .buttonStyle(hintStyle("Focus locked · tap to resume autofocus"))
                .disabled(!model.canConfigure)
        }
    }

    private func brightnessControl(_ index: Int?) -> some View {
        Button {
            if let index { selectedDualIndex = index }
            else if manualExposure {
                openTool(.exposure)
                return
            }
            openBrightness(index)
        } label: {
            Image(systemName: "sun.max").frame(width: 44, height: 44)
                .background(overlayColor, in: Circle())
        }.accessibilityLabel(index.map { dualLensName($0) + " brightness" } ?? "Brightness")
            .buttonStyle(hintStyle(index.map { dualLensName($0) + " · brightness" } ?? "Brightness · adjust exposure"))
            .disabled(!model.canConfigure)
    }

    private func dualExpandControl(_ index: Int) -> some View {
        Button { changePairedLayout(index) } label: {
            Image(systemName: enlargedDualIndex == index ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .frame(width: 44, height: 44).background(overlayColor, in: Circle())
        }.accessibilityLabel(layoutActionTitle(index))
            .buttonStyle(hintStyle(dualLensName(index) + " · switch between enlarged and equal previews"))
            .disabled(!model.canConfigure)
    }

    private func closeBrightness() {
        brightnessDismissTask?.cancel()
        brightnessTarget = nil
    }

    private func openBrightness(_ index: Int?) {
        closeZoom()
        brightnessDismissTask?.cancel()
        brightnessTarget = index ?? -1
    }

    private func brightnessAdjustment(_ index: Int?) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(index.map { dualLensName($0) + " · Brightness" } ?? "Brightness")
                    .font(.caption.weight(.semibold))
                Spacer()
                Button("Done", action: closeBrightness).frame(minWidth: 44, minHeight: 44)
            }
            HStack {
                Image(systemName: "sun.max")
                Slider(value: Binding(get: { index.map { model.dualBrightness[$0] } ?? model.exposureBias }, set: { value in
                    if let index { model.setDualBrightness(value, index: index) } else { model.exposureBias = value }
                }), in: -2...2, step: 0.1, onEditingChanged: { editing in
                    brightnessDismissTask?.cancel()
                    if !editing && !keepControlsOpen {
                        brightnessDismissTask = Task { @MainActor in
                            do { try await Task.sleep(nanoseconds: 4_000_000_000) } catch { return }
                            guard !Task.isCancelled else { return }
                            brightnessTarget = nil
                        }
                    }
                }).accessibilityLabel(index.map { dualLensName($0) + " brightness" } ?? "Brightness")
                Text(String(format: "%+.1f", index.map { model.dualBrightness[$0] } ?? model.exposureBias))
                    .font(.caption.monospacedDigit()).fixedSize(horizontal: true, vertical: false)
            }
        }.padding(.horizontal, 12).padding(.bottom, 8)
            .fixedSize(horizontal: false, vertical: true)
            .background { GeometryReader { content in
                Color.clear.preference(key: BrightnessEditorHeightKey.self, value: content.size.height)
            } }
            .onPreferenceChange(BrightnessEditorHeightKey.self) { height in
                if height.isFinite && height > 0 { brightnessEditorHeight = max(112, height) }
            }
            .background(menuBackground, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle()).onTapGesture {}
            .disabled(!model.canConfigure)
    }

    private var cameraCountSelector: some View {
        let current = model.cameraArrangement
        return HStack(spacing: 0) {
            ForEach([CameraArrangement.single, .dual], id: \.self) { choice in
                Button { model.chooseArrangement(choice) } label: {
                    Image(systemName: choice.symbol)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(current == choice ? selection : .white)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(choice.rawValue + " camera")
                .accessibilityHint(choice == .dual ? "Use Main and Ultra Wide together" : "Use one rear camera")
                .accessibilityAddTraits(current == choice ? .isSelected : [])
                .disabled(!model.supportsArrangement(choice))
            }
        }
        .padding(.horizontal, 2)
        .background {
            Capsule().fill(Color(white: 0.11)).frame(height: 36)
                .overlay(alignment: current == .dual ? .trailing : .leading) {
                    Capsule().fill(selection.opacity(0.18)).frame(width: 44, height: 32)
                        .padding(.horizontal, 2)
                }
                .animation(controlAnimation, value: current)
                .allowsHitTesting(false)
        }
        .buttonStyle(.plain)
        .disabled(!model.canConfigure || !model.camera.running || panelOpen)
    }

    private var selfieControl: some View {
        let destination = model.flipDestination
        return Button { model.chooseArrangement(destination) } label: {
            Image(systemName: "arrow.triangle.2.circlepath.camera").font(CameraAppearance.controlIcon)
                .frame(width: 44, height: 44)
                .foregroundStyle(model.cameraArrangement == .selfie ? selection : .white)
                .background(Color(white: 0.15), in: Circle())
        }.accessibilityLabel(destination == .selfie ? "Switch to Selfie" : "Return to " + destination.rawValue + " rear camera")
            .disabled(!model.canConfigure || !model.camera.running || panelOpen || !model.supportsArrangement(destination))
    }

    private var flashLabel: String {
        model.controls.flash == .off ? "Off" : model.controls.flash == .auto ? "Auto" : "On"
    }

    @ViewBuilder private var headerLeadingControl: some View {
        if model.canUseFlash {
            Button {
                model.controlBinding.flash.wrappedValue = model.controls.flash == .off ? .auto : model.controls.flash == .auto ? .on : .off
            } label: {
                headerValueLabel("Flash", value: flashLabel, icon: model.controls.flash == .off ? "bolt.slash" : "bolt.fill",
                                 caption: model.controls.flash == .auto ? "Auto" : nil)
                    .foregroundStyle(model.controls.flash == .off ? .white : selection)
            }.buttonStyle(hintStyle("Flash · cycle between Off, Auto and On"))
        }
    }

    private var settingsControl: some View {
        Button {
            if quickPanelVisible { withAnimation(controlAnimation) { showsCaptureInfo = false } }
            else { openTool() }
        } label: {
            Image(systemName: "line.3.horizontal").font(CameraAppearance.controlIcon)
                .frame(width: 44, height: 44)
                .foregroundStyle(quickPanelVisible ? selection : .white)
                .background(Color(white: 0.15), in: Circle())
        }.accessibilityLabel(quickPanelVisible ? "Close quick controls" : "Quick controls")
            .buttonStyle(CameraControlHintStyle(message: "Customize toolbar", show: { _ in openTool(.toolbar) }, hide: dismissControlHint, holdAction: "Customize toolbar"))
            .accessibilityHint("Press and hold to customize the toolbar.")
            .accessibilityAction(named: Text("Settings")) { if model.canConfigure { openTool(.preferences) } }
    }

    private var videoQualityControl: some View {
        Button { openTool(.video) } label: {
            Label(model.camera.videoLabel, systemImage: "video")
                .font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(overlayColor, in: Capsule())
        }.frame(maxWidth: 200).accessibilityLabel("Video quality: " + model.camera.videoLabel)
    }

    private var originalAspectLabel: String {
        PhotoAspectRatio.full.label(nativeDimensions: model.camera.nativePhotoDimensions)
    }

    private var photoAspectLabel: String {
        model.effectivePhotoAspect.label(nativeDimensions: model.camera.nativePhotoDimensions)
    }

    private var photoAspectPicker: some View {
        Picker("Photo aspect ratio", selection: Binding(get: { model.effectivePhotoAspect }, set: model.selectPhotoAspect)) {
            Text("\(originalAspectLabel) · Uncropped").tag(PhotoAspectRatio.full)
            Text("Square · 1:1").tag(PhotoAspectRatio.square).disabled(model.depthActive)
            Text("16:9").tag(PhotoAspectRatio.wide).disabled(model.depthActive)
        }
    }

    @ViewBuilder private var headerFramingControl: some View {
        if model.mode == .photo && !model.panoramaSelected {
            Menu {
                photoAspectPicker
                Text(model.depthActive ? "Depth keeps the original camera frame." : "\(originalAspectLabel) keeps the whole camera frame. 1:1 and 16:9 crop the image.")
            } label: {
                Text(photoAspectLabel).font(.caption.weight(.semibold)).monospacedDigit()
                    .frame(minWidth: 52, minHeight: 44).background(overlayColor, in: Capsule())
            }.buttonStyle(.plain).clipShape(Capsule()).accessibilityLabel("Photo aspect ratio")
                .accessibilityValue(photoAspectLabel + (model.effectivePhotoAspect == .full ? ", uncropped" : ", cropped"))
                .disabled(!model.canConfigure)
        } else if model.panoramaSelected && model.mode == .photo {
            Menu {
                Picker("Panorama method", selection: $model.panoramaMethod) {
                    ForEach(PanoramaMethod.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            } label: {
                Text(model.panoramaMethod.rawValue).font(.caption.weight(.semibold))
                    .frame(minWidth: 60, minHeight: 44).background(overlayColor, in: Capsule())
            }.buttonStyle(.plain).clipShape(Capsule()).accessibilityLabel("Panorama method")
                .disabled(!model.canConfigure || model.panoramaRunning)
        }
    }

    private var visibleToolbarItems: [ToolbarItemChoice] {
        let configured = selectedToolbarItems
        let useGrid = (model.camera.dualEnabled || model.mode == .video || model.panoramaSelected)
            && !configured.contains(.grid)
        let useColor = model.mode == .video && !configured.contains(.color)
        return configured.map { item -> ToolbarItemChoice in
            if item == .flash && useGrid { return .grid }
            if item == .timer && useColor { return .color }
            return item
        }.filter { item in
            switch item {
            case .flash: return model.canUseFlash
            case .timer: return model.mode == .photo && !model.panoramaRunning
            case .style: return model.mode == .photo && !model.panoramaSelected
            case .color: return !model.camera.dualEnabled && model.camera.whiteBalanceAvailable
            default: return true
            }
        }
    }

    private var selectedToolbarItems: [ToolbarItemChoice] {
        ToolbarItemChoice.restored(from: toolbarItems)
    }

    private func saveToolbar(_ items: [ToolbarItemChoice]) {
        toolbarItems = items.map(\.rawValue).joined(separator: ",")
    }

    @ViewBuilder private func toolbarControl(_ item: ToolbarItemChoice) -> some View {
        switch item {
        case .flash: headerLeadingControl
        case .format:
            if model.mode == .video { videoQualityControl } else { headerFramingControl }
        case .timer:
            if model.mode == .photo && !model.panoramaRunning { timerControl }
        case .style:
            if model.mode == .photo && !model.panoramaSelected { shotStyleControl }
        case .exposure:
            Button { openTool(.exposure) } label: {
                headerValueLabel("Exposure", value: exposureSummary, icon: "sun.max", caption: exposureValue == "+0.0" ? nil : exposureValue)
            }
        case .color:
            Button { openTool(.color) } label: {
                headerValueLabel("White balance", value: model.controls.automaticWhiteBalance ? "Auto" : "Manual", icon: "paintpalette")
                    .foregroundStyle(model.controls.automaticWhiteBalance ? .white : selection)
            }
        case .grid:
            Button { showsGrid.toggle() } label: {
                headerValueLabel("Composition grid", value: showsGrid ? "On" : "Off", icon: "grid")
                    .foregroundStyle(showsGrid ? selection : .white)
            }
        }
    }

    private var captureHUD: some View {
        let items = visibleToolbarItems
        return HStack(spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    ForEach(items, id: \.self) { item in
                        toolbarControl(item).fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 0)
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(items, id: \.self) { toolbarControl($0) }
                    }
                }
            }.frame(maxWidth: .infinity)
            settingsControl
        }
        .disabled(!model.canConfigure || model.panoramaRunning)
        .padding(.horizontal, 12).padding(.vertical, 5)
        .buttonStyle(.plain).contentShape(Rectangle())
    }

    private var toolbarEditor: some View {
        let selected = selectedToolbarItems
        let order = selected + ToolbarItemChoice.allCases.filter { !selected.contains($0) }
        return CompactToolLayout {
            ForEach(order, id: \.self) { item in
                HStack {
                    Toggle(item.rawValue, isOn: Binding(get: { selected.contains(item) }, set: { show in
                        saveToolbar(show ? selected + [item] : selected.filter { $0 != item })
                    }))
                    if let index = selected.firstIndex(of: item) {
                        ForEach([-1, 1], id: \.self) { offset in
                            let next = index + offset
                            Button {
                                guard selected.indices.contains(next) else { return }
                                var items = selected
                                items.swapAt(index, next)
                                saveToolbar(items)
                            } label: {
                                Image(systemName: offset < 0 ? "arrow.up" : "arrow.down").frame(width: 44, height: 44)
                            }.disabled(!selected.indices.contains(next))
                                .accessibilityLabel("Move " + item.rawValue + (offset < 0 ? " earlier" : " later"))
                        }
                    }
                }.frame(minHeight: 48)
            }
            Button("Restore default toolbar") { toolbarItems = ToolbarItemChoice.initial }
        }
    }

    private var showDualTip: Bool {
        !dualTipDismissed && !showLibrary && !showSupport && chromeVisible && !showsZoom && brightnessTarget == nil &&
        model.permission == .authorized && model.canCapture &&
        model.camera.dualAvailable && model.cameraArrangement == .single && !model.panoramaSelected &&
        model.message == nil && visibleModeAdvice == nil && visibleSceneAdvice == nil &&
        !model.lowStorage && !model.camera.cooling && controlHint == nil && transitionLabel == nil
    }

    private var showFloatingTip: Bool {
        !floatingTipDismissed && model.camera.dualEnabled && largeDualIndex != nil && !expandedCompanion &&
        chromeVisible && model.canCapture && !model.panoramaSelected && !showsZoom && brightnessTarget == nil &&
        !showLibrary && !showSupport && scenePhase == .active && controlHint == nil && model.message == nil &&
        visibleModeAdvice == nil && visibleSceneAdvice == nil && !model.camera.cooling && !model.lowStorage && transitionLabel == nil
    }

    @ViewBuilder private func floatingTip(_ placement: FloatingLensPlacement) -> some View {
        let frame = placement.frame
        let above = frame.minY - placement.area.minY
        let below = placement.area.maxY - frame.maxY
        if showFloatingTip && PreviewGeometry.isValid(frame) {
            let available = max(above, below) - 8
            if available >= 60 {
                ViewThatFits(in: .vertical) {
                    HStack(spacing: 0) {
                        Text(placement.nextPreset == nil
                             ? "Drag the small view to move it. Double-tap to swap."
                             : "Drag the small view to move it. Pinch to resize. Double-tap to swap.")
                            .font(.caption.weight(.medium)).padding(.leading, 12).padding(.vertical, 6)
                        Button { floatingTipDismissed = true } label: {
                            Image(systemName: "xmark").font(.caption.bold()).frame(width: 44, height: 44)
                        }.buttonStyle(.plain).accessibilityLabel("Dismiss Dual tips")
                    }
                    .background(overlayColor, in: RoundedRectangle(cornerRadius: 14))
                    .fixedSize(horizontal: false, vertical: true)
                    .task(id: keepControlsOpen) {
                        guard !keepControlsOpen else { return }
                        do { try await Task.sleep(for: .seconds(8)) } catch { return }
                        if !Task.isCancelled { floatingTipDismissed = true }
                    }
                    Color.clear.allowsHitTesting(false)
                }
                .frame(width: min(340, placement.area.width), height: available, alignment: above > below ? .top : .bottom)
                .position(x: placement.area.midX, y: above > below ? placement.area.minY + available / 2 : placement.area.maxY - available / 2)
            }
        }
    }

    private var captureStatus: some View {
        VStack(spacing: 12) {
            if showDualTip {
                DualCameraTip(dismissed: $dualTipDismissed)
                    .task(id: keepControlsOpen) {
                        guard !keepControlsOpen else { return }
                        do { try await Task.sleep(for: .seconds(7)) } catch { return }
                        if !Task.isCancelled { dualTipDismissed = true }
                    }
            }
            if let controlHint {
                Button(action: dismissControlHint) {
                    Label(controlHint, systemImage: "info.circle")
                        .font(.caption).padding(.horizontal, 12).padding(.vertical, 8).frame(minHeight: 44)
                        .background(overlayColor, in: RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(.plain).accessibilityHint("Dismiss explanation")
            }
            if let label = visibleTransition, transitionLabel != nil, controlHint == nil {
                HStack(spacing: 8) { ProgressView(); Text(label) }
                    .font(.caption.weight(.medium)).padding(8).background(overlayColor, in: Capsule())
                    .accessibilityElement(children: .combine)
                    .allowsHitTesting(false)
            }
            if expandedCompanion && model.camera.dualEnabled && !controlsCollapsed && model.canConfigure {
                Button("Back to Dual", systemImage: "rectangle.on.rectangle") {
                    changePairedLayout(largeDualIndex ?? 0)
                }.font(.caption.weight(.semibold)).padding(.horizontal, 10).frame(minHeight: 44)
                    .background(overlayColor, in: Capsule()).buttonStyle(.plain)
            }
            if chromeVisible {
                if controlHint == nil, brightnessTarget == nil, !showsZoom,
                   !model.lowStorage, !model.camera.cooling, model.canConfigure, !model.panoramaSelected,
                   model.mode == .photo, model.message == nil, visibleModeAdvice == nil, let advice = visibleSceneAdvice {
                    HStack(spacing: 0) {
                        Button { openTool(.shoot) } label: {
                            Label(advice, systemImage: "moon").font(.caption).padding(.leading, 12).frame(minHeight: 44)
                        }.accessibilityHint("Opens shot styles")
                        Button { dismissedSceneAdvice = advice } label: {
                            Image(systemName: "xmark").font(.caption2).frame(width: 44, height: 44)
                        }.accessibilityLabel("Dismiss low-light hint")
                    }.buttonStyle(.plain).background(overlayColor, in: Capsule())
                }
                LiveHistogram(guides: model.guides, overlayColor: overlayColor)
            }
            if model.camera.recording, let started = model.recordingStarted {
                VStack(spacing: 3) {
                    HStack(spacing: 8) {
                        Image(systemName: "record.circle.fill").foregroundStyle(.red)
                        Text(model.busy ? "FINISHING" : "REC").fontWeight(.bold)
                        Text(started, style: .timer).monospacedDigit().fixedSize()
                    }
                    Label(model.camera.audioRecording ? "Sound on" : "No sound", systemImage: model.camera.audioRecording ? "mic.fill" : "mic.slash.fill")
                        .font(.caption)
                }.padding(10).background(Color.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityElement(children: .combine)
            }
            if panoramaStatusVisible {
                VStack(spacing: 4) {
                    if model.panoramaRunning {
                        HStack(spacing: 10) {
                            if model.panoramaDirection == .left { Image(systemName: "arrow.left") }
                            Image(systemName: "iphone").font(.title3)
                            Rectangle().fill(.white.opacity(0.5)).frame(height: 1)
                            Image(systemName: "pano").font(.title3)
                            if model.panoramaDirection == .right { Image(systemName: "arrow.right") }
                        }.padding(.horizontal, 12).frame(maxWidth: 280, minHeight: 44)
                            .background(overlayColor, in: Capsule())
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Sweep " + model.panoramaDirection.rawValue)
                    }
                    Text(model.message ?? model.modeAdvice ?? (model.panoramaRunning ? "Keep level · follow the arrow" : model.panoramaMethod == .sweep ? "Choose a direction, then press the shutter and sweep" : "Choose a direction and take overlapping photos"))
                        .font(.caption).fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(overlayColor, in: RoundedRectangle(cornerRadius: 10))
                    if let reference = model.panoramaReference, model.panoramaRunning {
                        HStack(spacing: 8) {
                            Image(uiImage: reference).resizable().scaledToFit().frame(width: 72, height: 54)
                            Text("Previous photo · overlap at least two-thirds").font(.caption2)
                        }.padding(6).background(overlayColor, in: RoundedRectangle(cornerRadius: 10))
                            .accessibilityElement(children: .combine)
                    }
                    if model.panoramaRunning {
                        if model.panoramaMethod == .stitch && model.panoramaFrames < 3 {
                            Text("At least 3 overlapping photos needed · \(model.panoramaFrames)/3")
                                .font(.caption2).padding(6).background(overlayColor, in: Capsule())
                        }
                        Text(model.panoramaMethod == .stitch ? "\(model.panoramaFrames) photos / 36" : "\(model.panoramaFrames) photos · \(model.panoramaElapsed)s / \(model.panoramaMethod.maximumSeconds)s")
                            .font(.caption.monospacedDigit()).padding(6).background(overlayColor, in: Capsule())
                    }
                }.font(.caption).multilineTextAlignment(.center).frame(maxWidth: 360)
            }
            if model.longExposureRunning {
                Button("Finish sequence early") { model.finishLongExposure() }
                    .font(.callout.weight(.semibold)).padding(10)
                    .background(overlayColor, in: RoundedRectangle(cornerRadius: 8))
            }
            if model.countdown > 0 {
                Text(model.countdown.formatted()).font(.system(size: 56, weight: .bold, design: .rounded))
                    .monospacedDigit().padding(10).background(overlayColor, in: Circle())
                    .accessibilityLabel(model.shutterStatus)
            }
            if model.lowStorage || model.camera.cooling || visibleStatusMessage != nil || model.canUseRecovery {
                VStack(spacing: 6) {
                    if model.lowStorage {
                        Text(model.camera.recording ? "Low storage · recording may stop soon" : "Low storage · free up space for captures")
                            .font(.caption)
                    }
                    if model.camera.cooling { Text("iPhone is warm · processing reduced").font(.caption) }
                    if let message = visibleStatusMessage {
                        HStack(spacing: 4) {
                            Label(model.busy ? model.captureActivity.rawValue : message, systemImage: model.busy ? "hourglass" : model.hasPendingCapture ? "exclamationmark.triangle" : "info.circle")
                                .font(.caption).accessibilityLabel(message)
                            if !model.busy && !model.hasPendingCapture {
                                Button {
                                    if model.message == nil && message == model.modeAdvice { dismissedModeAdvice = message }
                                    else { dismissedStatus = message }
                                } label: {
                                    Image(systemName: "xmark").font(.caption2).frame(width: 44, height: 44)
                                }.buttonStyle(.plain).accessibilityLabel("Dismiss status message")
                            }
                        }
                        if model.busy && showHelp { Text(message).font(.caption) }
                    }
                    if model.canUseRecovery {
                        ViewThatFits(in: .horizontal) {
                            HStack { saveRecovery }
                            VStack { saveRecovery }
                        }.font(.callout)
                    }
                }
                .multilineTextAlignment(.center)
                .padding(10)
                .background(overlayColor, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .padding(.horizontal, 14)
    }

    private var visibleShortcuts: [CameraToolPage] {
        var seen = Set<CameraToolPage>()
        return [pin1, pin2, pin3].compactMap(CameraToolPage.init(rawValue:)).filter { page in
            guard seen.insert(page).inserted else { return false }
            switch page {
            case .shoot: return model.mode == .photo && !model.panoramaSelected
            case .timer, .focus: return model.mode == .photo
            case .color: return !model.camera.dualEnabled && model.camera.whiteBalanceAvailable
            case .manualFocus: return !model.camera.dualEnabled
            case .exposure, .details, .preferences: return true
            default: return false
            }
        }
    }

    private var menuShortcuts: some View {
        VStack(spacing: 0) {
            ForEach(visibleShortcuts, id: \.self) { page in
                settingsLink(page.title, icon: page.icon) { toolPath.append(page) }
            }
        }
    }

    private func zoomState(_ index: Int? = nil) -> CameraZoom {
        let target = index ?? 0
        return model.camera.zooms.indices.contains(target) ? model.camera.zooms[target] : CameraZoom()
    }

    private func zoomText(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2))) + "×"
    }

    private func closeZoom() {
        zoomDismissTask?.cancel()
        pinch.reset()
        showsZoom = false
    }

    private func zoomGesture(_ index: Int?) -> some Gesture {
        MagnificationGesture()
            .updating($pinching) { _, active, _ in active = true }
            .onChanged { scale in
                guard model.canConfigure, model.camera.running, scenePhase == .active, !panelOpen else { return }
                if let index, let large = largeDualIndex, index != large { return }
                let camera = zoomState(index)
                let beginning = pinch.initial == nil
                guard let target = pinch.update(camera: camera, index: index, scale: scale,
                                                now: ProcessInfo.processInfo.systemUptime) else { return }
                if beginning {
                    if let index { selectedDualIndex = index }
                    // A pinch changes the live value without presenting a modal dial.
                    zoomDismissTask?.cancel()
                    closeBrightness()
                    showsZoom = !compactZoomPresentation
                }
                model.engine.setZoom(target, deviceID: camera.deviceID, dualIndex: index)
            }
            .onEnded { scale in
                guard pinch.initial != nil, pinch.index == index else { return }
                defer { pinch.reset() }
                let camera = zoomState(index)
                guard model.canConfigure, model.camera.running, scenePhase == .active, !panelOpen,
                      let target = pinch.update(camera: camera, index: index, scale: scale,
                                                now: ProcessInfo.processInfo.systemUptime, final: true) else {
                    closeZoom()
                    return
                }
                model.engine.setZoom(target, deviceID: camera.deviceID, dualIndex: index)
                if showsZoom { dismissZoomLater() }
            }
    }

    private var zoomDial: some View {
        let index: Int? = model.camera.dualEnabled ? selectedDualIndex : nil
        let zoom = zoomState(index)
        return CameraZoomDial(value: zoom.value, minimum: zoom.minimum, maximum: zoom.maximum,
            stops: [zoom.minimum] + availableZoomChoices.map(\.value) + [zoom.maximum],
            title: index.map(dualLensName) ?? (model.selectedLens?.name ?? "Zoom"),
            background: overlayColor, selection: selection, enabled: model.canConfigure, pinching: pinching,
            changed: { value in
                guard model.canConfigure else { return }
                model.engine.setZoom(value, deviceID: zoom.deviceID, dualIndex: index)
            }, editing: { editing in
                zoomDismissTask?.cancel()
                if !editing { dismissZoomLater() }
            }, close: closeZoom)
            .id(zoom.deviceID).frame(height: dialHeight)
    }

    private func dismissZoomLater() {
        zoomDismissTask?.cancel()
        guard !keepControlsOpen && !compactZoomPresentation else { return }
        zoomDismissTask = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
            showsZoom = false
        }
    }

    private var manualExposure: Bool {
        !model.camera.dualEnabled && !model.controls.automaticExposure && model.camera.customExposureAvailable
    }

    private var exposureValue: String {
        if manualExposure { return "Manual" }
        let bias = model.camera.dualEnabled ? model.dualBrightness[selectedDualIndex] : model.exposureBias
        return String(format: "%+.1f", bias)
    }

    private var exposureSummary: String {
        if manualExposure { return "Manual" }
        let prefix = model.camera.dualEnabled ? dualLensName(selectedDualIndex) + " · " : ""
        return prefix + exposureValue + " EV"
    }

    private var availableZoomChoices: [ZoomShortcut] {
        if !model.camera.dualEnabled, let front = model.selectedLens, front.isFront {
            return ZoomShortcuts.front(front, range: zoomState())
        }
        let lenses = model.camera.dualEnabled ? model.camera.lenses.filter { lens in
            model.camera.zooms.contains { $0.deviceID == lens.id }
        } : model.camera.lenses
        let stops = ZoomShortcuts.make(lenses)
        if model.camera.dualEnabled {
            return stops.filter { stop in model.camera.zooms.contains {
                $0.deviceID == stop.lens.id && stop.value >= $0.minimum && stop.value <= $0.maximum
            } }
        }
        let zoom = zoomState()
        return stops.filter { stop in
            if model.mode != .video && stop.lens.id != zoom.deviceID { return true }
            return stop.value >= zoom.minimum && stop.value <= zoom.maximum
        }
    }

    private var deckZoom: CameraZoom { zoomState(model.camera.dualEnabled ? selectedDualIndex : nil) }

    private var canFineZoom: Bool {
        model.canConfigure && model.camera.running && !model.camera.previewUnavailable && deckZoom.maximum > deckZoom.minimum
    }

    private func openFineZoom() {
        guard canFineZoom else { return }
        closeBrightness()
        zoomDismissTask?.cancel()
        showsZoom = true
    }

    private func selectedZoomID(_ choices: [ZoomShortcut]) -> ZoomShortcut.ID? {
        let zoom = deckZoom
        return choices.first {
            (model.mode == .video || $0.lens.id == zoom.deviceID) && $0.matches(zoom.value)
        }?.id
    }

    @ViewBuilder private func zoomChoices(_ choices: [ZoomShortcut], selectedID: ZoomShortcut.ID?) -> some View {
        ForEach(choices) { choice in
            let selected = choice.id == selectedID
            Button {
                guard model.canConfigure, model.camera.running else { return }
                if selected {
                    if showsZoom { closeZoom() } else { openFineZoom() }
                    return
                }
                if showsZoom { closeZoom() }
                if model.camera.dualEnabled {
                    guard let index = model.camera.zooms.firstIndex(where: { $0.deviceID == choice.lens.id }), index < 2 else { return }
                    if let large = largeDualIndex, large != index { swapCompanion(index) }
                    else { selectDualTarget(index) }
                    model.engine.setZoom(choice.value, deviceID: choice.lens.id, dualIndex: index, animated: !reduceMotion)
                } else { model.selectZoom(choice) }
            } label: {
                Text(zoomText(choice.value))
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                    .dynamicTypeSize(...DynamicTypeSize.xLarge)
                    .frame(minWidth: 38, minHeight: 38)
                    .foregroundStyle(selected ? selection : .white)
                    .background(selected ? selection.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 19, style: .circular))
                    .animation(controlAnimation, value: selected)
                    .padding(3).contentShape(Rectangle())
            }.accessibilityLabel("\(zoomText(choice.value)) zoom")
                .buttonStyle(hintStyle("\(zoomText(choice.value)) · select this perspective"))
                .accessibilityHint(selected ? (showsZoom ? "Closes the zoom dial" : "Opens the zoom dial")
                                   : "Selects this zoom. Tap again for fine adjustment.")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .disabled(!model.canConfigure || !model.camera.running || (selected && !canFineZoom))
        }
    }

    private func fineZoomButton(showValue: Bool) -> some View {
        Button(action: openFineZoom) {
            VStack(spacing: 1) {
                Label("Zoom", systemImage: "plus.magnifyingglass")
                    .font(.caption.weight(.semibold))
                if showValue {
                    Text(zoomText(deckZoom.value)).font(.caption2.monospacedDigit())
                        .foregroundStyle(selection)
                }
            }
            .padding(.horizontal, 6).frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityLabel("Fine zoom").accessibilityValue(zoomText(deckZoom.value))
        .accessibilityHint(canFineZoom ? "Opens the zoom dial" : "Zoom unavailable on this lens")
        .disabled(!canFineZoom)
    }

    private func lensSelector() -> some View {
        let choices = availableZoomChoices
        let selectedID = selectedZoomID(choices)
        return HStack(spacing: 2) {
            if !choices.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { zoomChoices(choices, selectedID: selectedID) }.fixedSize()
                    HStack(spacing: 0) { zoomChoices(choices, selectedID: selectedID) }.fixedSize()
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 2) { zoomChoices(choices, selectedID: selectedID) }
                    }.frame(height: 44)
                }
                Capsule().fill(Color.white.opacity(0.28)).frame(width: 1, height: 20)
            }
            fineZoomButton(showValue: selectedID == nil).fixedSize().layoutPriority(1)
        }
        .buttonStyle(.plain).disabled(!model.canConfigure)
        .background(overlayColor, in: Capsule())
    }

    private var cameraNotice: some View {
        VStack(spacing: 10) {
            Image(systemName: "camera").font(.largeTitle)
            if model.permission == .authorized {
                Text(model.camera.message ?? "Camera unavailable.")
                Button("Retry camera") { model.engine.restartPreview() }.frame(minHeight: 44).disabled(model.busy || model.camera.recording)
            } else {
                Text("Allow camera access to take photos and record video.")
                if model.permission == .notDetermined {
                    Button("Enable camera") { Task { await model.requestCamera() } }.frame(minHeight: 44)
                } else if model.permission == .restricted {
                    Text("Camera access is restricted on this device.")
                } else {
                    Button("Open Settings", action: openSettings).frame(minHeight: 44)
                }
            }
            Button("Privacy & support") { showSupport = true }
                .frame(minHeight: 44)
        }
        .multilineTextAlignment(.center)
        .padding(16)
        .background(menuBackground, in: RoundedRectangle(cornerRadius: 12))
    }

    private var viewfinderControls: some View {
        Group {
            if showsZoom && !compactZoomPresentation { zoomDial.transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .bottom))) }
            else {
                HStack(spacing: 4) {
                    lensSelector()
                    if !model.camera.dualEnabled {
                        focusLockControl(nil)
                        if !visibleToolbarItems.contains(.exposure) { brightnessControl(nil) }
                    }
                }.transition(.opacity)
            }
        }.disabled(panelOpen).foregroundStyle(.white)
            .opacity(secondaryOpacity)
            .padding(.horizontal, 4).contentShape(Rectangle()).onTapGesture {}
    }

    private var controlVisibilityButton: some View {
        Button { setControlsCollapsed(false) } label: {
            Label("Controls", systemImage: "slider.horizontal.3")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 8).frame(minWidth: 44, minHeight: 44)
                .background(overlayColor, in: Capsule()).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel("Show camera controls")
    }

    private var chromeSwipe: some Gesture {
        DragGesture(minimumDistance: 16).onEnded { gesture in
            let delta = gesture.translation
            if !controlsCollapsed && model.canConfigure && !panelOpen && !model.panoramaRunning &&
                CameraChromePolicy.isUpwardSwipe(delta) {
                openTool()
                return
            }
            let collapsed = CameraChromePolicy.collapsed(after: delta, current: controlsCollapsed, canCollapse: canCollapseControls)
            if collapsed != controlsCollapsed { setControlsCollapsed(collapsed) }
        }
    }

    private static let modes = [(title: "Photo", icon: "camera"), (title: "Pano", icon: "pano"), (title: "Video", icon: "video")]
    private var selectedModeIndex: Int { model.mode == .video ? 2 : (model.panoramaSelected ? 1 : 0) }

    @ViewBuilder private var modeAccessory: some View {
        if model.mode == .video {
            Button { openTool(.video) } label: {
                Text(model.camera.videoQuality?.compactLabel ?? "Quality")
                    .font(.caption.weight(.semibold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .frame(width: 92, height: 36).background(Color(white: 0.11), in: Capsule())
                    .frame(height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Video quality").accessibilityValue(model.camera.videoLabel)
            .disabled(!model.canConfigure)
        } else if model.panoramaSelected {
            Button {
                model.panoramaDirection = model.panoramaDirection == .right ? .left : .right
            } label: {
                HStack(spacing: 4) {
                    if model.panoramaDirection == .left { Image(systemName: "arrow.left") }
                    Text(model.panoramaDirection.rawValue)
                    if model.panoramaDirection == .right { Image(systemName: "arrow.right") }
                }
                .font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                .frame(width: 92, height: 36).background(Color(white: 0.11), in: Capsule())
                .frame(height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Sweep direction").accessibilityValue(model.panoramaDirection.rawValue)
            .accessibilityHint("Tap to reverse direction")
            .disabled(model.panoramaRunning || !model.canConfigure)
        } else if model.camera.dualAvailable && model.cameraArrangement != .selfie {
            cameraCountSelector
        }
    }

    private func captureModePicker(landscape: Bool) -> some View {
        HStack(spacing: 4) {
            ForEach(Self.modes.indices, id: \.self) { index in
                let selected = index == selectedModeIndex
                let item = Self.modes[index]
                Button { model.chooseCaptureMode(index) } label: {
                    Group {
                        if landscape || textSize.isAccessibilitySize {
                            Image(systemName: item.icon).font(CameraAppearance.controlIcon)
                        } else {
                            Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                        }
                    }
                    .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(selected ? selection : .white)
                    .overlay(alignment: .bottom) {
                        if selected { Circle().fill(selection).frame(width: 5, height: 5).padding(.bottom, 2) }
                    }
                    .animation(controlAnimation, value: selected)
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel(index == 1 ? "Panorama" : item.title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .disabled(!model.canConfigure)
            }
            modeAccessory.buttonStyle(.plain).dynamicTypeSize(...DynamicTypeSize.xLarge)
        }
        .padding(.horizontal, 4)
        .opacity(secondaryOpacity)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityHint("Swipe up for quick controls or down to hide controls.")
        .accessibilityAction(named: Text("Hide camera controls")) { setControlsCollapsed(true) }
        .simultaneousGesture(chromeSwipe)
    }

    private func browsePhotos() {
        guard model.canConfigure else { return }
        showsRecent = false
        closeZoom()
        closeBrightness()
        showLibrary = true
    }

    private var libraryControl: some View {
        Button {
            if model.recent != nil { showsCaptureInfo = false; showsRecent = true }
            else { browsePhotos() }
        } label: {
            VStack(spacing: 3) {
                ZStack(alignment: .bottomTrailing) {
                    Group {
                        if let thumbnail = model.lastSavedThumbnail {
                            Image(uiImage: thumbnail).resizable().scaledToFill()
                        } else {
                            Image(systemName: "photo.on.rectangle").font(.title3)
                                .foregroundStyle(.white)
                        }
                    }
                    .frame(width: 48, height: 48).clipped()
                    .background(.white.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 9))
                    if model.lastSavedPhotoCount > 1 {
                        Text("\(model.lastSavedPhotoCount)").font(.caption2.bold()).padding(3)
                            .foregroundStyle(.black).background(.white, in: RoundedRectangle(cornerRadius: 8))
                    }
                    if model.lastSavedThumbnail != nil {
                        // Keep the library affordance visible even for a dark thumbnail.
                        Image(systemName: "photo.on.rectangle")
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                            .padding(4).background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 4))
                            .frame(width: 48, height: 48, alignment: .bottomLeading)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .accessibilityLabel(model.recent == nil ? "Browse photos" : "Review last saved capture")
        .buttonStyle(hintStyle(model.recent == nil ? "Choose a photo to view" : "Review your last saved capture"))
        .disabled(!model.canConfigure)
    }

    private var showPairConfirmation: Bool {
        model.camera.dualEnabled && model.message == PhotoSaveStatus.dualSuccess && !model.busy && !model.configuring &&
        model.mode == .photo && !model.panoramaSelected && model.countdown == 0
    }

    private var shutterControl: some View {
        Button { showsCaptureInfo = false; showsRecent = false; model.shutter() } label: {
            VStack(spacing: 4) {
                ZStack {
                    Circle().fill(model.mode == .video ? Color.red : Color.white)
                    Circle().strokeBorder(Color.black.opacity(0.65), lineWidth: 2).padding(5)
                    if model.panoramaRunning && model.panoramaMethod == .sweep { RoundedRectangle(cornerRadius: 4).fill(.black).frame(width: 28, height: 28) }
                    else if model.camera.recording { RoundedRectangle(cornerRadius: 4).fill(.white).frame(width: 28, height: 28) }
                    else if model.countdown > 0 { Image(systemName: "xmark").font(.system(size: 22, weight: .bold)).foregroundStyle(.black) }
                    else if model.panoramaTakingPhoto || (model.busy && !model.panoramaRunning) || model.configuring { ProgressView().tint(.black) }
                }
                .frame(width: portraitDeck ? 72 : 76, height: portraitDeck ? 72 : 76)
                .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
                if !controlsCollapsed && (model.panoramaRunning || (model.mode == .video && (model.camera.recording || model.busy))) {
                    Text(model.panoramaRunning ? (model.panoramaMethod == .sweep ? "Finish" : "Add photo") : model.videoButtonTitle)
                        .font(.caption.weight(.semibold)).lineLimit(1)
                        .accessibilityHidden(model.mode != .video && !model.panoramaRunning)
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            if showPairConfirmation {
                Image(systemName: "checkmark.circle.fill").font(.title2)
                    .symbolRenderingMode(.palette).foregroundStyle(.black, selection)
                    .background(selection, in: Circle())
                    .allowsHitTesting(false).accessibilityHidden(true)
                    .transition(.opacity)
            }
        }
        .animation(controlAnimation, value: showPairConfirmation)
        .accessibilityLabel(shutterLabel)
        .accessibilityValue(showPairConfirmation ? PhotoSaveStatus.dualSuccess : model.shutterStatus)
        .disabled(!model.canShutter)
        .opacity(model.canShutter ? 1 : 0.4)
    }

    private func recordingCapacity(_ minutes: Int) -> some View {
        VStack(spacing: 3) {
            Image(systemName: "internaldrive").font(CameraAppearance.controlIcon)
            Text(minutes == 0 ? "<1 min" : "~\(minutes) min")
                .font(.caption2.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Estimated recording time remaining")
        .accessibilityValue(minutes == 0 ? "Less than one minute" : minutes == 1 ? "About one minute" : "About \(minutes) minutes")
    }

    private var shutterLabel: String {
        if model.countdown > 0 { return "Cancel timer" }
        if model.panoramaRunning { return model.panoramaMethod == .sweep ? "Finish panorama" : "Add panorama photo" }
        if model.mode == .photo { return model.panoramaSelected ? "Start panorama" : (model.camera.dualEnabled ? "Take photos with both cameras" : "Take photo") }
        return model.camera.recording ? "Stop recording" : "Start recording"
    }

    @ViewBuilder private var stitchFinishControl: some View {
        if model.panoramaFrames < PanoramaPolicy.minimumFrames {
            Button("Stop") { model.finishPanorama(automatic: true) }
                .accessibilityLabel("Stop panorama and keep captured photos")
        } else {
            Button("Finish") { model.finishPanorama() }.disabled(!model.canFinishPanorama)
        }
    }

    private func headerValueLabel(_ title: String, value: String, icon: String, caption: String? = nil) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon).font(CameraAppearance.controlIcon)
            if let caption { Text(caption).font(.caption.weight(.semibold)).monospacedDigit().lineLimit(1) }
        }
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore).accessibilityLabel(title).accessibilityValue(value)
    }

    private var timerControl: some View {
        Menu {
            Picker("Timer", selection: $model.timerSeconds) {
                Text("Off").tag(0)
                Text("3 seconds").tag(3)
                Text("10 seconds").tag(10)
            }
        } label: {
            headerValueLabel("Timer", value: model.timerSeconds == 0 ? "Off" : "\(model.timerSeconds)s", icon: "timer",
                caption: model.timerSeconds == 0 ? nil : "\(model.timerSeconds)s")
                .foregroundStyle(model.timerSeconds == 0 ? .white : selection)
        }.disabled(!model.canConfigure)
    }

    private var shotStyleLabel: String {
        if model.captureStyle == "Night" { return "Night" }
        if model.camera.dualEnabled { return model.camera.dualMode.rawValue }
        if model.burstEnabled && model.captureStyle == "Auto" { return "Best Shot" }
        return model.captureStyle
    }

    private var shotStyleControl: some View {
        Button { openTool(.shoot) } label: {
            headerValueLabel("Shot style", value: shotStyleLabel, icon: "camera.filters", caption: shotStyleLabel)
        }.disabled(!model.canConfigure)
    }

    private func captureControls(landscape: Bool) -> some View {
        let layout = landscape && !textSize.isAccessibilitySize ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 2))
        let stitching = model.panoramaRunning && model.panoramaMethod == .stitch
        return layout {
            if controlsCollapsed && textSize.isAccessibilitySize {
                controlVisibilityButton.simultaneousGesture(chromeSwipe)
            }
            if portraitDeck && !controlsCollapsed && !panelOpen { viewfinderControls }
            if !controlsCollapsed { captureModePicker(landscape: landscape) }
            HStack(spacing: 0) {
                if !controlsCollapsed {
                    Group {
                        if stitching {
                            Button { model.undoPanorama() } label: {
                                Label("Undo", systemImage: "arrow.uturn.backward")
                                    .font(.caption.weight(.semibold)).frame(minWidth: 60, minHeight: 48)
                            }.disabled(!model.canUndoPanorama)
                                .accessibilityLabel("Remove last panorama photo")
                        } else { libraryControl.opacity(secondaryOpacity) }
                    }.frame(maxWidth: .infinity)
                }
                shutterControl
                if !controlsCollapsed {
                    Group {
                        if stitching { stitchFinishControl.font(.caption.weight(.semibold)).frame(minWidth: 60, minHeight: 48) }
                        else if model.mode == .video && model.camera.recording {
                            if let minutes = model.remainingVideoMinutes { recordingCapacity(minutes) }
                            else { Color.clear.frame(width: 44, height: 44).accessibilityHidden(true) }
                        } else if model.mode == .video, let minutes = model.remainingVideoMinutes {
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 8) {
                                    recordingCapacity(minutes).fixedSize()
                                    selfieControl
                                }
                                selfieControl
                            }.opacity(secondaryOpacity)
                        } else { selfieControl.opacity(secondaryOpacity) }
                    }.frame(maxWidth: .infinity)
                }
            }
            .frame(minWidth: landscape ? 200 : nil)
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .trailing) {
            if controlsCollapsed && !textSize.isAccessibilitySize { controlVisibilityButton.padding(.trailing, 12).simultaneousGesture(chromeSwipe) }
        }
        .background {
            if !controlsCollapsed {
                if separateControlBands || reduceTransparency {
                    Color.black.ignoresSafeArea(edges: .bottom).allowsHitTesting(false)
                } else {
                    // One continuous scrim covers the footer and home-indicator area.
                    // Its transparent top blends across the image/letterbox boundary.
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black.opacity(0.78), location: 0.28),
                        .init(color: .black.opacity(0.92), location: 0.65),
                        .init(color: .black.opacity(0.96), location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                    .padding(.top, -28).ignoresSafeArea(edges: .bottom).allowsHitTesting(false)
                }
            }
        }
        .contentShape(Rectangle()).onTapGesture {}
    }

    @ViewBuilder private var saveRecovery: some View {
        Button(model.saveNeedsConfirmation ? "Check save status" : model.panoramaRecovery?.saved == true ? "Finish cleanup" : model.panoramaRecovery?.readyToSave == false ? "Finish panorama" : "Retry save") {
            if model.saveNeedsConfirmation { confirmDuplicateSave = true }
            else { Task { await model.retrySave() } }
        }
        if model.canSavePanoramaPhoto {
            Button("Save available photo") { Task { await model.saveAvailablePanoramaPhoto() } }
        }
        Button("iPhone Settings", action: openSettings)
        if model.permission == .authorized {
            Button("Help") { showSupport = true }
        }
        Button("Discard", role: .destructive) { confirmDiscard = true }
    }

    private var adjustingLiveImage: Bool {
        guard showsCaptureInfo, !showsRecent, !model.reviewingBurst, let page = toolPath.last else { return false }
        switch page {
        case .exposure, .color, .manualFocus, .focus, .guides: return true
        default: return false
        }
    }

    private var toolPanelHeight: CGFloat {
        if portraitDeck && quickPanelVisible {
            let rows = (quickItems.count + quickColumns - 1) / quickColumns
            let height = CGFloat(94 + rows * 92)
            let pinned = quickAccess && showQuickControls ? visibleShortcuts.count : 0
            let extra = pinned == 0 ? 0 : CGFloat(44 + pinned * 48)
            return min(viewport.height * 0.78, height + extra)
        }
        if textSize.isAccessibilitySize { return .infinity }
        if showsRecent && model.recent?.isVideo == true { return 400 }
        if portraitDeck && adjustingLiveImage && toolPath.last == .exposure && model.camera.dualEnabled {
            return min(310, viewport.height * 0.56)
        }
        if portraitDeck && adjustingLiveImage {
            return min(390, max(240, viewport.height * 0.46))
        }
        return .infinity
    }

    private var captureInfo: some View {
        VStack(spacing: 0) {
            if portraitDeck {
                Capsule().fill(.white.opacity(0.35)).frame(width: 36, height: 4)
                    .padding(.top, 9).frame(maxWidth: .infinity)
                    .contentShape(Rectangle()).gesture(dismissPanelSwipe).accessibilityHidden(true)
            }
            HStack(spacing: 6) {
                if !toolPath.isEmpty {
                    Button { _ = toolPath.popLast() } label: {
                        panelIcon("chevron.left")
                    }.accessibilityLabel("Back")
                }
                Text(toolPath.last?.title ?? "Quick controls")
                    .font(.title3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if toolPath.isEmpty {
                    Button { toolPath.append(.preferences) } label: {
                        panelIcon("gearshape")
                    }.accessibilityLabel("Settings")
                }
                if toolPath.last == .toolbar {
                    Button("Done") {
                        if toolPath.count > 1 { toolPath.removeLast() }
                        else { showsCaptureInfo = false }
                    }.frame(minWidth: 44, minHeight: 44).foregroundStyle(selection)
                } else {
                    Button { withAnimation(controlAnimation) { showsCaptureInfo = false } } label: {
                        panelIcon("xmark")
                    }.accessibilityLabel("Return to camera")
                }
            }
            .buttonStyle(.plain).padding(.horizontal, 14).padding(.vertical, 5)
            .contentShape(Rectangle())
            .simultaneousGesture(dismissPanelSwipe)
            toolPage(toolPath.last ?? .captureSettings)
                .id(toolPath.last)
        }
        .tint(selection)
        .buttonBorderShape(.capsule)
        .background(Color(white: toolPath.last == .preferences ? 0.035 : 0.085))
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private var dismissPanelSwipe: some Gesture {
        DragGesture(minimumDistance: 20).onEnded { gesture in
            if CameraChromePolicy.collapsed(after: gesture.translation, current: false, canCollapse: true) {
                withAnimation(controlAnimation) { showsCaptureInfo = false }
            }
        }
    }

    private func panelIcon(_ name: String) -> some View {
        Image(systemName: name).font(.body.weight(.medium))
            .frame(width: 36, height: 36)
            .background(.white.opacity(0.09), in: Circle())
            .frame(width: 44, height: 44).contentShape(Rectangle())
    }

    private var dualTargetPicker: some View {
        CameraSegments("Adjust camera", selection: Binding(get: { selectedDualIndex }, set: { index in
            if let large = largeDualIndex, large != index { swapCompanion(index) }
            else { selectedDualIndex = index }
        }), values: [0, 1]) { dualLensName($0) }
            .padding(.vertical, 6)
            .disabled(!model.canConfigure)
    }

    private func settingsLink(_ title: String, icon: String, value: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).frame(width: 24).foregroundStyle(selection)
                if let value {
                    LabeledContent(title, value: value)
                } else {
                    Text(title)
                    Spacer(minLength: 0)
                }
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }
            .font(.callout)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityElement(children: .combine)
    }

    private var dualLayoutPicker: some View {
        Picker("Dual layout", selection: Binding(get: { enlargedDualIndex != nil }, set: { floating in
            expandedCompanion = false
            enlargedDualIndex = floating ? selectedDualIndex : nil
        })) {
            Text("Floating").tag(true)
            Text("Split view").tag(false)
        }
    }

    private var supportsEyeFocusTools: Bool {
        model.mode == .photo && !model.camera.dualEnabled && !model.panoramaSelected &&
            (model.camera.eyeFocusAvailable || model.camera.fallbackLens(for: .eye) != nil)
    }

    private var quickColumns: Int {
        textSize.isAccessibilitySize ? 1 : textSize >= .xxLarge ? 2 : 3
    }

    private var quickItems: [CameraQuickItem] {
        CameraQuickItem.items(video: model.mode == .video, panorama: model.panoramaSelected,
            dual: model.camera.dualEnabled, depth: model.camera.depthAvailable ||
                model.camera.fallbackLens(for: .depth) != nil,
            whiteBalance: model.camera.whiteBalanceAvailable, flash: model.canUseFlash,
            canPair: model.camera.dualAvailable && model.cameraArrangement != .selfie)
    }

    private var quickControls: some View {
        ScrollView {
            VStack(spacing: 14) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8),
                    count: quickColumns), spacing: 8) {
                    ForEach(quickItems, id: \.self) { item in
                        quickControl(item)
                    }
                }.buttonStyle(.plain).disabled(!model.canConfigure)
                if quickAccess && showQuickControls && !visibleShortcuts.isEmpty {
                    CameraSettingsSection("Pinned") { menuShortcuts }.disabled(!model.canConfigure)
                }
            }.padding(.horizontal, 10).padding(.vertical, 8)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func quickLabel(_ item: CameraQuickItem, selected: Bool = false, value: String = "") -> some View {
        let large = textSize.isAccessibilitySize
        let layout = large ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 4))
        let detail = value.isEmpty ? (selected ? "On" : "Off") : value
        return layout {
            Image(systemName: item == .flash && model.controls.flash == .off ? "bolt.slash" : item.icon)
                .font(.title3.weight(.medium))
                .foregroundStyle(selected ? selection : .white)
            VStack(alignment: large ? .leading : .center, spacing: 3) {
                Text(item.rawValue).font(.caption.weight(.semibold))
                    .foregroundStyle(selected ? selection : .white)
                Text(detail).font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.82))
            }
            .multilineTextAlignment(large ? .leading : .center)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, large ? 14 : 4).padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 84, alignment: large ? .leading : .center)
        .background(Color.white.opacity(contrast == .increased ? 0.14 : 0.065),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore).accessibilityLabel(item.rawValue)
        .accessibilityValue(detail)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func quickButton(_ item: CameraQuickItem, selected: Bool = false, value: String = "", action: @escaping () -> Void) -> some View {
        Button(action: action) { quickLabel(item, selected: selected, value: value) }
    }

    @ViewBuilder private func quickControl(_ item: CameraQuickItem) -> some View {
        switch item {
        case .grid:
            quickButton(item, selected: showsGrid) { showsGrid.toggle() }
        case .level:
            quickButton(item, selected: showHorizon) { showHorizon.toggle() }
        case .focus:
            let adjusted = (!model.camera.dualEnabled && (!model.controls.automaticFocus || model.camera.eyeFocusEnabled)) ||
                (model.mode == .photo && model.exposurePointOnly)
            let locked = focusIsLocked(model.camera.dualEnabled ? selectedDualIndex : nil)
            quickButton(item, selected: adjusted || locked, value: locked ? "Locked" : adjusted ? "Adjusted" : "Auto") {
                toolPath.append(model.mode == .video ? .manualFocus : .focus)
            }
        case .exposure:
            quickButton(item, selected: manualExposure || abs(model.camera.dualEnabled ? model.dualBrightness[selectedDualIndex] : model.exposureBias) > 0.05,
                        value: exposureSummary) { toolPath.append(.exposure) }
        case .color:
            quickButton(item, selected: !model.controls.automaticWhiteBalance,
                        value: model.controls.automaticWhiteBalance ? "Auto" : "Manual") { toolPath.append(.color) }
        case .depth:
            quickButton(item, selected: model.depthActive) {
                if model.depthActive { model.engine.setDepthEnabled(false) }
                else { useTool(.depth) }
            }.accessibilityHint("Uses a depth-capable camera and the original photo framing")
        case .longExposure:
            quickButton(item, selected: model.captureStyle == "Long Exposure") { toolPath.append(.longExposure) }
        case .layout:
            Menu {
                ForEach([CameraArrangement.single, .dual], id: \.self) { choice in
                    Button {
                        model.chooseArrangement(choice)
                    } label: {
                        Label(choice.rawValue, systemImage: model.cameraArrangement == choice ? "checkmark" : choice.symbol)
                    }.disabled(!model.supportsArrangement(choice))
                }
                if model.camera.dualEnabled {
                    Divider()
                    dualLayoutPicker
                }
            } label: {
                quickLabel(item, selected: model.camera.dualEnabled, value: model.cameraArrangement.rawValue)
            }
            .disabled(!model.camera.running)
        case .style:
            quickButton(item, selected: model.captureStyle != "Auto" || model.burstEnabled, value: shotStyleLabel) { toolPath.append(.shoot) }
        case .timer:
            quickButton(item, selected: model.timerSeconds > 0, value: model.timerSeconds == 0 ? "Off" : "\(model.timerSeconds) seconds") {
                toolPath.append(.timer)
            }
        case .panorama:
            quickButton(item, value: model.panoramaMethod.rawValue) { toolPath.append(.panorama) }
        case .video:
            quickButton(item, value: model.camera.videoLabel) { toolPath.append(.video) }
        case .framing:
            Menu { photoAspectPicker } label: { quickLabel(item, value: photoAspectLabel) }
        case .flash:
            Menu {
                Picker("Flash", selection: model.controlBinding.flash) {
                    Text("Off").tag(AVCaptureDevice.FlashMode.off)
                    Text("Auto").tag(AVCaptureDevice.FlashMode.auto)
                    Text("On").tag(AVCaptureDevice.FlashMode.on)
                }
            } label: { quickLabel(item, selected: model.controls.flash != .off, value: flashLabel) }
        }
    }

    @ViewBuilder private func toolPage(_ page: CameraToolPage) -> some View {
        Group {
            switch page {
            case .toolbar: toolbarEditor
            case .captureSettings: quickControls
            case .preferences: cameraSettings
            case .panorama:
                CompactToolLayout {
                    Text(model.camera.dualEnabled ? "Two perspectives, one panorama session" : "Choose how to capture").font(.headline)
                    CameraSegments("Panorama method", selection: $model.panoramaMethod,
                                   values: PanoramaMethod.allCases) { $0.rawValue }
                    CameraSegments("Sweep direction", selection: $model.panoramaDirection,
                                   values: PanoramaDirection.allCases) { $0.rawValue }
                    Text(model.panoramaMethod.instructions)
                    Text("Sweep for up to 45 seconds or use Stitch for up to 3 minutes. Both stop at 36 shots. Keep a steady pace and avoid nearby moving subjects to reduce seams.").font(.caption)
                    Text("Pixda saves a JPEG for each lens. If one view can’t be stitched, you’ll get a reference photo for that lens. Accepted shots stay on this iPhone until saved or discarded.").font(.caption)
                    Button("Use panorama") { model.enablePanorama(); showsCaptureInfo = false }
                        .buttonStyle(.borderedProminent).foregroundStyle(.black).disabled(!model.canConfigure || model.mode != .photo)
                }
            case .longExposure:
                CompactToolLayout {
                    Picker("Long exposure style", selection: $model.longExposureStyle) {
                        ForEach(LongExposureStyle.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.menu)
                    Text(model.longExposureStyle.explanation).font(.callout)
                    Picker("Total capture time", selection: $model.longExposureSeconds) {
                        ForEach([15.0, 30, 60, 120, 300], id: \.self) { Text("\(Int($0)) seconds").tag($0) }
                    }.pickerStyle(.menu)
                    LabeledContent("Actual shutter / ISO", value: model.camera.exposureLabel)
                    Text("Total time combines separate stills, not one continuous shutter exposure. Up to 90 frames at 12 MP; heat, memory and storage limits may end the sequence early. The combined JPEG and one reference original are saved; intermediate frames are temporary.").font(.caption)
                    Button("Exposure") { toolPath.append(.exposure) }
                    if model.captureStyle == "Long Exposure" {
                        Button("Turn off long exposure") { useTool(.automatic) }.disabled(!model.canConfigure)
                    }
                    if model.depthActive {
                        Text("Long exposure turns off Depth.").font(.footnote)
                    }
                    Button("Use long exposure") { model.enableLongExposure(); showsCaptureInfo = false }
                        .buttonStyle(.borderedProminent).foregroundStyle(.black)
                        .disabled(!model.canConfigure || model.camera.dualEnabled || model.mode != .photo || model.panoramaSelected)
                }
            case .rescue:
                PhotoRescueView()
            case .privacy: PixdaPrivacyView()
            case .support: PixdaSupportView()
            case .guides:
                CompactToolLayout {
                    CameraSegments("Viewfinder guide", selection: Binding(get: { model.camera.analysisMode },
                        set: { model.engine.setAnalysis($0) }), values: ["Off", "Peaking", "Highlights", "Histogram"]) { $0 }
                        .disabled(!model.canConfigure || model.camera.dualEnabled || model.mode == .video)
                    Text(model.camera.dualEnabled || model.mode == .video ? "Guides need single-camera Photo mode. Switch to Photo and turn off Dual Shot." : "Peaking marks strong edges; highlights mark near-white preview areas. These are approximate guides, not a guarantee of focus or clipping in the saved photo.").font(.footnote)
                    Text("Use one guide at a time. Guides turn off eye focus. If your iPhone gets too warm, both turn off. Guides stay out of saved photos.").font(.footnote)
                }
            case .exposure, .color, .manualFocus:
                CompactToolLayout {
                    if model.camera.dualEnabled && page == .exposure {
                        let index = selectedDualIndex
                        dualTargetPicker
                        let bias = Binding<Float>(get: { model.dualBrightness[index] },
                                                  set: { model.setDualBrightness($0, index: index) })
                        ExposureCompensation(title: dualLensName(index) + " exposure", bias: bias)
                            .disabled(!model.canConfigure)
                    } else if model.camera.dualEnabled {
                        Text("Manual controls use a single camera.")
                        Button("Switch to single Photo") { model.activate(.automatic) }.buttonStyle(.borderedProminent).foregroundStyle(.black)
                    } else {
                        ManualCameraControls(model: model, page: page)
                    }
                }
            default:
                CompactToolLayout { simpleToolPage(page) }
            }
        }
        .navigationTitle(page.title).navigationBarTitleDisplayMode(.inline)
    }

    private var cameraSettings: some View {
        CompactToolLayout {
            CameraSettingsSection("Capture") {
                if model.mode == .video {
                    settingsLink("Video quality", icon: "video", value: model.camera.videoLabel) { toolPath.append(.video) }
                } else if model.panoramaSelected {
                    settingsLink("Panorama", icon: "pano", value: model.panoramaMethod.rawValue) { toolPath.append(.panorama) }
                } else {
                    LabeledContent {
                        photoAspectPicker.labelsHidden().pickerStyle(.menu)
                    } label: { Label("Photo framing", systemImage: "aspectratio") }
                    .frame(minHeight: 48)
                }
                if model.mode == .photo && !model.camera.dualEnabled {
                    settingsLink("Viewfinder guides", icon: "waveform.path", value: model.camera.analysisMode) { toolPath.append(.guides) }
                }
            }.disabled(!model.canConfigure)

            CameraSettingsSection("Layout") {
                if model.camera.dualAvailable && model.mode == .photo {
                    LabeledContent {
                        dualLayoutPicker.labelsHidden().pickerStyle(.menu)
                    } label: { Label("Dual layout", systemImage: "rectangle.on.rectangle") }
                    .frame(minHeight: 48).disabled(!model.canConfigure)
                    if enlargedDualIndex != nil {
                        floatingCornerPicker
                    }
                }
                settingsLink("Customize toolbar", icon: "slider.horizontal.3") { toolPath.append(.toolbar) }
                settingsLink("Pinned controls", icon: "pin") { toolPath.append(.shortcuts) }
                Button {
                    showsCaptureInfo = false
                    setControlsCollapsed(true)
                } label: {
                    Label("Hide camera controls", systemImage: "eye.slash").frame(minHeight: 48)
                }.buttonStyle(.plain).accessibilityHint("Tap Controls beside the shutter to bring them back.")
                    .disabled(model.panoramaRunning && model.panoramaMethod == .stitch)
            }

            CameraSettingsSection("Preferences") {
                preference("Horizon level", icon: "level", isOn: $showHorizon)
                preference("Dim idle controls", icon: "moon.circle", isOn: $dimControls)
                preference("Rotate layout", icon: "rotate.right", isOn: $adaptiveLayout)
                preference("Low-light hints", icon: "moon", isOn: $sceneHints)
                preference("Camera vibrations", icon: "iphone.radiowaves.left.and.right", isOn: $model.haptics)
                preference("Remember controls", icon: "clock.arrow.circlepath", isOn: $rememberSetup)
                preference("Tool explanations", icon: "questionmark.circle", isOn: $showHelp)
                preference("Photo details", icon: "photo", isOn: $showCaptureDetails)
            }
            CameraSettingsSection("Storage") {
                RecentCaptureSettings(model: model)
            }
            CameraSettingsSection("Support") {
                settingsLink("Help & contact", icon: "questionmark.circle") { toolPath.append(.support) }
                settingsLink("Privacy policy", icon: "hand.raised") { toolPath.append(.privacy) }
                settingsLink("About Pixda", icon: "info.circle") { toolPath.append(.details) }
            }
            CameraSettingsSection("Troubleshooting") {
                Button {
                    model.engine.restartPreview()
                    showsCaptureInfo = false
                } label: {
                    Label("Restart camera preview", systemImage: "arrow.clockwise").frame(minHeight: 48)
                }.disabled(!model.canConfigure || model.permission != .authorized)
                if hasAdjustments {
                    Button("Reset camera controls", action: model.resetControls).frame(minHeight: 48)
                        .disabled(!model.canConfigure)
                }
            }
        }
        .labelStyle(.titleAndIcon)
        .font(.callout)
    }

    private var floatingCornerPicker: some View {
        LabeledContent {
            Picker("Floating corner", selection: Binding(get: { companionX >= 0 || companionY >= 0 ? -1 : dualCorner }, set: { corner in
                if (0...3).contains(corner) { pinCompanion(corner) }
            })) {
                if companionX >= 0 || companionY >= 0 { Text("Custom").tag(-1).disabled(true) }
                Text("Top left").tag(0); Text("Top right").tag(1)
                Text("Bottom left").tag(2); Text("Bottom right").tag(3)
            }.labelsHidden().pickerStyle(.menu)
        } label: { Label("Floating corner", systemImage: "arrow.up.right.and.arrow.down.left") }
        .frame(minHeight: 48)
    }

    private func preference(_ name: String, icon: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Label { Text(name) } icon: { Image(systemName: icon).foregroundStyle(selection).frame(width: 24) }
        }.frame(minHeight: 48)
    }

    private func useTool(_ tool: QuickCaptureTool) {
        model.activate(tool)
        showsCaptureInfo = false
    }

    @ViewBuilder private func simpleToolPage(_ page: CameraToolPage) -> some View {
        switch page {
        case .shoot:
            if showHelp && model.camera.dualEnabled {
                Text("Fast takes both views close together. Detail waits for the main photo to finish before taking the ultra-wide photo. Moving subjects may change position between photos.").font(.footnote)
            }
            if model.camera.dualEnabled {
                Toggle("Night", isOn: Binding(get: { model.captureStyle == "Night" }, set: model.setNightEnabled))
                    .disabled(!model.canConfigure)
                if model.captureStyle == "Night" {
                    Text("Hold still. Reference originals are saved too.").font(.footnote)
                    if showHelp { Text("Three sequential pairs, aligned separately per lens. Up to 12 MP per frame.").font(.footnote) }
                } else {
                CameraSegments("Dual Shot capture", selection: Binding(get: { model.camera.dualMode },
                    set: { model.setDualMode($0) }), values: DualShotMode.allCases) { $0.rawValue }
                    .disabled(!model.canConfigure)
                Text(model.camera.dualMode == .fast ? "For moving subjects and quick moments." : "For still scenes. Hold still until both photos finish.")
                    .font(.footnote)
                if showHelp { Text(model.camera.dualMode == .fast ? "Up to 12 MP per view." : "Photos are taken in sequence. Up to 48 MP where supported.").font(.footnote) }
                Text(model.camera.resolution).font(.caption).monospacedDigit()
                }
            } else {
            featureButton("Automatic", icon: "camera", detail: "Standard single shot with your current camera adjustments") { useTool(.automatic) }
            featureButton("Action burst", icon: "figure.run", detail: "Fast shutter and 3 photos. Needs good light.") { useTool(.action) }
            featureButton("Night", icon: "moon", detail: "Combine matching shots and keep a reference photo. Best for still scenes.") { useTool(.night) }
            featureButton("Best Shot", icon: "square.stack", detail: "Take 3 photos, then choose your favorite") { useTool(.burst) }
            }
        case .focus:
            let target = model.camera.dualEnabled ? selectedDualIndex : nil
            if focusIsLocked(target) {
                Button("Unlock focus") { model.unlockFocus(target) }.disabled(!model.canConfigure)
            }
            if !model.camera.dualEnabled {
                settingsLink("Focus distance", icon: "viewfinder", value: model.controls.automaticFocus ? "Auto" : "Manual") {
                    toolPath.append(.manualFocus)
                }
            }
            CameraSegments("Tap adjusts", selection: $model.exposurePointOnly, values: [false, true]) {
                $0 ? "Brightness" : "Focus"
            }
            if showHelp { Text("Focus and brightness use separate points. Hold to request a focus lock; the label confirms when the lens is locked, not whether your subject is sharp.").font(.footnote) }
            Button(model.camera.dualEnabled ? "Reset both cameras’ focus & metering" : "Reset focus & metering") {
                model.resetFocusAndMetering()
            }.buttonStyle(.bordered).disabled(!model.canConfigure)
                .accessibilityHint("Restores autofocus and centers automatic metering. Keeps framing, manual exposure, white balance and shot style.")
            if supportsEyeFocusTools {
                featureButton(model.camera.eyeFocusEnabled ? "Turn off eye focus" : "Eye focus", icon: "eye", detail: "Follows an eye on the largest face in rear Photo mode.") {
                    if model.camera.eyeFocusEnabled { model.setEyeFocus(false) } else { useTool(.eye) }
                }
            }
        case .timer:
            Text("Give yourself time to get in the photo.").foregroundStyle(.secondary)
            CameraSegments("Shutter delay", selection: $model.timerSeconds, values: [0, 3, 10]) {
                $0 == 0 ? "Off" : "\($0) sec"
            }
            Text("Tap the shutter again to cancel. The timer turns off after one shot or when you leave the app during the countdown.").font(.footnote)
            Button("Ready") { showsCaptureInfo = false }.buttonStyle(.borderedProminent).foregroundStyle(.black)
        case .video:
            VideoQualityControls(model: model)
        case .shortcuts:
            Toggle("Show pinned controls", isOn: menuShortcutsEnabled)
            if quickAccess && showQuickControls {
                shortcutPicker("First", selection: $pin1, excluding: [pin2, pin3])
                shortcutPicker("Second", selection: $pin2, excluding: [pin1, pin3])
                shortcutPicker("Third", selection: $pin3, excluding: [pin1, pin2])
            }
            Text("Pinned tools appear below the grid in Quick controls when available.").font(.footnote)
        case .details:
            LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown")
            LabeledContent("Build", value: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "Unknown")
            Text("\(originalAspectLabel) shows the whole photo frame. Square and 16:9 show the crop that will be saved. Video and panoramas use their own framing.").font(.caption)
            Text("Zoom choices depend on your iPhone. Digital zoom can crop the image and reduce detail.").font(.caption)
            LabeledContent("Capture status", value: model.shutterStatus)
            LabeledContent("Mode", value: model.panoramaSelected ? "Panorama" : model.mode.rawValue)
            if model.captureStyle == "Night" { Text("Night combines up to four frames in Single or three pairs in Dual. If the camera or subject moves too much, Pixda keeps the reference shots.").font(.caption) }
            LabeledContent("Lens", value: model.selectedLens?.name ?? "Unavailable")
            LabeledContent("Resolution", value: model.mode == .photo ? model.camera.resolution : model.camera.videoLabel)
            if let recent = model.recent, !recent.photos.isEmpty {
                ForEach(recent.photos.indices, id: \.self) { index in
                    let photo = recent.photos[index]
                    LabeledContent("Last \(photo.label)", value: "\(photo.width) × \(photo.height)")
                }
            }
            LabeledContent("Exposure", value: model.camera.exposureLabel)
            LabeledContent("Focus", value: model.camera.focusLabel)
        default: EmptyView()
        }
    }

    private func featureButton(_ title: String, icon: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.title2).frame(width: 30)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    if showHelp { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
                if featureSelected(title) { Image(systemName: "checkmark").foregroundStyle(selection) }
            }.padding(8).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }.buttonStyle(.plain).disabled(!model.canConfigure).accessibilityHint(detail)
            .accessibilityAddTraits(featureSelected(title) ? .isSelected : [])
    }

    private func featureSelected(_ title: String) -> Bool {
        switch title {
        case "Automatic": return !model.camera.dualEnabled && model.mode == .photo && model.captureStyle == "Auto" && !model.burstEnabled
        case "Action burst": return model.captureStyle == "Action"
        case "Night": return model.captureStyle == "Night"
        case "Best Shot": return model.burstEnabled && model.captureStyle == "Auto"
        case "Dual Shot": return model.camera.dualEnabled
        default: return title.hasPrefix("Turn off")
        }
    }
    private func shortcutPicker(_ title: String, selection: Binding<String>, excluding: [String]) -> some View {
        LabeledContent(title) {
            Picker(title, selection: selection) {
                ForEach([CameraToolPage.shoot, .focus, .timer, .exposure, .color, .manualFocus, .details, .preferences].filter {
                    !excluding.contains($0.rawValue) || $0.rawValue == selection.wrappedValue
                }, id: \.self) { Text($0.title).tag($0.rawValue) }
            }.pickerStyle(.menu).labelsHidden()
        }
    }
    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }
}

enum CameraQuickItem: String, Hashable {
    case grid = "Grid", focus = "Focus", exposure = "Exposure"
    case color = "White balance", depth = "Depth", longExposure = "Long exposure"
    case layout = "Camera layout", level = "Level", style = "Shot style", timer = "Timer"
    case panorama = "Pano method", video = "Video quality", framing = "Aspect ratio", flash = "Flash"

    var icon: String {
        switch self {
        case .grid: return "grid"
        case .level: return "level"
        case .focus: return "viewfinder"
        case .exposure: return "sun.max"
        case .color: return "paintpalette"
        case .depth: return "square.3.layers.3d"
        case .longExposure: return "hourglass"
        case .layout: return "rectangle.on.rectangle"
        case .style: return "camera.filters"
        case .timer: return "timer"
        case .panorama: return "pano"
        case .video: return "video"
        case .framing: return "aspectratio"
        case .flash: return "bolt"
        }
    }

    static func items(video: Bool, panorama: Bool, dual: Bool, depth: Bool,
                      whiteBalance: Bool, flash: Bool, canPair: Bool) -> [Self] {
        var items: [Self] = []
        if video {
            items.append(.video)
        } else {
            items.append(panorama ? .panorama : .framing)
            items.append(.timer)
            if !panorama && flash && !dual { items.append(.flash) }
            if dual || canPair { items.append(.layout) }
        }
        items.append(contentsOf: [.exposure, .grid])
        if !panorama { items.append(.level) }
        if !video && !panorama { items.append(.style) }
        if !dual && whiteBalance { items.append(.color) }
        items.append(.focus)
        if !video && !panorama && !dual {
            if depth { items.append(.depth) }
            items.append(.longExposure)
        }
        return items
    }
}

enum ToolbarItemChoice: String, CaseIterable {
    case flash = "Flash", format = "Format", timer = "Timer", style = "Shot style"
    case exposure = "Exposure", grid = "Grid", color = "White balance"
    static let initial = [Self.flash, .format, .timer, .exposure].map(\.rawValue).joined(separator: ",")

    static func restored(from stored: String) -> [Self] {
        // Older layouts may include shortcuts that no longer exist.
        var seen = Set<Self>()
        return stored.split(separator: ",").compactMap { Self(rawValue: String($0)) }
            .filter { seen.insert($0).inserted }
    }
}

private enum CameraToolPage: String, Hashable {
    case toolbar = "Customize toolbar"
    case captureSettings = "Capture settings"
    case shortcuts = "Camera shortcuts", support = "Help & contact", privacy = "Privacy policy"
    case guides = "Viewfinder guides"
    case shoot = "Shot styles", focus = "Focus & depth", timer = "Timer", video = "Video quality"
    case panorama = "Panorama", longExposure = "Long exposure", rescue = "Photo Rescue", preferences = "App settings"
    case exposure = "Exposure", color = "Color", manualFocus = "Manual focus", details = "Info"
    // Raw values also identify previously saved pins.
    var title: String {
        switch self {
        case .captureSettings: return "Quick controls"
        case .preferences: return "Settings"
        case .shortcuts: return "Pinned controls"
        case .focus: return "Focus & metering"
        case .color: return "White balance"
        case .details: return "About Pixda"
        default: return rawValue
        }
    }

    var icon: String {
        switch self {
        case .toolbar: return "line.3.horizontal.decrease"
        case .captureSettings: return "camera.aperture"
        case .shortcuts: return "pin"
        case .support: return "questionmark.circle"
        case .privacy: return "hand.raised"
        case .guides: return "waveform.path"
        case .shoot: return "camera"
        case .focus, .manualFocus: return "viewfinder"
        case .timer: return "timer"
        case .video: return "video"
        case .panorama: return "pano"
        case .longExposure: return "sparkles"
        case .rescue: return "wand.and.stars"
        case .preferences: return "gearshape"
        case .exposure: return "sun.max"
        case .color: return "paintpalette"
        case .details: return "info.circle"
        }
    }
}

/// Both edges use the same center of curvature, including at larger text sizes.
private struct CameraSegments<Value: Hashable>: View {
    let title: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var selection: Value
    let values: [Value]
    let label: (Value) -> String
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.isEnabled) private var enabled

    init(_ title: String, selection: Binding<Value>, values: [Value], label: @escaping (Value) -> String) {
        self.title = title
        _selection = selection
        self.values = values
        self.label = label
    }

    var body: some View {
        let inset: CGFloat = 3
        let radius: CGFloat = 22
        let track = RoundedRectangle(cornerRadius: radius + inset, style: .circular)
        let segment = RoundedRectangle(cornerRadius: radius, style: .circular)
        return ViewThatFits(in: .horizontal) {
            if !textSize.isAccessibilitySize {
                HStack(spacing: 0) { choices(shape: segment, singleLine: true) }
            }
            VStack(spacing: 0) { choices(shape: segment, singleLine: false) }
        }
        .padding(inset)
        .background(Color(white: 0.18), in: track)
        .clipShape(track)
        .opacity(enabled ? 1 : 0.5)
    }

    private func choices(shape: RoundedRectangle, singleLine: Bool) -> some View {
        ForEach(values, id: \.self) { value in
            let selected = selection == value
            Button {
                if !selected { selection = value }
            } label: {
                Text(label(value))
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: singleLine, vertical: true)
                    .padding(.horizontal, 5).padding(.vertical, 4)
                    .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(selected ? Color.black : .white)
                    .background(selected ? CameraAppearance.selection : Color.clear, in: shape)
                    .animation(reduceMotion ? nil : CameraAppearance.transition, value: selected)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title + ", " + label(value))
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }
}

/// One group per section. Individual settings remain plain rows.
private struct CameraSettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader).padding(.leading, 8)
            VStack(alignment: .leading, spacing: 0, content: content)
                .padding(.horizontal, 14).padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(white: 0.105), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Every settings page stays scrollable on small displays and with large text.
private struct CompactToolLayout<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16, content: content)
                .frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }.frame(maxHeight: .infinity, alignment: .top)
            .controlSize(.regular)
    }
}

private struct PhotoRescueView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model = PhotoRescueModel()
    @State private var selection: PhotosPickerItem?
    @State private var showsOriginal = false
    var body: some View {
        CompactToolLayout {
            if let result = model.result {
                Image(uiImage: showsOriginal ? result.before : result.after)
                    .resizable().scaledToFit().frame(maxWidth: .infinity).frame(height: 240)
                    .accessibilityLabel(showsOriginal ? "Original photo" : "Adjusted preview")
                Toggle("Show original", isOn: $showsOriginal)
                CameraSegments("Look", selection: $model.look, values: PhotoLook.allCases) { $0.rawValue }
                    .disabled(model.busy)
                    .onChange(of: model.look) { _, _ in Task { await model.apply() } }
                HStack {
                    Text("Strength")
                    Slider(value: $model.strength, in: 0...1, step: 0.1, onEditingChanged: { editing in
                        if !editing { Task { await model.apply() } }
                    }).accessibilityLabel("Adjustment strength").disabled(model.busy)
                }
                Button(model.saved ? "Copy saved" : "Save a copy") { Task { await model.save() } }
                    .buttonStyle(.borderedProminent).foregroundStyle(.black).disabled(model.busy || model.saved)
                    .frame(maxWidth: .infinity)
                Text("Your original stays unchanged.").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Improve light, color, and noise on this iPhone.").font(.headline)
            }
            PhotosPicker(selection: $selection, matching: .images) {
                Label(model.result == nil ? "Choose a photo" : "Choose another photo", systemImage: "photo")
            }.buttonStyle(.bordered).disabled(model.busy)
            if model.busy { ProgressView("Working on this iPhone") }
            if let message = model.message { Text(message).font(.caption) }
            DisclosureGroup("About these adjustments") {
                Text("Saves a standard-color JPEG up to 12 MP without location metadata. RAW, HDR, Live Photo, and depth data remain in your original. Cannot recover missed focus or motion detail.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Photo Rescue")
        .onDisappear { model.suspendProcessing() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { model.suspendProcessing() } }
        .onChange(of: selection) { _, item in
            guard let item else { return }
            selection = nil
            showsOriginal = false
            Task { await model.load(item) }
        }
    }
}

private struct VideoQualityControls: View {
    @ObservedObject var model: CameraViewModel
    private var widths: [Int32] { Array(Set(model.camera.videoQualities.map(\.width))).sorted(by: >) }
    private var current: VideoQuality? { model.camera.videoQuality }
    private var rates: [VideoQuality] { model.camera.videoQualities.filter { $0.width == current?.width } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            CameraSettingsSection("Format") {
                Picker(selection: Binding(get: { current?.width ?? widths.first ?? 0 }, set: { width in
                    if let quality = VideoQuality.selectWidth(width, keepingFPS: current?.fps, from: model.camera.videoQualities) {
                        model.selectVideoQuality(quality)
                    }
                })) {
                    ForEach(widths, id: \.self) { width in
                        Text(width == 3840 ? "4K" : width == 1920 ? "1080p" : "720p").tag(width)
                    }
                } label: { Label("Resolution", systemImage: "viewfinder") }
                    .pickerStyle(.menu).frame(minHeight: 48).disabled(widths.isEmpty)
                Picker(selection: Binding(get: { current?.fps ?? rates.first?.fps ?? 0 }, set: { fps in
                    if let quality = rates.first(where: { $0.fps == fps }) { model.selectVideoQuality(quality) }
                })) {
                    ForEach(rates) { quality in Text("\(quality.fps) fps").tag(quality.fps) }
                } label: { Label("Frame rate", systemImage: "film") }
                    .pickerStyle(.menu).frame(minHeight: 48).disabled(rates.isEmpty)
            }
            Text("Video zoom stays on the selected lens. To use another lens, choose it in Photo, then switch to Video.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if model.configuring { ProgressView("Applying…").font(.caption) }
        }.disabled(!model.canConfigure)
    }
}


private struct ExposureCompensation: View {
    let title: String
    @Binding var bias: Float

    var body: some View {
        VStack(spacing: 8) {
            LabeledContent(title, value: String(format: "%+.1f EV", bias)).monospacedDigit()
            Slider(value: $bias, in: -2...2, step: 0.1)
                .accessibilityLabel(title)
                .accessibilityValue(String(format: "%+.1f EV", bias))
            HStack {
                Text("−2")
                Spacer()
                Button("Reset") { bias = 0 }.frame(minWidth: 60, minHeight: 44)
                    .disabled(abs(bias) < 0.05)
                    .accessibilityLabel("Reset " + title + " to zero")
                Spacer()
                Text("+2")
            }.font(.callout)
        }
    }
}

private struct ManualCameraControls: View {
    @ObservedObject var model: CameraViewModel
    let page: CameraToolPage
    private func autoManual(_ title: String, selection: Binding<Bool>) -> some View {
        CameraSegments(title + " control", selection: selection, values: [true, false]) {
            $0 ? "Auto" : "Manual"
        }
    }
    private var shutters: [Double] {
        ShutterOptions.values(minimum: model.camera.minimumShutter, maximum: model.camera.maximumShutter,
                              requested: model.controls.shutterSeconds)
    }
    private var isoSelection: Binding<Float> {
        Binding(get: { min(model.camera.maxISO, max(model.camera.minISO, model.controls.iso)) },
                set: { model.controlBinding.iso.wrappedValue = $0 })
    }
    private var shutterSelection: Binding<Double> {
        Binding(get: {
            min(model.camera.maximumShutter, max(model.camera.minimumShutter, model.controls.shutterSeconds))
        }, set: { model.controlBinding.shutterSeconds.wrappedValue = $0 })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if page == .exposure {
                autoManual("Exposure", selection: model.controlBinding.automaticExposure)
                    .disabled(!model.camera.customExposureAvailable)
                if !model.controls.automaticExposure && model.camera.customExposureAvailable {
                    LabeledContent("ISO", value: "\(Int(isoSelection.wrappedValue))")
                    Slider(value: isoSelection, in: model.camera.minISO...max(model.camera.minISO + 1, model.camera.maxISO), step: 1).accessibilityLabel("ISO")
                    Picker("Shutter", selection: shutterSelection) {
                        ForEach(shutters, id: \.self) { seconds in
                            Text(seconds < 1 ? "1/\(Int((1 / seconds).rounded())) s" : String(format: "%.2f s", seconds)).tag(seconds)
                        }
                    }.disabled(shutters.isEmpty)
                }
                LabeledContent("Actual exposure", value: model.camera.exposureLabel)

                if model.controls.automaticExposure || !model.camera.customExposureAvailable {
                    ExposureCompensation(title: "Exposure compensation", bias: $model.exposureBias)
                }
            } else if page == .color {
                autoManual("White balance", selection: model.controlBinding.automaticWhiteBalance)
                    .disabled(!model.camera.whiteBalanceAvailable)
                if !model.controls.automaticWhiteBalance && model.camera.whiteBalanceAvailable {
                    LabeledContent("Temperature", value: "\(Int(model.controls.temperature)) K")
                    Slider(value: model.controlBinding.temperature, in: 2500...10000, step: 100).accessibilityLabel("White balance temperature")
                    LabeledContent("Tint", value: "\(Int(model.controls.tint))")
                    Slider(value: model.controlBinding.tint, in: -100...100, step: 1).accessibilityLabel("White balance tint")
                }

            } else {
                autoManual("Focus", selection: model.controlBinding.automaticFocus)
                    .disabled(!model.camera.manualFocusAvailable)
                if model.controls.automaticFocus {
                    Toggle("Prefer faces", isOn: model.controlBinding.facePriority)
                } else if model.camera.manualFocusAvailable {
                    HStack {
                        Text("Near")
                        Slider(value: model.controlBinding.lensPosition, in: 0...1).accessibilityLabel("Focus distance")
                        Text("Far")
                    }
                }

            }

        }.disabled(!model.canConfigure)
    }
}

private struct BurstReview: View {
    @ObservedObject var model: CameraViewModel
    @State private var confirmDiscard = false
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Best Shot").font(.headline)
                Spacer()
                Button("Discard", role: .destructive) { confirmDiscard = true }.frame(minHeight: 44)
            }.padding(.horizontal)
            CompactToolLayout {
                if !model.recoveryProtected {
                    Label("Keep Pixda open. These photos have no recovery copy. Free storage and save them now.", systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange)
                }
                if model.burstPreviews.indices.contains(model.selectedBurstIndex) {
                    Image(uiImage: model.burstPreviews[model.selectedBurstIndex])
                        .resizable().scaledToFit().frame(height: 140)
                        .accessibilityLabel("Selected burst frame \(model.selectedBurstIndex + 1)")
                }
                HStack {
                    ForEach(model.burstPreviews.indices, id: \.self) { index in
                        Button { model.selectedBurstIndex = index } label: {
                            VStack(spacing: 4) {
                                Image(uiImage: model.burstPreviews[index]).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 90)
                                Text(index == model.recommendedBurstIndex ? "Suggested" : "Frame \(index + 1)").font(.caption)
                            }
                            .padding(5)
                            .background(model.selectedBurstIndex == index ? CameraAppearance.selection.opacity(0.35) : .clear, in: RoundedRectangle(cornerRadius: 8))
                        }
                        .accessibilityLabel("Frame \(index + 1)\(index == model.recommendedBurstIndex ? ", suggested" : "")")
                        .accessibilityAddTraits(model.selectedBurstIndex == index ? .isSelected : [])
                    }
                }
                Text(model.recommendedBurstIndex < 0 ? "Automatic ranking paused while your iPhone cools. Compare the frames and choose your favorite." : "The suggestion uses face quality and image detail on this iPhone. Compare the frames and choose your favorite.")
                    .font(.footnote).foregroundStyle(.secondary)
                HStack {
                    Button("Save selected") { Task { await model.saveBurst(all: false) } }
                    Button("Save all \(model.burstPhotos.count)") { Task { await model.saveBurst(all: true) } }
                }.buttonStyle(.borderedProminent).foregroundStyle(.black)
            }
            .padding()
            .navigationTitle("Best Shot")
            .confirmationDialog("Discard all unsaved burst photos?", isPresented: $confirmDiscard) {
                Button("Discard all", role: .destructive, action: model.discard)
            }
            .disabled(model.busy)
        }
    }
}

private struct RecentCaptureLoader: View {
    @ObservedObject var model: CameraViewModel
    let close: () -> Void
    let browse: () -> Void
    @State private var record: CaptureStore.Record?
    @State private var failed = false
    @State private var attempt = 0
    var body: some View {
        Group {
            if let record { RecentCaptureView(record: record, close: close, browse: browse) }
            else {
                VStack(spacing: 12) {
                    if failed {
                        Image(systemName: "photo.badge.exclamationmark").font(.title2)
                        Text("Preview unavailable").font(.headline)
                        Text("Try loading it again, or review your saved capture in Photos.").font(.caption)
                        Button("Try again") { failed = false; attempt += 1 }.frame(minHeight: 44)
                        Button("Browse photos", action: browse).frame(minHeight: 44)
                    }
                    else { ProgressView("Loading preview…") }
                    Button("Close", action: close).frame(minHeight: 44)
                }.padding().frame(maxWidth: .infinity, minHeight: 180)
                    .multilineTextAlignment(.center)
            }
        }
        .task(id: attempt) {
            do {
                let loaded = try await model.loadRecentForReview()
                guard !Task.isCancelled else { return }
                record = loaded; failed = loaded == nil
            } catch { if !Task.isCancelled { failed = true } }
        }
        .onDisappear { record = nil }
    }
}

private struct RecentCaptureView: View {
    let record: CaptureStore.Record
    let close: () -> Void
    let browse: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var selection = 0
    @State private var comparing: Bool
    @State private var comparisonFirst = 0
    @State private var comparisonSecond: Int

    init(record: CaptureStore.Record, close: @escaping () -> Void, browse: @escaping () -> Void) {
        self.browse = browse
        self.record = record
        self.close = close
        _comparing = State(initialValue: record.photos.count > 2)
        _comparisonSecond = State(initialValue: RecentComparison.secondIndex(labels: record.photos.map(\.label)))
    }

    @AppStorage("camera.captureDetails") private var showDetails = false
    var body: some View {
        Group {
            if record.isVideo || textSize.isAccessibilitySize {
                ScrollView { content }
            } else {
                ViewThatFits(in: .vertical) {
                    content
                    ScrollView { content }
                }
            }
        }
    }
    private var content: some View {
        VStack(spacing: 8) {
            HStack {
                Text(record.isVideo ? "Last video" : record.photos.count > 1 ? "Saved photos" : "Last photo").font(.headline)
                Spacer()
                Button(action: close) { Image(systemName: "xmark").frame(width: 44, height: 44) }
                    .accessibilityLabel("Close recent capture")
            }
            if record.isVideo {
                if let data = record.thumbnail, let image = UIImage(data: data) {
                    Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 180)
                        .accessibilityLabel("Video thumbnail")
                } else {
                    Image(systemName: "video.fill").font(.largeTitle).frame(maxWidth: .infinity, minHeight: 80)
                    Text("Video preview unavailable").font(.caption)
                }
                Label("Video saved to Photos", systemImage: "checkmark.circle").font(.caption)
                Text("Open your Photos library to play the video.").font(.caption).foregroundStyle(.secondary)
            } else if record.photos.indices.contains(selection) {
                if comparing && record.photos.count >= 2 {
                    let comparisonLayout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 6))
                    comparisonLayout {
                        ForEach([comparisonFirst, comparisonSecond], id: \.self) { index in
                            VStack {
                                ZoomableCapture(data: record.photos[index].data, maxSize: 1500, label: record.photos[index].label)
                                    .id(index)
                                    .frame(minHeight: 180)
                                Button("Enlarge \(record.photos[index].label)") { selection = index; comparing = false }
                                    .font(.caption).frame(minHeight: 44)
                            }
                        }
                    }
                } else { ZoomableCapture(data: record.photos[selection].data, label: record.photos[selection].label).id(selection).frame(minHeight: 220) }
                let photo = record.photos[selection]
                if !comparing || record.photos.count < 2 {
                    Text("\(photo.label) · \(photo.width) × \(photo.height)").font(.caption)
                }
                if showDetails && (!comparing || record.photos.count < 2) {
                    Text(photo.details?.summary ?? "Capture details unavailable for this older photo.").font(.caption)
                    if record.photos.count == 2, let gap = CaptureDetails.gap(record.photos[0].details, record.photos[1].details) {
                        Text(String(format: "Photos taken %.3f s apart", gap)).font(.caption).monospacedDigit()
                    }
                    Text("Details stay with this iPhone’s local recent/recovery copy.").font(.caption2)
                }
                if record.photos.count >= 2 {
                    Button(comparing ? "Show one photo" : "Compare photos") {
                        if comparing && selection != comparisonFirst && selection != comparisonSecond {
                            selection = comparisonFirst
                        } else if !comparing && selection != comparisonSecond {
                            comparisonFirst = selection
                        }
                        comparing.toggle()
                    }.frame(minHeight: 44)
                }
                if record.photos.count > 2 && comparing {
                    ViewThatFits(in: .horizontal) {
                        HStack { comparisonPickers }
                        VStack { comparisonPickers }
                    }
                } else if record.photos.count == 2 && !comparing && !textSize.isAccessibilitySize {
                    CameraSegments("Photo", selection: $selection, values: [0, 1]) { record.photos[$0].label }
                } else if record.photos.count > 1 && !comparing {
                    Picker("Photo", selection: $selection) {
                        ForEach(record.photos.indices, id: \.self) { index in
                            Text(record.photos[index].label).tag(index)
                        }
                    }.pickerStyle(.menu).frame(minHeight: 44)
                }
                Text("Pinch or double-tap to zoom. See the full-resolution image in Photos.").font(.caption)
            } else { Text("This preview is unavailable. Open Photos to review the saved capture.").font(.caption) }
            Button("Browse photos", action: browse).frame(minHeight: 44).buttonStyle(.bordered)
        }.padding(12)
    }

    @ViewBuilder private var comparisonPickers: some View {
        Picker("First photo", selection: $comparisonFirst) {
            ForEach(record.photos.indices.filter { $0 != comparisonSecond }, id: \.self) { index in
                Text(record.photos[index].label).tag(index)
            }
        }.pickerStyle(.menu).frame(minHeight: 44)
        Picker("Second photo", selection: $comparisonSecond) {
            ForEach(record.photos.indices.filter { $0 != comparisonFirst }, id: \.self) { index in
                Text(record.photos[index].label).tag(index)
            }
        }.pickerStyle(.menu).frame(minHeight: 44)
    }
}

enum RecentComparison {
    static func secondIndex(labels: [String]) -> Int {
        guard labels.count > 1 else { return 0 }
        let firstLens = labels[0].components(separatedBy: " · ")[0]
        return labels.indices.dropFirst().first { labels[$0].components(separatedBy: " · ")[0] != firstLens } ?? 1
    }
}

struct ZoomableCapture: UIViewRepresentable {
    let data: Data
    var maxSize: Int = 3000
    var label = "Saved photo"
    final class Coordinator: NSObject, UIScrollViewDelegate {
        let imageView = UIImageView()
        weak var scrollView: UIScrollView?
        var decodeTask: Task<Void, Never>?
        @objc func zoomIn(_ action: UIAccessibilityCustomAction) -> Bool {
            guard let scrollView else { return false }
            scrollView.setZoomScale(min(5, scrollView.zoomScale + 1), animated: !UIAccessibility.isReduceMotionEnabled)
            return true
        }
        @objc func zoomOut(_ action: UIAccessibilityCustomAction) -> Bool {
            scrollView?.setZoomScale(1, animated: !UIAccessibility.isReduceMotionEnabled)
            return true
        }
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
        @objc func doubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scroll = imageView.superview as? UIScrollView else { return }
            scroll.setZoomScale(scroll.zoomScale > 1 ? 1 : 3, animated: !UIAccessibility.isReduceMotionEnabled)
        }
    }
    final class ZoomView: UIScrollView {
        weak var picture: UIImageView?
        let loading = UIActivityIndicatorView(style: .medium)
        let previewStatus = UILabel()
        private var previousSize = CGSize.zero
        override func layoutSubviews() {
            super.layoutSubviews()
            if previousSize != bounds.size {
                previousSize = bounds.size
                setZoomScale(1, animated: false)
                contentOffset = .zero
            }
            if zoomScale == 1 { picture?.frame = CGRect(origin: .zero, size: bounds.size); contentSize = bounds.size }
            loading.center = CGPoint(x: bounds.midX, y: bounds.midY - 18)
            previewStatus.frame = CGRect(x: bounds.minX + 12, y: bounds.midY + 4, width: max(0, bounds.width - 24), height: 70)
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> ZoomView {
        let view = ZoomView()
        view.minimumZoomScale = 1; view.maximumZoomScale = 5
        view.delegate = context.coordinator
        context.coordinator.scrollView = view
        let image = context.coordinator.imageView
        context.coordinator.decodeTask = Task { @MainActor [weak image, weak view] in
            let decoded = await CapturePreviewDecoder.image(data, maxSize: maxSize)
            guard !Task.isCancelled else { return }
            image?.image = decoded
            view?.loading.stopAnimating()
            view?.previewStatus.text = decoded == nil ? "Preview unavailable. Open Photos to view the original." : nil
            view?.previewStatus.isHidden = decoded != nil
            image?.isAccessibilityElement = decoded != nil
        }
        image.contentMode = .scaleAspectFit
        image.isUserInteractionEnabled = true
        image.isAccessibilityElement = true
        image.accessibilityLabel = label
        image.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "Zoom in", target: context.coordinator, selector: #selector(Coordinator.zoomIn(_:))),
            UIAccessibilityCustomAction(name: "Fit photo", target: context.coordinator, selector: #selector(Coordinator.zoomOut(_:)))
        ]
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        tap.numberOfTapsRequired = 2; image.addGestureRecognizer(tap)
        view.addSubview(image); view.picture = image
        view.loading.color = .white
        view.loading.hidesWhenStopped = true
        view.previewStatus.text = "Loading photo…"
        view.previewStatus.font = .preferredFont(forTextStyle: .caption1)
        view.previewStatus.adjustsFontForContentSizeCategory = true
        view.previewStatus.textColor = .white
        view.previewStatus.textAlignment = .center
        view.previewStatus.numberOfLines = 0
        view.previewStatus.isUserInteractionEnabled = false
        view.addSubview(view.loading); view.addSubview(view.previewStatus)
        view.loading.startAnimating()
        return view
    }
    static func dismantleUIView(_ view: ZoomView, coordinator: Coordinator) {
        coordinator.decodeTask?.cancel()
        coordinator.decodeTask = nil
        coordinator.imageView.image = nil
        view.loading.stopAnimating()
        view.delegate = nil
    }
    func updateUIView(_ uiView: ZoomView, context: Context) {}
}

// Fade only the live image. Never snapshot the session or animate its layout.
private struct LensTransitionShade: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let switching: Bool
    let largeLens: Int?
    @State private var swapping = false

    var body: some View {
        Color.black.opacity(!reduceMotion && (switching || swapping) ? 0.22 : 0)
            .allowsHitTesting(false).accessibilityHidden(true)
            .animation(reduceMotion ? nil : CameraAppearance.transition, value: switching)
            .onChange(of: largeLens) { old, new in
                if !reduceMotion && old != nil && new != nil {
                    withAnimation(.easeOut(duration: 0.07)) { swapping = true }
                }
            }
            .task(id: swapping) {
                guard swapping else { return }
                do { try await Task.sleep(for: .milliseconds(70)) } catch { return }
                withAnimation(reduceMotion ? nil : CameraAppearance.transition) { swapping = false }
            }
    }
}

// Each lens keeps its own preview identity across swaps. Only this surface
// tracks the finger. Both camera layers retain their layout during a gesture.
private struct DualLensSurface<Content: View>: View {
    let content: Content
    let normalFrame: CGRect
    let placement: FloatingLensPlacement?
    let name: String
    let showControls: Bool
    let controlOpacity: Double
    let overlayColor: Color
    let commit: (FloatingLensPlacement, FloatingLensPlacement.Motion) -> Void
    let swap: () -> Void
    let expand: () -> Void
    let cycleSize: () -> Void
    let nextCorner: () -> Void

    @GestureState private var moving = false
    @State private var motion: FloatingLensPlacement.Motion?
    @GestureState private var handleDelta: CGSize? = nil

    var body: some View {
        let active = handleDelta.map { FloatingLensPlacement.Motion.handle($0) } ?? motion
        let current = active.flatMap { placement?.applying($0) } ?? placement
        let frame = current?.frame ?? normalFrame
        let canvas = placement?.canvasSize ?? normalFrame.size
        let factor = canvas.width > 0 ? frame.width / canvas.width : 1
        let shape = RoundedRectangle(cornerRadius: placement == nil ? 0 : 12)
        content
            .allowsHitTesting(placement == nil)
            .accessibilityHidden(placement != nil)
            .frame(width: canvas.width, height: canvas.height)
            .scaleEffect(factor, anchor: .topLeading)
            .frame(width: frame.width, height: frame.height, alignment: .topLeading)
            .overlay {
                if let placement, PreviewGeometry.isValid(frame) {
                    controls(placement, size: frame.size)
                        .opacity(active == nil ? controlOpacity : 1)
                }
            }
            .clipShape(shape)
            .overlay {
                if placement != nil {
                    shape.strokeBorder(.white.opacity(0.52), lineWidth: 1).allowsHitTesting(false)
                }
            }
            .offset(x: frame.minX, y: frame.minY)
            .transaction { transaction in
                if active != nil {
                    transaction.disablesAnimations = true
                    transaction.animation = nil
                }
            }
    }

    private func controls(_ start: FloatingLensPlacement, size: CGSize) -> some View {
        let canResize = start.nextPreset != nil
        let move = DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .simultaneously(with: MagnifyGesture())
            .map { value in
                FloatingLensPlacement.Motion.combined(previous: motion, translation: value.first?.translation,
                                                      magnification: value.second?.magnification)
            }
            .updating($moving) { _, active, _ in active = true }
            .onChanged { motion = $0 }
            .onEnded { result in
                motion = nil
                commit(start.applying(result), result)
            }
        let resize = DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .updating($handleDelta) { value, state, _ in state = value.translation }
            .onEnded { value in
                let result = FloatingLensPlacement.Motion.handle(value.translation)
                commit(start.applying(result), result)
            }
            .exclusively(before: TapGesture().onEnded { cycleSize() })
        return ZStack(alignment: .bottomTrailing) {
            Color.clear.contentShape(Rectangle())
                .gesture(move.exclusively(before: TapGesture(count: 2).onEnded { swap() }))
                .onChange(of: moving) { _, active in
                    if !active { motion = nil }
                }
                .onDisappear { motion = nil }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(name + " floating preview")
                .accessibilityHint(canResize ? "Double-tap to swap cameras. Drag to move or pinch to resize." : "Double-tap to swap cameras. Drag to move.")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { swap() }
                .accessibilityActions {
                    if canResize { Button("Resize preview", action: cycleSize) }
                }
                .accessibilityAction(named: Text("Move to next corner")) {
                    nextCorner()
                }
            if showControls {
                Text(name).font(.caption2.weight(.semibold)).lineLimit(1)
                    .padding(.horizontal, 6).padding(.vertical, 3).background(overlayColor, in: Capsule())
                    .padding(5).padding(.trailing, 38).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .allowsHitTesting(false).accessibilityHidden(true)
                // Keep the handle mounted when shrinking past the compact menu threshold.
                Group {
                    if handleDelta != nil || (size.width >= 88 && size.height >= 88) {
                        VStack(spacing: 0) {
                            HStack {
                                Spacer(minLength: 0)
                                Button { expand() } label: {
                                    Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 44, height: 44)
                                }.accessibilityLabel("Expand " + name)
                            }
                            Spacer(minLength: 0)
                            HStack(spacing: 0) {
                                Button { swap() } label: {
                                    Image(systemName: "arrow.up.arrow.down").frame(width: 44, height: 44)
                                }.accessibilityLabel("Make " + name + " the large view")
                                Spacer(minLength: 0)
                                if canResize || handleDelta != nil {
                                    Image(systemName: "arrow.down.right")
                                        .frame(width: 44, height: 44).contentShape(Rectangle())
                                        .gesture(resize)
                                        .accessibilityLabel("Resize floating preview")
                                        .accessibilityAddTraits(.isButton)
                                        .accessibilityAction { cycleSize() }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    } else {
                        Menu {
                            Button("Swap cameras") { swap() }
                            Button("Expand preview") { expand() }
                            if canResize { Button("Resize preview", action: cycleSize) }
                        } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }
                        .accessibilityLabel(name + " preview controls")
                    }
                }
                .font(.caption.weight(.bold)).shadow(color: .black, radius: 2)
                .buttonStyle(.plain)
            }
        }
    }
}

private struct CameraZoomDial: View {
    let value: Double
    let minimum: Double
    let maximum: Double
    let stops: [Double]
    let title: String
    let background: Color
    let selection: Color
    let enabled: Bool
    let pinching: Bool
    var changed: (Double) -> Void
    var editing: (Bool) -> Void
    var close: () -> Void
    @GestureState private var dragging = false
    @State private var draft = ZoomDialDraft()
    @State private var lastSent = 0.0

    private var displayed: Double {
        ZoomDialScale.clamped(pinching ? value : (draft.value ?? value), minimum: minimum, maximum: maximum)
    }
    private var canAdjust: Bool { enabled && minimum.isFinite && maximum.isFinite && minimum > 0 && maximum > minimum }
    private var acceptsDialInput: Bool { canAdjust && !pinching }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                Text(title).font(.caption).lineLimit(2)
                Spacer(minLength: 0)
                Text(String(format: "%.2f×", displayed)).font(.callout.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(selection).accessibilityHidden(true)
                Button(action: close) { Image(systemName: "xmark").frame(width: 44, height: 44) }
                    .accessibilityLabel("Close zoom dial")
            }
            GeometryReader { geometry in
                let spacing = max(80, geometry.size.width * 0.65)
                Canvas { context, size in
                    let center = log2(displayed)
                    let first = Int(floor(center * 20)) - 40
                    for tick in first...(first + 80) {
                        let level = Double(tick) / 20
                        let factor = pow(2, level)
                        guard factor >= minimum, factor <= maximum else { continue }
                        let x = size.width / 2 + CGFloat(level - center) * spacing
                        guard x >= 0, x <= size.width else { continue }
                        let offset = (x - size.width / 2) / max(1, size.width)
                        let y = 10 + offset * offset * 70
                        let major = tick.isMultiple(of: 20)
                        var path = Path()
                        path.move(to: CGPoint(x: x, y: y))
                        path.addLine(to: CGPoint(x: x, y: y + (major ? 19 : 9)))
                        context.stroke(path, with: .color(.white.opacity(major ? 0.9 : 0.45)), lineWidth: 1)
                    }
                    let labels = Array(Set(stops.filter { $0.isFinite && $0 > 0 && $0 >= minimum && $0 <= maximum })).sorted()
                    // Suppress crowded labels; the exact current value stays above the pointer.
                    var previousX: CGFloat = -.infinity
                    for factor in labels {
                        let x = size.width / 2 + CGFloat(log2(factor) - center) * spacing
                        guard x >= 18, x <= size.width - 18, x - previousX >= 40 else { continue }
                        previousX = x
                        let offset = (x - size.width / 2) / max(1, size.width)
                        let y = 42 + offset * offset * 70
                        context.draw(Text(String(format: factor.rounded() == factor ? "%.0f×" : "%.1f×", factor))
                            .font(.caption2).foregroundColor(.white), at: CGPoint(x: x, y: y))
                    }
                    var pointer = Path()
                    pointer.move(to: CGPoint(x: size.width / 2 - 4, y: 0))
                    pointer.addLine(to: CGPoint(x: size.width / 2 + 4, y: 0))
                    pointer.addLine(to: CGPoint(x: size.width / 2, y: 7))
                    pointer.closeSubpath()
                    context.fill(pointer, with: .color(selection))
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .updating($dragging) { _, active, _ in active = true }
                    .onChanged { gesture in
                        guard acceptsDialInput else { return }
                        let baseline = draft.start ?? displayed
                        if draft.start == nil { editing(true) }
                        let next = ZoomDialScale.value(start: baseline,
                            translation: Double(gesture.translation.width), pointsPerOctave: Double(spacing),
                            minimum: minimum, maximum: maximum)
                        draft.drag(from: baseline, to: next)
                        let now = ProcessInfo.processInfo.systemUptime
                        // Draw every gesture update, but bound work sent to the camera queue.
                        if now - lastSent >= ZoomDialScale.updateInterval { lastSent = now; changed(next) }
                    }.onEnded { gesture in
                        guard let start = draft.start, acceptsDialInput else { return }
                        let final = ZoomDialScale.value(start: start, translation: Double(gesture.translation.width),
                            pointsPerOctave: Double(spacing), minimum: minimum, maximum: maximum)
                        draft.finish(at: final, camera: value)
                        changed(final)
                        editing(false)
                    })
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title + " fine zoom")
                .accessibilityValue(String(format: "%.2f times", displayed))
                .accessibilityHint(canAdjust ? "Drag left to zoom in, right to zoom out. Adjusts this lens only." : "Zoom unavailable on this lens")
                .accessibilityAdjustableAction { direction in
                    guard acceptsDialInput else { return }
                    let multiplier: Double
                    switch direction {
                    case .increment: multiplier = pow(2, 0.05)
                    case .decrement: multiplier = pow(2, -0.05)
                    @unknown default: return
                    }
                    let next = ZoomDialScale.clamped(displayed * multiplier, minimum: minimum, maximum: maximum)
                    draft.finish(at: next, camera: value)
                    changed(next)
                    // Keep the dial open for VoiceOver; Done remains reachable.
                }
            }.frame(height: 72).opacity(canAdjust ? 1 : 0.5)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(background, in: RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.15), lineWidth: 0.5).allowsHitTesting(false) }
        .onChange(of: value) { _, current in draft.received(current) }
        .onChange(of: dragging) { _, active in
            if !active && draft.start != nil {
                draft = ZoomDialDraft()
                if acceptsDialInput { editing(false) }
            }
        }
        .onChange(of: acceptsDialInput) { _, active in
            if !active { draft = ZoomDialDraft() }
        }
        // The camera can clamp or reject a request. Give it a short time to
        // report the final zoom, then always fall back to its actual value.
        .task(id: draft.pending) {
            guard let requested = draft.pending else { return }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            if !Task.isCancelled { draft.expire(requested) }
        }
    }
}

private struct HistogramGuide: View {
    let bins: [Double]
    var body: some View {
        GeometryReader { geometry in
            Path { path in
                let width = geometry.size.width / CGFloat(max(1, bins.count))
                for (index, value) in bins.enumerated() {
                    let height = geometry.size.height * value
                    path.addRect(CGRect(x: CGFloat(index) * width, y: geometry.size.height - height, width: max(1, width - 1), height: height))
                }
            }.fill(.white.opacity(0.8))
        }.allowsHitTesting(false)
    }
}

private struct GuidedCameraPreview: View {
    @ObservedObject var guides: ViewfinderGuideState
    let engine: CaptureSessionManager
    var onFocus: (CGPoint, Bool) -> Void
    var fillView: Bool
    var aspectRatio: PhotoAspectRatio = .full
    var allowsFocus: Bool
    var showsFocusFeedback: Bool
    var focusState: String
    var exposureOnly: Bool
    var showsGrid: Bool
    var hidesGuides: Bool
    var onImageFrame: ((CGRect) -> Void)? = nil
    var controlStripHeight: CGFloat = 0
    var topControlStripHeight: CGFloat = 0
    var focusExclusionRects: [CGRect] = []
    var body: some View {
        CameraPreview(engine: engine, onFocus: onFocus, fillView: fillView, aspectRatio: aspectRatio, allowsFocus: allowsFocus, showsFocusFeedback: showsFocusFeedback,
                      focusState: focusState, exposureOnly: exposureOnly, showsGrid: showsGrid,
                      guideImage: hidesGuides ? nil : guides.image, onImageFrame: onImageFrame, controlStripHeight: controlStripHeight, topControlStripHeight: topControlStripHeight, focusExclusionRects: focusExclusionRects)
    }
}

private struct LiveHistogram: View {
    @ObservedObject var guides: ViewfinderGuideState
    let overlayColor: Color
    var body: some View {
        if !guides.histogram.isEmpty {
            HistogramGuide(bins: guides.histogram).frame(width: 128, height: 44)
                .padding(6).background(overlayColor, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel("Live brightness histogram, darkest tones on the left")
        }
    }
}



private struct CameraHeaderHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 52
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct CaptureStatusHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct BrightnessEditorHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct CaptureControlsHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
