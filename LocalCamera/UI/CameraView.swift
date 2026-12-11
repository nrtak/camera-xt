import SwiftUI
import AVFoundation
import PhotosUI
import CoreImage
import ImageIO
import Darwin

enum CameraAppearance {
    static let selection = Color(red: 0.51, green: 0.92, blue: 0.62)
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
    @AppStorage("camera.smoothPhotoPreview") private var smoothPhotoPreview = false
    @AppStorage("camera.rememberSetup") private var rememberSetup = true
    @AppStorage("camera.toolbarItems") private var toolbarItems = ToolbarItemChoice.initial
    @AppStorage("camera.pin1") private var pin1 = "Exposure"
    @AppStorage("camera.pin2") private var pin2 = "Timer"
    @AppStorage("camera.pin3") private var pin3 = "Shot styles"
    @AppStorage("camera.captureDetails") private var showCaptureDetails = false
    @State private var checkIndex = 0
    @State private var passedChecks: Set<Int> = []
    @State private var diagnosticsBaseline: UInt64?
    @State private var diagnosticsPeak: UInt64 = 0
    @State private var diagnosticsBatteryBaseline: Float?
    @State private var confirmDiscard = false
    @AppStorage("camera.showsGrid") private var showsGrid = true
    @State private var toolPath: [CameraToolPage] = []
    @State private var showsCaptureInfo = false
    @State private var showsZoom = false
    @State private var zoomDismissTask: Task<Void, Never>?
    @State private var lastZoomUpdate = Date.distantPast
    @State private var pinchStart: Double?
    @State private var pinchDeviceID: String?
    @AppStorage("camera.dualLayout") private var dualLayout = 0
    @AppStorage("camera.dualCorner") private var dualCorner = 3
    @AppStorage("camera.dualPositionX") private var companionX = -1.0
    @AppStorage("camera.dualPositionY") private var companionY = -1.0
    @AppStorage("camera.dualScale") private var companionScale = 0.38
    @GestureState private var companionDrag = CGSize.zero
    @GestureState private var companionMagnification: CGFloat = 1
    @GestureState private var companionResizeDelta: CGFloat = 0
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
        model.camera.depthEnabled || model.camera.eyeFocusEnabled || model.exposurePointOnly ||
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

    private func companionFrame(in area: CGRect, bounds: CGRect, translation: CGSize) -> CGRect {
        let image = dualImageFrames[1 - (largeDualIndex ?? 0)]
        let aspect = PreviewGeometry.isValid(image) ? image.width / image.height : (bounds.height >= bounds.width ? 0.75 : 4.0 / 3.0)
        return PreviewGeometry.companionFrame(in: area, aspect: aspect, scale: CGFloat(companionScale) * companionMagnification + companionResizeDelta,
                                               position: companionPosition, translation: translation)
    }
    private var headerHeight: CGFloat { controlsCollapsed ? 0 : measuredHeaderHeight }
    private var chromeVisible: Bool { !panelOpen && !controlsCollapsed }
    private var canCollapseControls: Bool { !panelOpen && !(model.panoramaRunning && model.panoramaMethod == .stitch) }
    private var panoramaStatusVisible: Bool {
        model.mode == .photo && model.panoramaSelected && (!controlsCollapsed || model.panoramaRunning)
    }
    private var visibleStatusMessage: String? {
        let advice = model.mode == .photo && model.modeAdvice != dismissedModeAdvice ? model.modeAdvice : nil
        guard let message = model.message ?? advice,
              message != dismissedStatus, !panoramaStatusVisible,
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
        if portraitDeck { return viewport.height < 530 }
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
            let insetFrame = expandedCompanion ? .zero : companionFrame(in: companionArea(in: bounds), bounds: bounds, translation: companionDrag)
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
    private var controlAnimation: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.2) }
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
                        let area = companionArea(in: bounds)
                        let insetFrame = companionFrame(in: area, bounds: bounds, translation: companionDrag)
                        ZStack(alignment: .topLeading) {
                            ForEach(0..<2, id: \.self) { index in
                                let inset = largeDualIndex != nil && largeDualIndex != index
                                let width = inset ? insetFrame.width : enlargedDualIndex == nil && landscape ? max(0, geometry.size.width - 4) / 2 : geometry.size.width
                                let height = enlargedDualIndex == nil ? (landscape ? geometry.size.height : max(0, geometry.size.height - 4) / 2) :
                                    inset ? insetFrame.height : geometry.size.height
                                dualViewfinder(zoomText(zoomState(index).value), index: index,
                                               topInset: !inset && (landscape || index == 0 || enlargedDualIndex != nil) ? dualTopInset - previewTopInset : 8,
                                               bottomInset: !inset && (landscape || index == 1 || enlargedDualIndex != nil) ? overlaidFooterHeight : 0,
                                               obscuredRect: !inset && !expandedCompanion && enlargedDualIndex != nil ? insetFrame : .zero)
                                    .allowsHitTesting(!inset)
                                    .accessibilityHidden(inset)
                                    .overlay {
                                        if inset { companionControls(index: index, area: area, bounds: bounds) }
                                    }
                                    .frame(width: width, height: height)
                                    .clipShape(RoundedRectangle(cornerRadius: inset ? 12 : 0))
                                    .overlay { RoundedRectangle(cornerRadius: inset ? 12 : 0).strokeBorder(.white.opacity(inset ? 0.25 : 0), lineWidth: 2).allowsHitTesting(false) }
                                    .offset(x: inset ? insetFrame.minX : enlargedDualIndex == nil && landscape ? CGFloat(index) * (width + 4) : 0,
                                            y: enlargedDualIndex == nil ? (landscape ? 0 : CGFloat(index) * (height + 4)) : inset ? insetFrame.minY : 0)
                                    .opacity(inset && expandedCompanion ? 0 : 1)
                                    .allowsHitTesting(!(inset && expandedCompanion))
                                    .accessibilityHidden(inset && expandedCompanion)
                                    .zIndex(inset ? 1 : 0)
                            }
                        }
                    }
                    .padding(.top, previewTopInset).padding(.bottom, previewBottomInset)
                    .allowsHitTesting(!panelOpen)
                    .accessibilityHidden(panelOpen)
                } else {
                    GuidedCameraPreview(guides: model.guides, engine: model.engine, onFocus: model.focus, fillView: false, aspectRatio: model.effectivePhotoAspect, allowsFocus: model.canConfigure && !panelOpen, showsFocusFeedback: model.canConfigure && !panelOpen, focusState: model.camera.focusStates.first ?? "Auto focus", exposureOnly: model.exposurePointOnly, showsGrid: showsGrid && !panelOpen, hidesGuides: panelOpen || spatialGuidesPaused, onImageFrame: { localImageFrame = $0 }, controlStripHeight: overlaidFooterHeight, topControlStripHeight: (separateControlBands ? 0 : headerHeight) + (brightnessTarget == -1 ? inlineBrightnessHeight : 0), focusExclusionRects: [zoomControlsFrame.offsetBy(dx: 0, dy: -previewTopInset)])
                        .accessibilityLabel("Camera viewfinder")
                        .simultaneousGesture(zoomGesture(nil))
                        .allowsHitTesting(!panelOpen)
                        .accessibilityHidden(panelOpen)
                        .padding(.top, previewTopInset)
                        .padding(.bottom, previewBottomInset)
                }
            }

            VStack(spacing: 12) {
                ZStack(alignment: .trailing) {
                    Color.clear.allowsHitTesting(false)
                    if !panelOpen && (model.permission != .authorized || (model.camera.message != nil && (!model.camera.running || model.camera.previewUnavailable))) {
                        cameraNotice.padding(.horizontal, 24).frame(maxWidth: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func cameraPresentation(landscape: Bool) -> some View {
        cameraPreviewContent(landscape: landscape)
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
                    Color.black.opacity(adjustingLiveImage ? 0 : 0.25).contentShape(Rectangle()).onTapGesture {
                        if !model.reviewingBurst { showsCaptureInfo = false; showsRecent = false }
                    }.accessibilityHidden(true)
                    Group {
                        if showsRecent, let recent = model.recent {
                            RecentCaptureLoader(model: model, close: { showsRecent = false }).id(recent.date)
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
            if chromeVisible {
                captureHUD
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
        .onChange(of: model.camera.dualEnabled) { _, _ in
            expandedCompanion = false
            selectedDualIndex = enlargedDualIndex ?? 0
            dismissControlHint(); showsZoom = false; zoomDismissTask?.cancel(); closeBrightness(); pinchStart = nil; pinchDeviceID = nil }
        .onChange(of: model.mode) { _, _ in dismissControlHint(); closeBrightness(); showsZoom = false; zoomDismissTask?.cancel(); pinchStart = nil; pinchDeviceID = nil }
        .onChange(of: model.panoramaSelected) { _, _ in dismissControlHint(); closeBrightness(); showsZoom = false; zoomDismissTask?.cancel(); pinchStart = nil; pinchDeviceID = nil }
        .onChange(of: model.effectivePhotoAspect) { _, _ in
            dismissControlHint(); closeBrightness(); showsZoom = false; zoomDismissTask?.cancel()
            pinchStart = nil; pinchDeviceID = nil
        }
        .onChange(of: viewport) { _, _ in dismissControlHint() }
        .onChange(of: model.panoramaRunning) { _, running in
            // Stitch needs its separate Finish and Undo actions within reach.
            if running && model.panoramaMethod == .stitch { setControlsCollapsed(false) }
        }
        .onChange(of: model.canConfigure) { _, ready in
            if !ready {
                showsZoom = false; zoomDismissTask?.cancel(); closeBrightness()
                pinchStart = nil; pinchDeviceID = nil
            }
        }
        .onChange(of: model.camera.selectedID) { _, _ in
            closeBrightness(); showsZoom = false; zoomDismissTask?.cancel()
            pinchStart = nil; pinchDeviceID = nil
        }
    }

    private func cameraLensInteraction(landscape: Bool) -> some View {
        cameraCaptureChanges(landscape: landscape)
        .onChange(of: showsZoom) { _, open in
            if open { closeBrightness() }
        }
        .onChange(of: enlargedDualIndex) { _, index in
            expandedCompanion = false
            if let index { selectedDualIndex = index }
            closeBrightness()
        }
        .onAppear { selectedDualIndex = largeDualIndex ?? 0 }
    }

    private func cameraInteraction(landscape: Bool) -> some View {
        cameraLensInteraction(landscape: landscape)
        .onChange(of: smoothPhotoPreview) { _, enabled in model.engine.setSmoothPhotoPreview(enabled) }
        .onChange(of: model.sceneAdvice) { _, _ in dismissedSceneAdvice = nil }
        .onChange(of: model.message) { _, _ in dismissedStatus = nil }
        .onChange(of: model.modeAdvice) { _, _ in dismissedModeAdvice = nil }
        .task(id: transitionLabel) {
            visibleTransition = nil
            guard let label = transitionLabel else { return }
            do { try await Task.sleep(nanoseconds: 180_000_000) } catch { return }
            guard !Task.isCancelled, transitionLabel == label else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { visibleTransition = label }
        }
        .onChange(of: panelOpen) { _, open in
            if open { dismissControlHint(); setControlsCollapsed(false); showsZoom = false; zoomDismissTask?.cancel(); closeBrightness() }
        }
    }

    private func cameraScreen(landscape: Bool) -> some View {
        cameraInteraction(landscape: landscape)
        .onDisappear { dismissControlHint(); zoomDismissTask?.cancel(); closeBrightness(); model.setActive(false) }
        .sheet(isPresented: Binding(get: { !panelOpen && ((showsZoom && compactZoomPresentation && pinchStart == nil) || (brightnessTarget != nil && compactBrightnessPresentation)) }, set: { open in
            if !open { showsZoom = false; zoomDismissTask?.cancel(); closeBrightness() }
        })) {
            ScrollView {
                if let target = brightnessTarget { brightnessAdjustment(target == -1 ? nil : target).padding(16) }
                else { zoomDial.frame(height: dialHeight).padding(16) }
            }
                .presentationDetents([.height((brightnessTarget != nil ? brightnessEditorHeight : dialHeight) + 32)])
                .presentationDragIndicator(.visible)
                .preferredColorScheme(.dark)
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
            model.engine.setSmoothPhotoPreview(smoothPhotoPreview)
            model.setActive(scenePhase == .active)
        }
        .onChange(of: scenePhase) {
            if scenePhase != .active { dismissControlHint(); closeBrightness(); showsZoom = false; zoomDismissTask?.cancel() }
            if $0 == .background { model.enteredBackground() }
            model.setActive($0 == .active)
        }
        .confirmationDialog("This capture may already be saved", isPresented: $confirmDuplicateSave, titleVisibility: .visible) {
            Button("Open Photos to check") {
                if let url = URL(string: "photos-redirect://") { UIApplication.shared.open(url) }
            }
            Button("Save another copy") { Task { await model.retrySave(confirmPossibleDuplicate: true) } }
            Button("Cancel", role: .cancel) { }
        } message: { Text("The previous save was interrupted before its result could be confirmed. Saving again may create a duplicate.") }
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
                guard !panelOpen else { return }
                selectedDualIndex = index
                model.focusDual(at: point, index: index, locked: locked)
            }, fillView: false, aspectRatio: model.effectivePhotoAspect, allowsFocus: !panelOpen && model.canConfigure, secondary: index == 1,
                showsFocusFeedback: !panelOpen && model.canConfigure && (model.exposurePointOnly || (model.camera.dualFocusSupported.indices.contains(index) && model.camera.dualFocusSupported[index])),
                focusState: model.camera.focusStates.indices.contains(index) ? model.camera.focusStates[index] : "Auto focus",
                exposureOnly: model.exposurePointOnly, showsGrid: showsGrid && !panelOpen,
                onImageFrame: { dualImageFrames[index] = $0 }, controlStripHeight: bottomInset,
                topControlStripHeight: topInset, focusExclusionRects: [controls])
                .background(.black)
                .simultaneousGesture(zoomGesture(index))
                .overlay(alignment: .topLeading) {
                    if chromeVisible && enlargedDualIndex == nil && selectedDualIndex == index && PreviewGeometry.isValid(visibleImage) {
                        Rectangle().strokeBorder(selection.opacity(0.8), lineWidth: 1)
                            .frame(width: visibleImage.width, height: visibleImage.height)
                            .offset(x: visibleImage.minX, y: visibleImage.minY)
                            .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if chromeVisible && PreviewGeometry.isValid(controls) {
                        VStack(spacing: 6) {
                            dualLensControls(title, index: index, compact: controls.width < 280)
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

    private func swapCompanion(_ index: Int) {
        showsZoom = false
        closeBrightness()
        expandedCompanion = false
        enlargedDualIndex = index
        selectedDualIndex = index
    }

    private func companionControls(index: Int, area: CGRect, bounds: CGRect) -> some View {
        let drag = DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .updating($companionDrag) { value, delta, _ in delta = value.translation }
            .onEnded { value in
                let frame = companionFrame(in: area, bounds: bounds, translation: value.translation)
                guard PreviewGeometry.isValid(frame) else { return }
                if area.width > frame.width { companionX = Double((frame.minX - area.minX) / (area.width - frame.width)) }
                if area.height > frame.height { companionY = Double((frame.minY - area.minY) / (area.height - frame.height)) }
            }
        let resize = MagnificationGesture()
            .updating($companionMagnification) { scale, value, _ in value = scale }
            .onEnded { scale in companionScale = min(0.62, max(0.30, companionScale * Double(scale))) }
        return ZStack(alignment: .bottomTrailing) {
            Color.clear.contentShape(Rectangle())
                .gesture(drag.exclusively(before: TapGesture().onEnded { swapCompanion(index) }))
                .simultaneousGesture(resize)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(dualLensName(index) + " floating preview")
                .accessibilityHint("Tap to swap cameras. Drag to move or pinch to resize.")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { swapCompanion(index) }
                .accessibilityAction(named: Text("Resize preview")) {
                    cycleCompanionSize()
                }
                .accessibilityAction(named: Text("Move to next corner")) {
                    dualCorner = (dualCorner + 1) % 4
                    companionX = -1; companionY = -1
                }
            if chromeVisible {
                Text(dualLensName(index)).font(.caption2.weight(.semibold)).lineLimit(1)
                    .padding(.horizontal, 6).padding(.vertical, 3).background(overlayColor, in: Capsule())
                    .padding(5).padding(.trailing, 38).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .allowsHitTesting(false).accessibilityHidden(true)
                ViewThatFits {
                    VStack(spacing: 0) {
                        HStack {
                            Spacer(minLength: 0)
                            Button { expandCompanion(index) } label: {
                                Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 44, height: 44)
                            }.accessibilityLabel("Expand " + dualLensName(index))
                        }
                        Spacer(minLength: 0)
                        HStack(spacing: 0) {
                            Button { swapCompanion(index) } label: {
                                Image(systemName: "arrow.up.arrow.down").frame(width: 44, height: 44)
                            }.accessibilityLabel("Make " + dualLensName(index) + " the large view")
                            Spacer(minLength: 0)
                            Image(systemName: "arrow.down.right")
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                                .gesture(companionResizeGesture(width: area.width))
                                .accessibilityLabel("Resize floating preview")
                                .accessibilityAddTraits(.isButton)
                                .accessibilityAction { cycleCompanionSize() }
                        }
                    }.frame(minWidth: 88, minHeight: 88)
                    Menu {
                        Button("Swap cameras") { swapCompanion(index) }
                        Button("Expand preview") { expandCompanion(index) }
                        Button("Resize preview") { cycleCompanionSize() }
                    } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }
                    .accessibilityLabel(dualLensName(index) + " preview controls")
                }
                .font(.caption.weight(.bold)).shadow(color: .black, radius: 2)
                .buttonStyle(.plain)
            }
        }
    }

    private func expandCompanion(_ index: Int) {
        selectedDualIndex = index
        closeBrightness(); showsZoom = false
        expandedCompanion = true
    }

    private func cycleCompanionSize() {
        companionScale = companionScale < 0.44 ? 0.50 : companionScale < 0.55 ? 0.62 : 0.32
    }

    private func companionResizeGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .updating($companionResizeDelta) { value, delta, _ in
                delta = value.translation.width / max(1, width)
            }
            .onEnded { value in
                companionScale = max(0.30, min(0.62, companionScale + Double(value.translation.width / max(1, width))))
            }
            .exclusively(before: TapGesture().onEnded { cycleCompanionSize() })
    }

    private func changePairedLayout(_ index: Int) {
        closeBrightness(); showsZoom = false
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
        selectedDualIndex = index
        if !expandedCompanion, enlargedDualIndex != nil { enlargedDualIndex = index }
        closeBrightness(); zoomDismissTask?.cancel(); showsZoom = true
    }

    private func lensChip(_ title: String, index: Int) -> some View {
        return HStack(spacing: 4) {
            Text(title + " · " + dualLensName(index)).lineLimit(1).minimumScaleFactor(0.7)
            Image(systemName: "chevron.down").font(.caption2)
        }
        .font(.caption.weight(.semibold)).padding(.horizontal, 10).frame(minWidth: 44, minHeight: 44)
        .foregroundStyle(selectedDualIndex == index ? selection : .white)
        .background(overlayColor, in: Capsule())
    }

    @ViewBuilder private func dualLensControls(_ title: String, index: Int, compact: Bool) -> some View {
        if compact {
            HStack {
                Menu {
                    Button("Zoom", systemImage: "plus.magnifyingglass") { openLensZoom(index) }
                    Button("Brightness", systemImage: "sun.max") { selectedDualIndex = index; openBrightness(index) }
                    if focusIsLocked(index) { Button("Unlock focus", systemImage: "lock.open") { model.unlockFocus(index) } }
                    Button(layoutActionTitle(index), systemImage: "arrow.up.left.and.arrow.down.right") { changePairedLayout(index) }
                } label: { lensChip(title, index: index) }
                    .accessibilityLabel("\(dualLensName(index)) controls, \(title)")
                Spacer(minLength: 0)
            }
        } else {
            HStack(spacing: 6) {
                Button { openLensZoom(index) } label: { lensChip(title, index: index) }
                    .buttonStyle(hintStyle(dualLensName(index) + " · fine zoom dial"))
                    .accessibilityLabel("\(dualLensName(index)) zoom, \(title)")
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
        closeBrightness()
        showsZoom = false
        zoomDismissTask?.cancel()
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
        showsZoom = false
        zoomDismissTask?.cancel()
        pinchStart = nil
        pinchDeviceID = nil
        withAnimation(controlAnimation) { controlsCollapsed = collapsed }
    }

    private func dismissControlHint() {
        controlHintDismissTask?.cancel()
        controlHint = nil
    }

    private func showControlHint(_ text: String) {
        controlHintDismissTask?.cancel()
        withAnimation(controlAnimation) { controlHint = text }
        guard !UIAccessibility.isVoiceOverRunning else { return }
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
        showsZoom = false
        zoomDismissTask?.cancel()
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
                    if !editing && !UIAccessibility.isVoiceOverRunning {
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

    private var cameraArrangementPicker: some View {
        Picker("Cameras", selection: Binding(get: { model.cameraArrangement }, set: model.chooseArrangement)) {
            ForEach(CameraArrangement.allCases, id: \.self) { choice in
                Label(choice.rawValue, systemImage: choice.symbol).tag(choice).disabled(!model.supportsArrangement(choice))
            }
        }
    }

    private var cameraCountSelector: some View {
        HStack(spacing: 0) {
            ForEach([CameraArrangement.single, .dual], id: \.self) { choice in
                let selected = model.cameraArrangement == choice
                Button { model.chooseArrangement(choice) } label: {
                    Group {
                        if textSize.isAccessibilitySize || viewport.width < 360 {
                            Image(systemName: choice.symbol).font(.system(size: 17, weight: .medium))
                        } else {
                            Text(choice.rawValue).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(selected ? Color.black : .white)
                    .background(selected ? selection : .clear, in: Capsule())
                    .contentShape(Rectangle())
                }.accessibilityLabel(choice.rawValue + " rear camera")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .disabled(!model.canConfigure || !model.camera.running || panelOpen || !model.supportsArrangement(choice))
            }
        }.buttonStyle(.plain).frame(maxWidth: 124).padding(3)
            .background(.white.opacity(0.12), in: Capsule())
    }

    private var selfieControl: some View {
        let destination = model.flipDestination
        return Button { model.chooseArrangement(destination) } label: {
            Image(systemName: "arrow.triangle.2.circlepath.camera").font(.title3)
                .frame(width: 44, height: 44)
                .foregroundStyle(model.cameraArrangement == .selfie ? selection : .white)
                .background(overlayColor, in: Circle())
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
                headerValueLabel("Flash", value: flashLabel, icon: model.controls.flash == .off ? "bolt.slash" : "bolt.fill")
                    .foregroundStyle(model.controls.flash == .off ? .white : selection)
            }.buttonStyle(hintStyle("Flash · cycle between Off, Auto and On"))
        }
    }

    private var spatialGuidesPaused: Bool {
        CameraStabilizationPolicy.pausesSpatialGuides(mode: model.camera.analysisMode,
            smoothingRequested: smoothPhotoPreview, previewStabilized: model.camera.previewStabilized)
    }

    private var smoothingLimited: Bool {
        guard model.mode == .video else { return smoothPhotoPreview && !smoothingActive }
        return model.videoStabilization != .off && (!model.camera.stabilized ||
            (model.videoStabilization == .smooth && !model.camera.stabilizationLabel.hasPrefix("High")))
    }

    private var smoothingActive: Bool {
        model.mode == .video ? model.camera.stabilized : model.camera.previewStabilized.contains(true)
    }

    private var smoothingState: String {
        // The selected video mode stays visible even when the current format cannot use it.
        if model.mode == .video { return model.videoStabilization.displayName }
        if smoothingActive {
            return model.camera.previewStabilized.allSatisfy { $0 } ? "On" : "Partial"
        }
        return smoothPhotoPreview ? "Limited" : "Off"
    }

    private var stabilizationValue: String {
        model.mode == .video && smoothingLimited ? "\(smoothingState) · Limited" : smoothingState
    }

    private var stabilizationTitle: String { model.mode == .video ? "Video stabilizer" : "Preview stabilizer" }

    private var smoothingExplanation: String {
        if model.mode == .video {
            return "Stabilize Video reduces shake in recordings. Selected \(smoothingState). Active: \(model.camera.stabilizationLabel). High may crop more and add delay."
        }
        return "Preview stabilization reduces shake in the live view. \(smoothingActive ? "The preview may crop. Saved photos keep their selected framing." : smoothPhotoPreview ? "Unavailable in this camera setup." : "Tap to turn it on.")"
    }

    private var smoothingControl: some View {
        Button {
            guard model.canConfigure && !panelOpen else { return }
            dismissControlHint()
            if model.mode == .video { model.cycleVideoStabilization() }
            else { smoothPhotoPreview.toggle() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "viewfinder")
                    .accessibilityHidden(true)
                if !(portraitDeck && model.mode == .photo && viewport.width < 380) {
                    Text("Stabilizer").fontWeight(.semibold)
                }
                Text(stabilizationValue)
                    .font(textSize.isAccessibilitySize ? .body : .caption2)
                    .foregroundStyle(.secondary)
            }
            .font(textSize.isAccessibilitySize ? .body : .caption)
            .padding(.horizontal, 9).padding(.vertical, 6)
            .foregroundStyle(smoothingActive ? selection : .white)
            .background(smoothingActive ? selection.opacity(0.16) : Color.white.opacity(0.10), in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }.buttonStyle(hintStyle(smoothingExplanation))
            .accessibilityLabel(stabilizationTitle)
            .accessibilityValue(model.mode == .video ? "\(smoothingState)\(smoothingLimited ? ", limited" : ""), active: \(model.camera.stabilizationLabel)" : smoothingState)
            .accessibilityHint(model.mode == .video ? "Cycles recording stabilization through Off, Auto, and High. Hold for details." : "Steadies the live preview. The preview may crop. Saved photos keep their framing. Hold for details.")
            .disabled(!model.canConfigure || panelOpen)
    }

    private var settingsControl: some View {
        Button { openTool() } label: {
            Image(systemName: "line.3.horizontal").font(.system(size: 19, weight: .medium))
                .frame(width: 44, height: 44)
                .foregroundStyle(.white).background(overlayColor, in: Capsule())
        }.accessibilityLabel("Camera controls")
            .buttonStyle(CameraControlHintStyle(message: "Customize toolbar", show: { _ in openTool(.toolbar) }, hide: dismissControlHint, holdAction: "Customize toolbar"))
            .accessibilityHint("Tap for all settings. Press and hold to customize the toolbar.")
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
            Text("Square · 1:1").tag(PhotoAspectRatio.square).disabled(model.camera.depthEnabled)
            Text("16:9").tag(PhotoAspectRatio.wide).disabled(model.camera.depthEnabled)
        }
    }

    @ViewBuilder private var headerFramingControl: some View {
        if model.mode == .photo && !model.panoramaSelected {
            Menu {
                photoAspectPicker
                Text(model.camera.depthEnabled ? "Depth keeps the original camera frame." : "\(originalAspectLabel) keeps the whole camera frame. 1:1 and 16:9 crop the image.")
            } label: {
                Text(photoAspectLabel).font(.caption.weight(.semibold)).monospacedDigit()
                    .frame(minWidth: 52, minHeight: 44).background(overlayColor, in: Capsule())
            }.accessibilityLabel("Photo aspect ratio")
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
            }.accessibilityLabel("Panorama method")
                .disabled(!model.canConfigure || model.panoramaRunning)
        }
    }

    private var selectedToolbarItems: [ToolbarItemChoice] {
        var seen = Set<ToolbarItemChoice>()
        return toolbarItems.split(separator: ",").compactMap { ToolbarItemChoice(rawValue: String($0)) }
            .filter { seen.insert($0).inserted }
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
        case .stabilizer: smoothingControl
        case .exposure:
            Button { openTool(.exposure) } label: {
                headerValueLabel("Exposure", value: exposureValue, icon: "sun.max")
            }
        case .grid:
            Button { showsGrid.toggle() } label: {
                headerValueLabel("Composition grid", value: showsGrid ? "On" : "Off", icon: "square.split.3x3")
            }
        }
    }

    private var captureHUD: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                ScrollView(.horizontal) {
                    HStack(spacing: 4) {
                        ForEach(selectedToolbarItems, id: \.self) { toolbarControl($0) }
                    }.fixedSize(horizontal: true, vertical: false)
                }.scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                settingsControl
            }
        }.disabled(!model.canConfigure).padding(.horizontal, 12)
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

    private var captureStatus: some View {
        VStack(spacing: 12) {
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
            if expandedCompanion && model.camera.dualEnabled && !controlsCollapsed {
                Button("Back to Dual", systemImage: "rectangle.on.rectangle") {
                    changePairedLayout(largeDualIndex ?? 0)
                }.font(.caption.weight(.semibold)).padding(.horizontal, 10).frame(minHeight: 44)
                    .background(overlayColor, in: Capsule()).buttonStyle(.plain)
            }
            if chromeVisible {
                if sceneHints, controlHint == nil, brightnessTarget == nil, !showsZoom,
                   !model.lowStorage, !model.camera.cooling, model.canConfigure, !model.panoramaSelected,
                   model.mode == .photo, model.message == nil, model.modeAdvice == nil, let advice = model.sceneAdvice, advice != dismissedSceneAdvice {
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
                    Button {
                        model.panoramaDirection = model.panoramaDirection == .right ? .left : .right
                    } label: {
                        HStack(spacing: 10) {
                            if model.panoramaDirection == .left { Image(systemName: "arrow.left") }
                            Image(systemName: "iphone").font(.title3)
                            Rectangle().fill(.white.opacity(0.5)).frame(height: 1)
                            Image(systemName: "pano").font(.title3)
                            if model.panoramaDirection == .right { Image(systemName: "arrow.right") }
                        }.padding(.horizontal, 12).frame(maxWidth: 280, minHeight: 44)
                            .background(overlayColor, in: Capsule()).contentShape(Capsule())
                    }.buttonStyle(.plain).disabled(model.panoramaRunning || !model.canConfigure)
                        .accessibilityLabel("Panorama direction: " + model.panoramaDirection.rawValue)
                        .accessibilityHint("Tap to reverse direction before capturing")
                    Text(model.message ?? model.modeAdvice ?? (model.panoramaRunning ? "Keep level · follow the arrow" : model.panoramaMethod == .sweep ? "Press shutter, then sweep · tap arrow to reverse" : "Capture overlapping photos · tap arrow to reverse"))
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
                    if model.lowStorage { Text("Low storage · free space before recording").font(.caption) }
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
            case .color, .manualFocus: return !model.camera.dualEnabled
            case .exposure, .details, .preferences: return true
            default: return false
            }
        }
    }

    private var menuShortcuts: some View {
        VStack(spacing: 0) {
            ForEach(visibleShortcuts, id: \.self) { page in
                settingsLink(page == .focus ? focusPageTitle : page.rawValue, icon: page.icon) { toolPath.append(page) }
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

    private func zoomGesture(_ index: Int?) -> some Gesture {
        MagnificationGesture().onChanged { scale in
            guard model.canConfigure else { return }
            if pinchStart == nil { pinchStart = zoomState(index).value; pinchDeviceID = zoomState(index).deviceID }
            if let index { selectedDualIndex = index }
            zoomDismissTask?.cancel()
            showsZoom = true
            guard Date().timeIntervalSince(lastZoomUpdate) > 0.05 else { return }
            lastZoomUpdate = Date()
            model.engine.setZoom((pinchStart ?? 1) * Double(scale), deviceID: pinchDeviceID ?? "", dualIndex: index)
        }.onEnded { scale in
            if model.canConfigure, let start = pinchStart, let id = pinchDeviceID {
                model.engine.setZoom(start * Double(scale), deviceID: id, dualIndex: index)
            }
            pinchStart = nil; pinchDeviceID = nil
            dismissZoomLater()
        }
    }

    private var zoomDial: some View {
        let index: Int? = model.camera.dualEnabled ? selectedDualIndex : nil
        let zoom = zoomState(index)
        return CameraZoomDial(value: zoom.value, minimum: zoom.minimum, maximum: zoom.maximum,
            stops: [zoom.minimum] + availableZoomChoices.map(\.value) + [zoom.maximum],
            title: index.map(dualLensName) ?? (model.selectedLens?.name ?? "Zoom"),
            background: overlayColor, selection: selection, enabled: model.canConfigure,
            changed: { value in
                guard model.canConfigure else { return }
                model.engine.setZoom(value, deviceID: zoom.deviceID, dualIndex: index)
            }, editing: { editing in
                zoomDismissTask?.cancel()
                if !editing { dismissZoomLater() }
            }, close: { showsZoom = false; zoomDismissTask?.cancel() })
            .id(zoom.deviceID).frame(height: dialHeight)
    }

    private func dismissZoomLater() {
        zoomDismissTask?.cancel()
        guard !UIAccessibility.isVoiceOverRunning else { return }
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
        return stops.filter { model.mode != .video || ($0.value >= zoom.minimum && $0.value <= zoom.maximum) }
    }

    private var deckZoom: CameraZoom { zoomState(model.camera.dualEnabled ? selectedDualIndex : nil) }

    @ViewBuilder private func zoomChoices(_ choices: [ZoomShortcut]) -> some View {
        let zoom = deckZoom
        let selectedID = choices.first {
            (model.mode == .video || $0.lens.id == zoom.deviceID) && $0.matches(zoom.value)
        }?.id
        ForEach(choices) { choice in
            let selected = choice.id == selectedID
            Button {
                if selected { zoomDismissTask?.cancel(); showsZoom = true }
                else if model.camera.dualEnabled {
                    guard let index = model.camera.zooms.firstIndex(where: { $0.deviceID == choice.lens.id }), index < 2 else { return }
                    if let large = largeDualIndex, large != index { swapCompanion(index) }
                    else { selectedDualIndex = index }
                    model.engine.setZoom(choice.value, deviceID: choice.lens.id, dualIndex: index, animated: !reduceMotion)
                } else { model.selectZoom(choice) }
            } label: {
                Text(zoomText(choice.value))
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                    .frame(minWidth: 44, minHeight: 44)
                    .foregroundStyle(selected ? selection : .white)
                    .background(selected ? selection.opacity(0.2) : .clear, in: Capsule()).contentShape(Capsule())
            }.accessibilityLabel("\(zoomText(choice.value)) zoom")
                .buttonStyle(hintStyle("\(zoomText(choice.value)) · select this perspective"))
                .accessibilityHint(selected ? "Opens the fine zoom dial" : model.mode == .video ? "Zooms the current camera" : "Selects this photo perspective. Tap again for the fine zoom dial.")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .disabled(model.mode == .video || model.camera.dualEnabled ? !model.canConfigure || !model.camera.running : !model.canSwitch)
        }
        if selectedID == nil && deckZoom.maximum > deckZoom.minimum {
            Button { zoomDismissTask?.cancel(); showsZoom = true } label: {
                Text(zoomText(deckZoom.value)).font(.subheadline.weight(.semibold)).monospacedDigit()
                    .frame(minWidth: 44, minHeight: 44).foregroundStyle(selection)
            }.accessibilityLabel("Fine zoom").accessibilityValue(zoomText(deckZoom.value))
                .accessibilityHint("Opens the fine zoom dial")
        }
    }

    private func lensSelector() -> some View {
        let choices = availableZoomChoices
        return Group {
            if (model.camera.dualEnabled || model.selectedLens?.isFront == false) && !choices.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { zoomChoices(choices) }.fixedSize(horizontal: true, vertical: false)
                    if portraitDeck {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 48), spacing: 2)], spacing: 2) { zoomChoices(choices) }
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 4) { zoomChoices(choices) } }
                    }
                }
            } else {
                Button { zoomDismissTask?.cancel(); showsZoom = true } label: {
                    Text(zoomText(deckZoom.value)).font(.subheadline.weight(.semibold)).monospacedDigit()
                        .frame(minWidth: 52, minHeight: 44)
                }.accessibilityLabel("Zoom").accessibilityValue(zoomText(deckZoom.value))
                    .accessibilityHint("Opens the fine zoom dial")
                    .disabled(deckZoom.maximum <= deckZoom.minimum || !model.camera.running)
            }
        }.buttonStyle(.plain).disabled(!model.canConfigure)
            .padding(.horizontal, 4).background(overlayColor, in: RoundedRectangle(cornerRadius: 22))
    }

    private var cameraNotice: some View {
        VStack(spacing: 16) {
            Image(systemName: "camera").font(.largeTitle)
            if model.permission == .authorized {
                Text(model.camera.message ?? "Camera unavailable.")
                Button("Retry camera") { model.engine.restartPreview() }.disabled(model.busy || model.camera.recording)
            } else {
                Text("Camera access lets you preview and take photos on this iPhone.")
                if model.permission == .notDetermined {
                    Button("Enable camera") { Task { await model.requestCamera() } }
                } else if model.permission == .restricted {
                    Text("Camera access is restricted on this device.")
                } else {
                    Button("Open Settings", action: openSettings)
                }
            }
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .background(menuBackground, in: RoundedRectangle(cornerRadius: 12))
    }

    private var viewfinderControls: some View {
        Group {
            if showsZoom && !compactZoomPresentation { zoomDial.transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .bottom))) }
            else {
                HStack(spacing: 4) {
                    lensSelector()
                    if !model.camera.dualEnabled { focusLockControl(nil); brightnessControl(nil) }
                }.transition(.opacity)
            }
        }.disabled(panelOpen).foregroundStyle(.white)
            .padding(.horizontal, 4).contentShape(Rectangle()).onTapGesture {}
    }

    private var controlVisibilityButton: some View {
        Button { setControlsCollapsed(!controlsCollapsed) } label: {
            Group {
                if controlsCollapsed { Label("Controls", systemImage: "slider.horizontal.3") }
                else { Image(systemName: "eye.slash").font(.system(size: 16)) }
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8).frame(minWidth: 44, minHeight: 44)
            .background(controlsCollapsed ? overlayColor : .clear, in: Capsule())
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel(controlsCollapsed ? "Show camera controls" : "Hide camera controls")
            .accessibilityHint(canCollapseControls ? "Swipe down to hide controls; swipe up or tap Controls to restore" : "Finish or stop Stitch before hiding its controls")
            .disabled(!controlsCollapsed && !canCollapseControls)
    }

    private var chromeSwipe: some Gesture {
        DragGesture(minimumDistance: 16).onEnded { gesture in
            let collapsed = CameraChromePolicy.collapsed(after: gesture.translation, current: controlsCollapsed, canCollapse: canCollapseControls)
            if collapsed != controlsCollapsed { setControlsCollapsed(collapsed) }
        }
    }

    private static let modes = [(title: "Photo", icon: "camera"), (title: "Pano", icon: "pano"), (title: "Video", icon: "video")]
    private var selectedModeIndex: Int { model.mode == .video ? 2 : (model.panoramaSelected ? 1 : 0) }

    private func captureModePicker(landscape: Bool) -> some View {
        HStack(spacing: 4) {
            HStack(spacing: 0) {
                ForEach(Self.modes.indices, id: \.self) { index in
                    let selected = index == selectedModeIndex
                    let item = Self.modes[index]
                    Button { model.chooseCaptureMode(index) } label: {
                        HStack(spacing: 5) {
                            if landscape || textSize.isAccessibilitySize || viewport.width >= 380 {
                                Image(systemName: item.icon).font(.system(size: 15, weight: .medium))
                            }
                            if !landscape && !textSize.isAccessibilitySize {
                                Text(item.title).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(selected ? selection : .white)
                        .background(selected ? selection.opacity(0.16) : .clear, in: Capsule())
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityLabel(index == 1 ? "Panorama" : item.title)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .disabled(!model.canConfigure)
                }
            }
            controlVisibilityButton
        }
        .padding(.horizontal, 4)
        .simultaneousGesture(chromeSwipe)
    }

    private var libraryControl: some View {
        Button {
            if model.recent != nil { showsCaptureInfo = false; showsRecent = true }
            else { openPhotos() }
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
        .accessibilityLabel(model.recent == nil ? "Open Photos" : "Review last saved capture")
        .buttonStyle(hintStyle(model.recent == nil ? "Open your Photos library" : "Review your last saved capture"))
        .disabled(!model.canConfigure)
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
        .accessibilityLabel(shutterLabel)
        .accessibilityValue(model.shutterStatus)
        .disabled(!model.canShutter)
        .opacity(model.canShutter ? 1 : 0.4)
    }

    private var shutterLabel: String {
        if model.countdown > 0 { return "Cancel timer" }
        if model.panoramaRunning { return model.panoramaMethod == .sweep ? "Finish panorama" : "Add panorama photo" }
        if model.mode == .photo { return model.panoramaSelected ? "Start panorama" : "Take photo" }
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

    private func headerValueLabel(_ title: String, value: String, icon: String) -> some View {
        VStack(spacing: 2) {
            Image(systemName: icon).font(.body)
            Text(value).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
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
            headerValueLabel("Timer", value: model.timerSeconds == 0 ? "Off" : "\(model.timerSeconds)s", icon: "timer")
        }.disabled(!model.canConfigure || panelOpen)
    }

    private var shotStyleLabel: String {
        if model.captureStyle == "Night" { return "Night" }
        if model.camera.dualEnabled { return model.camera.dualMode.rawValue }
        if model.burstEnabled && model.captureStyle == "Auto" { return "Best Shot" }
        return model.captureStyle
    }

    private var shotStyleControl: some View {
        Button { openTool(.shoot) } label: {
            headerValueLabel("Shot style", value: shotStyleLabel, icon: "camera.filters")
        }.disabled(!model.canConfigure || panelOpen)
    }

    private func captureControls(landscape: Bool) -> some View {
        let layout = landscape && !textSize.isAccessibilitySize ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 2))
        let stitching = model.panoramaRunning && model.panoramaMethod == .stitch
        return layout {
            if controlsCollapsed && textSize.isAccessibilitySize {
                controlVisibilityButton.simultaneousGesture(chromeSwipe)
            }
            if portraitDeck && !controlsCollapsed && !panelOpen { viewfinderControls }
            if !controlsCollapsed && !(portraitDeck && chromeVisible && showsZoom && !compactZoomPresentation) { captureModePicker(landscape: landscape) }
            HStack(spacing: 0) {
                if !controlsCollapsed {
                    Group {
                        if stitching {
                            Button { model.undoPanorama() } label: {
                                Label("Undo", systemImage: "arrow.uturn.backward")
                                    .font(.caption.weight(.semibold)).frame(minWidth: 60, minHeight: 48)
                            }.disabled(!model.canUndoPanorama)
                                .accessibilityLabel("Remove last panorama photo")
                        } else { libraryControl }
                    }.frame(maxWidth: .infinity)
                }
                shutterControl
                if !controlsCollapsed {
                    Group {
                        if stitching { stitchFinishControl.font(.caption.weight(.semibold)).frame(minWidth: 60, minHeight: 48) }
                        else if model.mode == .photo {
                            VStack(spacing: 4) {
                                cameraCountSelector
                                selfieControl
                            }
                        }
                        else { Color.clear.frame(width: 44, height: 44).accessibilityHidden(true) }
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
        Button("Settings", action: openSettings)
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
        if textSize.isAccessibilitySize { return .infinity }
        if showsRecent && model.recent?.isVideo == true { return 400 }
        if portraitDeck && adjustingLiveImage {
            return min(390, max(240, viewport.height * 0.46))
        }
        return .infinity
    }

    private var captureInfo: some View {
        VStack(spacing: 0) {
            HStack {
                if !toolPath.isEmpty {
                    Button { toolPath.removeLast() } label: {
                        Image(systemName: "chevron.left").frame(width: 44, height: 44)
                    }.accessibilityLabel("Back")
                }
                Text(toolPath.last == .focus ? focusPageTitle : (toolPath.last?.rawValue ?? "Camera controls")).font(.headline)
                    .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
                Spacer()
                if toolPath.last == .toolbar {
                    Button("Done") { showsCaptureInfo = false }.frame(minWidth: 44, minHeight: 44)
                } else {
                Button { showHelp.toggle() } label: {
                    Image(systemName: showHelp ? "info.circle.fill" : "info.circle").frame(width: 44, height: 44)
                }.accessibilityLabel(showHelp ? "Hide tool explanations" : "Show tool explanations")
                Button { withAnimation(controlAnimation) { showsCaptureInfo = false } } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }.accessibilityLabel("Close camera tools")
                }
            }.padding(.horizontal, 12).fixedSize(horizontal: false, vertical: true)
            toolPage(toolPath.last ?? .captureSettings)
        }
        .background(menuBackground, in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.15), lineWidth: 1).allowsHitTesting(false) }
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var dualTargetPicker: some View {
        Picker("Adjust camera", selection: Binding(get: { selectedDualIndex }, set: { index in
            if let large = largeDualIndex, large != index { swapCompanion(index) }
            else { selectedDualIndex = index }
        })) {
            Text(dualLensName(0)).tag(0)
            Text(dualLensName(1)).tag(1)
        }.pickerStyle(.segmented).padding(.vertical, 6)
            .disabled(!model.canConfigure)
    }

    private func settingsLink(_ title: String, icon: String, value: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).frame(width: 24).foregroundStyle(selection)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.callout)
                    if let value { Text(value).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .padding(.vertical, 4).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityElement(children: .combine)
    }

    private var visualModePicker: some View {
        let selected = selectedModeIndex
        return HStack(spacing: 4) {
            ForEach(Self.modes.indices, id: \.self) { index in
                Button { model.chooseCaptureMode(index) } label: {
                    VStack(spacing: 5) {
                        Image(systemName: Self.modes[index].icon).font(.title3)
                        Text(Self.modes[index].title).font(.caption.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .foregroundStyle(index == selected ? Color.black : .white)
                    .background(index == selected ? selection : .clear, in: RoundedRectangle(cornerRadius: 10))
                }.accessibilityLabel(index == 1 ? "Panorama" : Self.modes[index].title)
                    .accessibilityAddTraits(index == selected ? .isSelected : [])
            }
        }.padding(4).background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
            .buttonStyle(.plain).accessibilityElement(children: .contain).accessibilityLabel("Capture mode")
    }

    private func shootingTile(_ title: String, icon: String, value: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.title3).foregroundStyle(selection).frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
            }
            Spacer(minLength: 0)
        }
        .padding(10).frame(maxWidth: .infinity, minHeight: 62)
        .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle()).accessibilityElement(children: .combine)
    }

    private var shootingTiles: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: textSize.isAccessibilitySize ? 240 : 132), spacing: 8)], spacing: 8) {
            Menu {
                cameraArrangementPicker
            } label: { shootingTile("Cameras", icon: model.cameraArrangement.symbol, value: model.cameraArrangement.rawValue) }
            Button { toolPath.append(.timer) } label: {
                shootingTile("Timer", icon: "timer", value: model.timerSeconds == 0 ? "Off" : "\(model.timerSeconds)s")
            }
            if model.panoramaSelected {
                Button { toolPath.append(.panorama) } label: {
                    shootingTile("Panorama", icon: "pano", value: model.panoramaMethod.rawValue)
                }
            } else {
                Button { toolPath.append(.shoot) } label: {
                    shootingTile("Shot style", icon: "camera.filters", value: shotStyleLabel)
                }
                if model.canUseFlash {
                    Menu {
                        Picker("Flash", selection: model.controlBinding.flash) {
                            Text("Off").tag(AVCaptureDevice.FlashMode.off)
                            Text("Auto").tag(AVCaptureDevice.FlashMode.auto)
                            Text("On").tag(AVCaptureDevice.FlashMode.on)
                        }
                    } label: {
                        shootingTile("Flash", icon: model.controls.flash == .off ? "bolt.slash" : "bolt.fill", value: flashLabel)
                    }
                }
            }
        }.buttonStyle(.plain)
    }

    private var framingTiles: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: textSize.isAccessibilitySize ? 240 : 132), spacing: 8)], spacing: 8) {
            Menu {
                Picker("Dual layout", selection: Binding(get: { enlargedDualIndex != nil }, set: { floating in
                    expandedCompanion = false
                    enlargedDualIndex = floating ? selectedDualIndex : nil
                })) {
                    Text("Viewfinder").tag(true)
                    Text("Control deck").tag(false)
                }
            } label: {
                shootingTile("Dual layout", icon: "rectangle.on.rectangle", value: enlargedDualIndex != nil ? "Viewfinder" : "Control deck")
            }.accessibilityHint("Sets the arrangement of the two previews in Dual mode.")
                .disabled(!model.canConfigure || !model.camera.dualAvailable)
            Toggle(isOn: $showsGrid) {
                shootingTile("Framing grid", icon: "square.split.3x3", value: showsGrid ? "On" : "Off")
            }.toggleStyle(.button)
            if model.mode == .video {
                Button(action: model.cycleVideoStabilization) {
                    shootingTile("Video stabilization", icon: "viewfinder", value: stabilizationValue)
                }.disabled(!model.canConfigure)
            } else {
                Toggle(isOn: $smoothPhotoPreview) {
                    shootingTile("Preview stabilization", icon: "viewfinder", value: smoothingState)
                }.toggleStyle(.button).disabled(!model.canConfigure)
            }
        }.buttonStyle(.plain)
    }

    private var supportsDepthTools: Bool { !model.camera.dualEnabled && !model.panoramaSelected }
    private var focusPageTitle: String { supportsDepthTools ? "Focus & depth" : "Focus & metering" }

    @ViewBuilder private func toolPage(_ page: CameraToolPage) -> some View {
        Group {
            switch page {
            case .toolbar: toolbarEditor
            case .captureSettings:
                CompactToolLayout {
                    CameraSettingsSection("Camera") {
                        visualModePicker
                        let index: Int? = model.camera.dualEnabled ? selectedDualIndex : nil
                        if model.camera.dualEnabled {
                            dualTargetPicker
                        }
                        let zoom = zoomState(index)
                        if zoom.maximum > zoom.minimum {
                            LabeledContent {
                                Text(zoomText(zoom.value)).monospacedDigit()
                            } label: {
                                Label(index.map { dualLensName($0) + " zoom" } ?? "Zoom", systemImage: "plus.magnifyingglass")
                            }.padding(.top, 10)
                            Slider(value: Binding(get: { zoom.value }, set: { value in
                                model.engine.setZoom(value, deviceID: zoom.deviceID, dualIndex: index)
                            }), in: zoom.minimum...zoom.maximum)
                                .accessibilityLabel(index.map { dualLensName($0) + " zoom" } ?? "Zoom").accessibilityValue(zoomText(zoom.value))
                        }
                        if focusIsLocked(index) {
                            Button("Unlock focus") { model.unlockFocus(index) }
                        }
                    }.disabled(!model.canConfigure)
                    CameraSettingsSection("Framing") {
                        framingTiles
                        if showHelp { Text(smoothingExplanation).font(.footnote).foregroundStyle(.secondary) }
                        if model.mode == .photo {
                            settingsLink(focusPageTitle, icon: "viewfinder") { toolPath.append(.focus) }
                        }
                        if model.mode == .photo && !model.camera.dualEnabled {
                            settingsLink("Guides", icon: "waveform.path", value: model.camera.analysisMode + (spatialGuidesPaused ? " · Paused" : "")) { toolPath.append(.guides) }
                        }
                    }
                    if model.mode == .photo {
                        CameraSettingsSection("Shooting") {
                            shootingTiles
                        }.disabled(!model.canConfigure)
                    }
                    if model.mode == .video || !model.panoramaSelected {
                        CameraSettingsSection("Format") {
                            if model.mode == .video {
                                settingsLink("Video quality", icon: "video", value: model.camera.videoLabel) { toolPath.append(.video) }
                            } else {
                                photoAspectPicker.pickerStyle(.menu).frame(minHeight: 48)
                            }
                        }.disabled(!model.canConfigure)
                    }
                    CameraSettingsSection("Image adjustments") {
                        settingsLink("Exposure", icon: "sun.max", value: exposureSummary) { toolPath.append(.exposure) }
                        if !model.camera.dualEnabled {
                            settingsLink("White balance", icon: "paintpalette", value: model.controls.automaticWhiteBalance ? "Auto" : "Manual") { toolPath.append(.color) }
                            settingsLink("Focus", icon: "viewfinder", value: model.controls.automaticFocus ? "Auto" : "Manual") { toolPath.append(.manualFocus) }
                        }
                    }.disabled(!model.canConfigure)
                    if model.mode == .photo && !model.camera.dualEnabled && !model.panoramaSelected {
                        settingsLink("Long exposure", icon: "sparkles", value: model.captureStyle == "Long Exposure" ? "On" : "Off") { toolPath.append(.longExposure) }
                            .disabled(!model.canConfigure)
                    }
                    if quickAccess && showQuickControls && !visibleShortcuts.isEmpty {
                        CameraSettingsSection("Shortcuts") { menuShortcuts }
                    }
                    CameraSettingsSection("App") {
                        settingsLink("App settings", icon: "gearshape") { toolPath.append(.preferences) }
                        settingsLink("Capture info", icon: "info.circle") { toolPath.append(.details) }
                        if hasAdjustments {
                            Button("Reset camera controls", action: model.resetControls).frame(minHeight: 48)
                                .disabled(!model.canConfigure)
                        }
                    }
                }
            case .panorama:
                CompactToolLayout {
                    Text(model.camera.dualEnabled ? "Two perspectives, one panorama session" : "Choose how to capture").font(.headline)
                    Picker("Panorama method", selection: $model.panoramaMethod) {
                        ForEach(PanoramaMethod.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                    Picker("Sweep direction", selection: $model.panoramaDirection) {
                        ForEach(PanoramaDirection.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                    Text(model.panoramaMethod.instructions)
                    Text("Beta: saves JPEG panoramas separately for each lens. Capture is limited to 36 photos (45 seconds for Sweep, 3 minutes for Stitch); stitching runs one lens at a time afterward. Up to 32 MP per result, depending on sweep and cropping. Not a 360° capture. Moving subjects, close objects and large turns may show seams.").font(.caption)
                    Text("Accepted shots stay on this iPhone until saved or discarded. In Dual, a failed view keeps a reference photo while the successful panorama is retained.").font(.caption)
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
                    Button("Focus & exposure") { toolPath.append(.exposure) }
                    Button("Use long exposure") { model.enableLongExposure(); showsCaptureInfo = false }
                        .buttonStyle(.borderedProminent).foregroundStyle(.black)
                        .disabled(!model.canConfigure || model.camera.dualEnabled || model.mode != .photo || model.panoramaSelected)
                }
            case .rescue:
                PhotoRescueView()
            case .gallery: CameraDesignGallery()
            case .guides:
                CompactToolLayout {
                    Picker("Viewfinder guide", selection: Binding(get: { model.camera.analysisMode }, set: { model.engine.setAnalysis($0) })) {
                        Text("Off").tag("Off"); Text("Peaking").tag("Peaking")
                        Text("Highlights").tag("Highlights"); Text("Histogram").tag("Histogram")
                    }.pickerStyle(.segmented).disabled(!model.canConfigure || model.camera.dualEnabled || model.mode == .video)
                    Text(model.camera.dualEnabled || model.mode == .video ? "Guides need single-camera Photo mode. Switch to Photo and turn off Dual Shot." : "Peaking marks strong edges; highlights mark near-white preview areas. These are approximate guides, not a guarantee of focus or clipping in the saved photo.").font(.footnote)
                    if spatialGuidesPaused {
                        Text("\(model.camera.analysisMode) is paused. Turn off preview stabilization to use it, or choose Histogram.").font(.footnote)
                    }
                    Text("Peaking and highlight guides pause while preview stabilization is on. Histogram remains available.").font(.footnote)
                    Text("Use one guide at a time. Guides turn off eye focus. If your iPhone gets too warm, both turn off. Guides stay out of saved photos.").font(.footnote)
                }
            case .exposure, .color, .manualFocus:
                CompactToolLayout {
                    if model.camera.dualEnabled && page == .exposure {
                        let index = selectedDualIndex
                        dualTargetPicker
                        Text(dualLensName(index) + " brightness")
                            .foregroundStyle(selection)
                        Slider(value: Binding(get: { model.dualBrightness[index] }, set: { model.setDualBrightness($0, index: index) }), in: -2...2, step: 0.1)
                            .accessibilityLabel(dualLensName(index) + " brightness")
                        Text(String(format: "%+.1f EV", model.dualBrightness[index])).monospacedDigit()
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
        .navigationTitle(page.rawValue).navigationBarTitleDisplayMode(.inline)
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
                Toggle("Night · Beta", isOn: Binding(get: { model.captureStyle == "Night" }, set: model.setNightEnabled))
                    .disabled(!model.canConfigure)
                if model.captureStyle == "Night" {
                    Text("Hold still. Reference originals are saved too.").font(.footnote)
                    if showHelp { Text("Three sequential pairs, aligned separately per lens. Up to 12 MP per frame.").font(.footnote) }
                } else {
                Picker("Dual Shot capture", selection: Binding(get: { model.camera.dualMode }, set: { model.setDualMode($0) })) {
                    ForEach(DualShotMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).disabled(!model.canConfigure)
                Text(model.camera.dualMode == .fast ? "For moving subjects and quick moments." : "For still scenes. Hold still until both photos finish.")
                    .font(.footnote)
                if showHelp { Text(model.camera.dualMode == .fast ? "Up to 12 MP per view." : "Photos are taken in sequence. Up to 48 MP where supported.").font(.footnote) }
                Text(model.camera.resolution).font(.caption).monospacedDigit()
                }
            } else {
            if model.mode == .video {
                Text("Selecting a style switches to its compatible Photo setup.").font(.footnote)
            }
            featureButton("Automatic", icon: "camera", detail: "Everyday photos with automatic settings") { useTool(.automatic) }
            featureButton("Action burst", icon: "figure.run", detail: "Fast shutter and 3 photos. Needs good light.") { useTool(.action) }
            featureButton("Night · Beta", icon: "moon", detail: "Align matching frames; preserve a reference original. Best for still scenes.") { useTool(.night) }
            featureButton("Best Shot", icon: "square.stack", detail: "Take 3 photos, then choose your favorite") { useTool(.burst) }
            }
        case .focus:
            Picker("Tap adjusts", selection: $model.exposurePointOnly) {
                Text("Focus").tag(false); Text("Brightness").tag(true)
            }.pickerStyle(.segmented)
            if showHelp { Text("Focus and brightness use separate points. Hold to request a focus lock; the label confirms when the lens is locked, not whether your subject is sharp.").font(.footnote) }
            Button(model.camera.dualEnabled ? "Reset both cameras’ focus & metering" : "Reset focus & metering") {
                model.resetFocusAndMetering()
            }.buttonStyle(.bordered).disabled(!model.canConfigure)
                .accessibilityHint("Restores autofocus and centers automatic metering. Keeps framing, manual exposure, white balance and shot style.")
            if supportsDepthTools {
                featureButton(model.camera.eyeFocusEnabled ? "Turn off eye focus" : "Eye focus · Beta", icon: "eye", detail: "Follows an eye on the largest face in rear Photo mode.") {
                    if model.camera.eyeFocusEnabled { model.setEyeFocus(false) } else { useTool(.eye) }
                }
                if model.camera.lenses.contains(where: { $0.name == "Depth" || $0.name == "Front Depth" }) {
                    featureButton(model.camera.depthEnabled ? "Turn off depth" : "Depth capture", icon: "square.3.layers.3d", detail: "Switches to a depth-capable camera. Saves depth without adding blur.") {
                        if model.camera.depthEnabled { model.engine.setDepthEnabled(false) } else { useTool(.depth) }
                    }
                }
            }
        case .timer:
            Text("Give yourself time to get in the photo.").foregroundStyle(.secondary)
            Picker("Shutter delay", selection: $model.timerSeconds) {
                Text("Off").tag(0); Text("3 sec").tag(3); Text("10 sec").tag(10)
            }.pickerStyle(.segmented)
            Text("Tap the shutter again to cancel. The timer turns off after one shot or when you leave the app during the countdown.").font(.footnote)
            Button("Ready") { showsCaptureInfo = false }.buttonStyle(.borderedProminent).foregroundStyle(.black)
        case .video:
            VideoQualityControls(model: model)
        case .shortcuts:
            Toggle("Menu shortcuts", isOn: menuShortcutsEnabled)
            if quickAccess && showQuickControls {
            shortcutPicker("First", selection: $pin1, excluding: [pin2, pin3])
            shortcutPicker("Second", selection: $pin2, excluding: [pin1, pin3])
            shortcutPicker("Third", selection: $pin3, excluding: [pin1, pin2])
            }
            Text("Choose three tools for the Shortcuts section in Camera controls.").font(.footnote)
        case .checks:
            Text("iPhone beta checks").font(.headline)
            Button("Restart camera preview") { model.engine.restartPreview() }
                .frame(minHeight: 44).disabled(!model.canConfigure || model.camera.recording)
            Text("Use if the image has frozen. Restart is unavailable during capture or recording.").font(.caption)
            DeviceDiagnosticsView(peak: $diagnosticsPeak, baseline: $diagnosticsBaseline, batteryBaseline: $diagnosticsBatteryBaseline)
            if let value = model.lastCaptureMilliseconds { Text("Last capture processing: \(value) ms").font(.caption) }
            if let value = model.lastSaveMilliseconds { Text("Last save: \(value) ms").font(.caption) }
            Text("Timings stay on this device for this session. Capture processing is not shutter lag; memory and responsiveness need device profiling.").font(.caption)
            Text("\(passedChecks.count) of \(deviceChecks.count) marked passed this session").font(.caption)
            Text(deviceChecks[checkIndex]).fixedSize(horizontal: false, vertical: true)
            Button("Mark passed and next") {
                passedChecks.insert(checkIndex)
                checkIndex = (checkIndex + 1) % deviceChecks.count
            }.buttonStyle(.borderedProminent).foregroundStyle(.black)
            Button("Not passed / skip") {
                passedChecks.remove(checkIndex)
                checkIndex = (checkIndex + 1) % deviceChecks.count
            }.buttonStyle(.bordered)
            Button("Reset checklist") { passedChecks = []; checkIndex = 0 }
            Text("Mark a check only after testing it. No results are uploaded.").font(.footnote)
        case .preferences:
            CameraSettingsSection("Viewfinder") {
                Toggle("Rotate layout", isOn: $adaptiveLayout).frame(minHeight: 48)
                Toggle("Low-light hints", isOn: $sceneHints).frame(minHeight: 48)
            }
            CameraSettingsSection("Capture") {
                Toggle("Capture vibrations", isOn: $model.haptics).frame(minHeight: 48)
                Toggle("Remember controls", isOn: $rememberSetup).frame(minHeight: 48)
                Text("Quality starts at the highest supported preset on each launch. Recording never resumes automatically.").font(.caption).foregroundStyle(.secondary)
            }
            CameraSettingsSection("Layout & shortcuts") {
                Picker("Floating preview corner", selection: Binding(get: { companionX >= 0 || companionY >= 0 ? -1 : dualCorner }, set: { corner in
                    dualCorner = corner; companionX = -1; companionY = -1
                })) {
                    if companionX >= 0 || companionY >= 0 { Text("Custom").tag(-1).disabled(true) }
                    Text("Top left").tag(0); Text("Top right").tag(1)
                    Text("Bottom left").tag(2); Text("Bottom right").tag(3)
                }.pickerStyle(.menu).frame(minHeight: 48)
                settingsLink("Camera shortcuts", icon: "pin") { toolPath.append(.shortcuts) }
            }
            CameraSettingsSection("History & support") {
                Toggle("Photo details", isOn: $showCaptureDetails).frame(minHeight: 48)
                Button("Clear recent preview") { Task { await model.clearRecent() } }.frame(minHeight: 48)
                    .disabled(model.recent == nil || !model.canConfigure)
                Text("Photos and unsaved captures are kept.").font(.caption).foregroundStyle(.secondary)
                settingsLink("Device health & testing", icon: "checklist") { toolPath.append(.checks) }
            }
        case .details:
            LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown")
            LabeledContent("Build", value: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "Unknown")
            Text("\(originalAspectLabel) is the original photo ratio: the whole camera frame, without cropping. 1:1 and 16:9 preview the crop that will be saved. Ratios are named with the longer side first in either orientation. Video uses its recording format; panoramas keep their own framing.").font(.caption)
            Text("Zoom shortcuts follow this phone’s lenses and reported sensor-crop capabilities. Intermediate zoom can crop or enlarge the image; greater magnification does not always mean more detail.").font(.caption)
            LabeledContent("Capture status", value: model.shutterStatus)
            LabeledContent("Mode", value: model.panoramaSelected ? "Panorama" : model.mode.rawValue)
            if model.captureStyle == "Night" { Text("Night is experimental: up to four frames for Single Photo or three pairs for Dual Shot, at up to 12 MP per frame. Changed or blurred frames are rejected. Merged views and reference originals are saved; unsuitable sequences keep originals.").font(.caption) }
            LabeledContent("Lens", value: model.selectedLens?.name ?? "Unavailable")
            LabeledContent("Resolution", value: model.mode == .photo ? model.camera.resolution : model.camera.videoLabel)
            if let recent = model.recent, !recent.photos.isEmpty {
                ForEach(recent.photos.indices, id: \.self) { index in
                    let photo = recent.photos[index]
                    LabeledContent("Last \(photo.label)", value: "\(photo.width) × \(photo.height)")
                }
            }
            if let latency = model.readyMilliseconds { LabeledContent("Camera ready", value: "\(latency) ms after opening") }
            Text("Readiness is measured locally; shutter response still needs a device test.").font(.caption)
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
        case "Night · Beta": return model.captureStyle == "Night"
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
                }, id: \.self) { Text($0.rawValue).tag($0.rawValue) }
            }.pickerStyle(.menu).labelsHidden()
        }
    }
    private let deviceChecks = [
        "Layout: check Photo, Pano and Video with controls shown and collapsed. Global controls appear once at the top; modes and shutter stay at the bottom. In Dual, use each lens chip to adjust that camera and test all four inset corners.",
        "Hold Flash to see its explanation. Hold Camera controls to customize the toolbar. Verify that a short tap still opens the controls and that VoiceOver announces both actions.",
        "Focus lock: hold to lock focus separately on each supported Dual lens. Rotate the phone: the lock indicator must remain accurate. Tap one lock to resume autofocus on that lens only, leaving the other lens and brightness unchanged. Fixed-focus lenses must not offer Unlock.",
        "Overlays: aim at bright white and dark scenes. Check that controls and messages remain readable without broad black panels covering either preview. Check the panorama guidance overlay. Collapse and restore controls; capture failures and recording state must remain visible.",
        "Endurance: run 10 rounds of Photo → Dual → Panorama → Video → Photo. Take one photo or pair in each photo mode and a 10-second video. Finish each save before switching. Export diagnostics if the preview freezes or the app closes; after relaunch, export before repeating the test.",
        "Recovery: lock and unlock the phone, open Photos and return, and interrupt with a phone call while idle. Repeat during capture and recording. The camera must remain off in the background, must not restart an interrupted recording, and must preserve unsaved captures. Never force-close during a save unless testing recovery with disposable photos.",
        "Quality: use a stationary detailed scene in daylight and low light. From the same position, compare Single, Dual Fast and Dual Detail for both lenses, then Sweep and Stitch panoramas. Check pixel dimensions in Photos, sharpness at equal magnification, color, highlights, seams and ghosting. Repeat each setup three times. Keep original files; a larger pixel count alone is not proof of better quality.",
        "Layout: verify the shutter stays in place when switching Single/Dual, Photo/Video and opening menus. Tapping the selected Photo tab must keep Dual Shot active. Then take 20 Single photos, 20 Fast pairs and 10 Detail pairs; switch modes between groups. Rotate both ways and review each pair. Check for missed captures, mismatched lenses, freezes and save failures.",
        "Resources: open this panel for a baseline, close it, take repeated captures, then reopen it. Compare memory after processing settles. Repeat unplugged for battery/heat checks. Background the app: the camera indicator should turn off, with no active analysis. Use device profiling for capture-time peaks.",
        "Accessibility: use VoiceOver and the largest text sizes in portrait and both landscapes. Check the Single/Dual switch, shutter, timer, each lens, focus lock, all menus and saved-photo comparison. Check Increase Contrast and Reduce Transparency too.",
        "Night: compare fine text, faces, highlights and moving subjects against Single Auto and Apple Camera. Check the saved reference for each lens. Reject results with blur, ghosting or color shifts.",
        "Night: test Single and Dual, interrupt during capture, deny Photos access, and repeat pairs. Verify originals survive interruption and each saved view is correctly labeled.",
        "Framing: place recognizable objects near all four corners. Uncropped Photo, Video and both Dual layouts must show the complete frame. Select Square and 16:9 in Photo; compare every preview edge with each saved crop, including rotated shots, Burst, Night and Long exposure. Verify focus follows taps in the visible image and zoom controls never focus the camera.",
        "Take repeated photos with guides off, then Histogram, Highlights and Focus Peaking. Check responsiveness, warmth and memory in a device profiling session.",
        "Rotate both ways in Single, Dual Fast, Dual Detail, Night and Video. Check upright previews, saved photos/videos, focus targets and guides. Rotate during a Night sequence or recording: its saved orientation must stay fixed. Check rotation lock, larger text and the fixed-layout setting.",
        "Check the zoom row against this phone’s native lens and sensor-crop choices. Test larger text and landscape without clipped controls.",
        "Pinch both Dual Shot previews separately. Confirm the selected border and slider identify the same camera, and hold-versus-tap does not change lenses unexpectedly.",
        "In good light, photograph the same distant subject in Single Photo, Dual Fast, and Dual Detail. Compare main-camera sharpness in Photos at the same scale.",
        "In Dual Shot, tap focus and adjust brightness on each preview. Enlarge each view and move the inset. Confirm focus and brightness stay unchanged.",
        "Take five Fast pairs and five Detail pairs. Confirm both photos save for each successful pair, with correct labels and visible progress.",
        "Repeat at a close distance and in low light. Compare shutter speed and ISO in local photo details; check focus and motion blur separately.",
        "Background the app during Detail capture, then return. Confirm it recovers and clearly reports any partial capture or pending save.",
        "Switch lenses, front/rear, Photo/Video, and Fast/Detail repeatedly. Confirm previews resume without freezes or crashes.",
        "With Photos access denied, capture a photo. Confirm retry/recovery works after restoring permission; ensure no duplicate save.",
        "Try larger text, VoiceOver, and increased contrast. Check every control is reachable and selected states are announced.",
        "During normal extended use, check responsiveness and any warm-device fallback. Do not deliberately overheat the phone."
    ]

    private func openPhotos() {
        guard let url = URL(string: "photos-redirect://") else { return }
        openURL(url) { accepted in
            if !accepted { model.message = "Open Photos from your Home Screen to see your library." }
        }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }
}

private enum ToolbarItemChoice: String, CaseIterable {
    case flash = "Flash", format = "Format", timer = "Timer", style = "Shot style"
    case stabilizer = "Stabilizer", exposure = "Exposure", grid = "Grid"
    static let initial = [Self.flash, .format, .timer, .style, .stabilizer].map(\.rawValue).joined(separator: ",")
}

private enum CameraToolPage: String, Hashable {
    case toolbar = "Customize toolbar"
    case captureSettings = "Capture settings"
    case shortcuts = "Camera shortcuts", checks = "Device health & testing"
    case guides = "Viewfinder guides"
    case shoot = "Shot styles", focus = "Focus & depth", timer = "Timer", video = "Video quality"
    case panorama = "Panorama", longExposure = "Long exposure", rescue = "Photo Rescue", preferences = "App settings"
    case exposure = "Exposure", color = "Color", manualFocus = "Manual focus", details = "Info", gallery = "Design Preview"
    var icon: String {
        switch self {
        case .toolbar: return "line.3.horizontal.decrease"
        case .captureSettings: return "camera.aperture"
        case .shortcuts: return "pin"
        case .checks: return "checklist"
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
        case .gallery: return "photo.on.rectangle"
        }
    }
}

/// One surface, with headings and spacing rather than nested cards.
private struct CameraSettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader).padding(.top, 8)
            VStack(alignment: .leading, spacing: 0, content: content)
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

// The original reference is bundled locally so design review works offline.
// These images are illustrations, never representations of active camera settings.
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
                Picker("Look", selection: $model.look) {
                    ForEach(PhotoLook.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).disabled(model.busy)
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
            CameraSettingsSection("Stability") {
                Picker(selection: Binding(get: { model.videoStabilization }, set: {
                    model.videoStabilization = $0; model.applyVideoSettings()
                })) {
                    ForEach(VideoStabilizationSetting.allCases, id: \.self) { Text($0.displayName).tag($0) }
                } label: { Label("Stabilize Video", systemImage: "viewfinder") }
                    .pickerStyle(.menu).frame(minHeight: 48)
                LabeledContent("Active", value: model.camera.stabilizationLabel).font(.caption)
                Text("High can crop more of the recorded video and add delay. Stabilization may decrease when the phone is warm or in Low Power Mode.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("Video zoom stays on the selected lens. To use another lens, choose it in Photo, then switch to Video.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if model.configuring { ProgressView("Applying…").font(.caption) }
        }.disabled(!model.canConfigure)
    }
}


private struct ManualCameraControls: View {
    @ObservedObject var model: CameraViewModel
    let page: CameraToolPage
    private func autoManual(_ title: String, selection: Binding<Bool>) -> some View {
        Picker(title + " control", selection: selection) {
            Text("Auto").tag(true)
            Text("Manual").tag(false)
        }.pickerStyle(.segmented)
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
                    HStack {
                        Text("Brightness")
                        Slider(value: $model.exposureBias, in: -2...2, step: 0.1).accessibilityLabel("Exposure compensation")
                    }
                }
                if model.canUseFlash {
                    Picker("Flash", selection: model.controlBinding.flash) {
                        Text("Off").tag(AVCaptureDevice.FlashMode.off); Text("Auto").tag(AVCaptureDevice.FlashMode.auto); Text("On").tag(AVCaptureDevice.FlashMode.on)
                    }.pickerStyle(.segmented)
                }
            } else if page == .color {
                autoManual("Color", selection: model.controlBinding.automaticWhiteBalance)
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

            Button("Reset camera controls", action: model.resetControls).buttonStyle(.bordered)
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

private struct CameraDesignScreen: Identifiable {
    let id: Int
    let title: String
    let note: String
    let rect: CGRect

    var image: UIImage? {
        guard let source = UIImage(named: "DesignReference")?.cgImage else { return nil }
        let scaleX = CGFloat(source.width) / 1448
        let scaleY = CGFloat(source.height) / 1086
        let crop = CGRect(x: rect.minX * scaleX, y: rect.minY * scaleY,
                          width: rect.width * scaleX, height: rect.height * scaleY)
        guard let result = source.cropping(to: crop) else { return nil }
        return UIImage(cgImage: result)
    }

    static let all: [CameraDesignScreen] = [
        .init(id: 0, title: "Photo", note: "Visual target. The working camera supports basic still capture; the format, resolution and HDR values here are examples.", rect: CGRect(x: 24, y: 5, width: 286, height: 535)),
        .init(id: 1, title: "Video", note: "Visual target. The working camera now records video; this mockup illustrates additional controls and layout ideas.", rect: CGRect(x: 329, y: 5, width: 281, height: 535)),
        .init(id: 2, title: "Action", note: "Proposed action mode. Subject tracking and enhanced stabilization are not implemented.", rect: CGRect(x: 618, y: 5, width: 278, height: 535)),
        .init(id: 3, title: "Night", note: "Proposed night mode. Long-exposure processing and RAW controls are not implemented.", rect: CGRect(x: 904, y: 5, width: 274, height: 535)),
        .init(id: 4, title: "Portrait", note: "Proposed portrait mode. Depth effects and lighting controls are not implemented.", rect: CGRect(x: 1188, y: 5, width: 244, height: 535)),
        .init(id: 5, title: "Photo Controls", note: "Proposed photo control drawer. This reference includes future controls beyond the current grid toggle.", rect: CGRect(x: 22, y: 573, width: 286, height: 476)),
        .init(id: 6, title: "Video Controls", note: "Proposed video control drawer. These recording and audio settings are illustrative.", rect: CGRect(x: 327, y: 573, width: 282, height: 476)),
        .init(id: 7, title: "Capture Info", note: "Proposed expanded capture information. The working Capture Info sheet currently shows mode, lens and photo dimensions.", rect: CGRect(x: 616, y: 573, width: 277, height: 476)),
        .init(id: 8, title: "Settings", note: "Proposed settings navigation. These categories are design references, not available features.", rect: CGRect(x: 902, y: 573, width: 280, height: 476)),
        .init(id: 9, title: "Gallery", note: "Proposed gallery and photo details. An in-app gallery and editing tools are not implemented.", rect: CGRect(x: 1184, y: 573, width: 250, height: 476))
    ]
}

private struct CameraDesignGallery: View {
    @State private var selectedScreen: Int?
    @State private var showsCompleteReference = false
    var body: some View {
        VStack(spacing: 8) {
            if selectedScreen != nil || showsCompleteReference {
                Button("Back to design gallery") { selectedScreen = nil; showsCompleteReference = false }
                    .frame(minHeight: 44)
            }
            if let selectedScreen {
                CameraDesignDetail(initialSelection: selectedScreen)
            } else if showsCompleteReference {
                ScrollView {
                    Image("DesignReference").resizable().scaledToFit()
                        .accessibilityLabel("Original camera mockup sheet with ten proposed screens")
                    Text("Design reference only · not a screenshot of the current app").font(.footnote).padding()
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Original design mockups").font(.title2.bold())
                        Text("Static design references; the controls and values shown are illustrative.")
                            .font(.subheadline)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 145))], spacing: 16) {
                            ForEach(CameraDesignScreen.all) { screen in
                                Button { selectedScreen = screen.id } label: {
                                    VStack {
                                        CameraDesignImage(screen: screen).frame(height: 180)
                                        Text(screen.title).font(.headline)
                                    }.frame(maxWidth: .infinity).padding(8)
                                }.buttonStyle(.plain)
                            }
                        }
                        Button("View complete reference sheet") { showsCompleteReference = true }.frame(minHeight: 44)
                    }.padding()
                }
            }
        }
    }
}

private struct CameraDesignImage: View {
    let screen: CameraDesignScreen
    var body: some View {
        if let image = screen.image {
            Image(uiImage: image)
                .resizable().scaledToFit()
                .accessibilityLabel("\(screen.title) original mockup")
        } else {
            ContentUnavailableView("Reference unavailable", systemImage: "photo")
        }
    }
}

private struct CameraDesignDetail: View {
    @State private var selection: Int

    init(initialSelection: Int) {
        _selection = State(initialValue: initialSelection)
    }

    var body: some View {
        VStack(spacing: 10) {
            Text("DESIGN PREVIEW · NOT LIVE")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(CameraAppearance.selection.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
            TabView(selection: $selection) {
                ForEach(CameraDesignScreen.all) { screen in
                    ScrollView {
                        VStack(spacing: 14) {
                            CameraDesignImage(screen: screen)
                                .frame(maxHeight: 620)
                            Text(screen.note)
                                .font(.subheadline)
                                .multilineTextAlignment(.center)
                        }
                        .padding(.horizontal, 20).padding(.bottom, 35)
                    }
                    .tag(screen.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            HStack {
                Button("Previous") { selection -= 1 }.disabled(selection == 0)
                Spacer()
                Text("\(selection + 1) of \(CameraDesignScreen.all.count)")
                    .font(.caption).monospacedDigit()
                Spacer()
                Button("Next") { selection += 1 }.disabled(selection == CameraDesignScreen.all.count - 1)
            }
            .padding(.horizontal, 20).padding(.bottom, 12)
        }
        .padding(.top, 12)
        .navigationTitle(CameraDesignScreen.all[selection].title)
        .navigationBarTitleDisplayMode(.inline)
    }
}


private struct RecentCaptureLoader: View {
    @ObservedObject var model: CameraViewModel
    @Environment(\.openURL) private var openURL
    let close: () -> Void
    @State private var record: CaptureStore.Record?
    @State private var failed = false
    @State private var attempt = 0
    var body: some View {
        Group {
            if let record { RecentCaptureView(record: record, close: close) }
            else {
                VStack(spacing: 12) {
                    if failed {
                        Image(systemName: "photo.badge.exclamationmark").font(.title2)
                        Text("Preview unavailable").font(.headline)
                        Text("Try loading it again, or review your saved capture in Photos.").font(.caption)
                        Button("Try again") { failed = false; attempt += 1 }.frame(minHeight: 44)
                        Button("Open Photos") {
                            if let url = URL(string: "photos-redirect://") { openURL(url) }
                        }.frame(minHeight: 44)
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
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var selection = 0
    @State private var comparing = true
    @State private var comparisonFirst = 0
    @State private var comparisonSecond: Int

    init(record: CaptureStore.Record, close: @escaping () -> Void) {
        self.record = record
        self.close = close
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
                Label("Saved in Photos", systemImage: "checkmark.circle").font(.caption)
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
                } else if record.photos.count > 1 && !comparing {
                    Picker("Photo", selection: $selection) {
                        ForEach(record.photos.indices, id: \.self) { index in
                            Text(record.photos[index].label).tag(index)
                        }
                    }.pickerStyle(.menu).frame(minHeight: 44)
                }
                Text("Pinch or double-tap to inspect. Preview is reduced to protect memory.").font(.caption)
            } else { Text("This preview is unavailable. Open Photos to review the saved capture.").font(.caption) }
            Button("Open Photos") {
                if let url = URL(string: "photos-redirect://") { openURL(url) }
            }.frame(minHeight: 44).buttonStyle(.bordered)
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

private struct DeviceDiagnosticsView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var memory: UInt64?
    @Binding var peak: UInt64
    @Binding var baseline: UInt64?
    @State private var thermal = "Normal"
    @State private var battery: Float = -1
    @Binding var batteryBaseline: Float?
    @State private var previouslyMonitoring = false
    @State private var report: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Local device check").font(.subheadline.weight(.semibold))
            Text("Recent camera events stay on this iPhone. No photos, location or audio are included. Share the report after a freeze or after reopening following a crash.")
                .foregroundStyle(.secondary)
            if let report {
                ShareLink(item: report) { Label("Share diagnostic report", systemImage: "square.and.arrow.up") }
                    .frame(minHeight: 44)
            }
            Button("Refresh report") { Task { report = await CameraDiagnostics.shared.report() } }
                .frame(minHeight: 44)
            Button("Clear diagnostic history") {
                Task { await CameraDiagnostics.shared.clear(); report = await CameraDiagnostics.shared.report() }
            }.frame(minHeight: 44)
            Text("Thermal state: \(thermal)")
            if let memory {
                Text("App memory: \(memory / 1_048_576) MB · highest sampled \(peak / 1_048_576) MB")
                if let baseline { Text("Change since first check: \(Int64(memory / 1_048_576) - Int64(baseline / 1_048_576)) MB") }
            } else { Text("App memory unavailable") }
            if battery >= 0 {
                Text("Battery: \(Int((battery * 100).rounded()))%")
                if let batteryBaseline { Text("Battery change: \(Int(((battery - batteryBaseline) * 100).rounded())) percentage points") }
            }
            Text("Open before and after repeated captures to compare this session. Samples only while this panel is active; capture-time peaks can be missed. Battery readings are coarse and can rise while charging. These readings do not prove a memory leak.")
                .foregroundStyle(.secondary)
        }
        .font(.caption).monospacedDigit()
        .onAppear {
            previouslyMonitoring = UIDevice.current.isBatteryMonitoringEnabled
            UIDevice.current.isBatteryMonitoringEnabled = true
        }
        .onDisappear { UIDevice.current.isBatteryMonitoringEnabled = previouslyMonitoring }
        .task { report = await CameraDiagnostics.shared.report() }
        .task(id: scenePhase) {
            guard scenePhase == .active else {
                UIDevice.current.isBatteryMonitoringEnabled = previouslyMonitoring
                return
            }
            UIDevice.current.isBatteryMonitoringEnabled = true
            while !Task.isCancelled {
                memory = CameraDiagnostics.memoryBytes()
                if let memory { peak = max(peak, memory); if baseline == nil { baseline = memory } }
                battery = UIDevice.current.batteryLevel
                if batteryBaseline == nil && battery >= 0 { batteryBaseline = battery }
                switch ProcessInfo.processInfo.thermalState {
                case .nominal: thermal = "Normal"
                case .fair: thermal = "Warm"
                case .serious: thermal = "Hot"
                case .critical: thermal = "Critical"
                @unknown default: thermal = "Unknown"
                }
                do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
            }
        }
    }

}

private struct ZoomableCapture: UIViewRepresentable {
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

private struct CameraZoomDial: View {
    let value: Double
    let minimum: Double
    let maximum: Double
    let stops: [Double]
    let title: String
    let background: Color
    let selection: Color
    let enabled: Bool
    var changed: (Double) -> Void
    var editing: (Bool) -> Void
    var close: () -> Void
    @State private var dragStart: Double?
    @State private var draft: Double?
    @State private var awaitingValue: Double?
    @State private var lastSent = 0.0

    private var displayed: Double { ZoomDialScale.clamped(draft ?? value, minimum: minimum, maximum: maximum) }
    private var canAdjust: Bool { enabled && minimum.isFinite && maximum.isFinite && minimum > 0 && maximum > minimum }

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
                .gesture(DragGesture(minimumDistance: 0).onChanged { gesture in
                    guard canAdjust else { return }
                    if dragStart == nil { dragStart = displayed; awaitingValue = nil; editing(true) }
                    let next = ZoomDialScale.value(start: dragStart ?? displayed,
                        translation: Double(gesture.translation.width), pointsPerOctave: Double(spacing),
                        minimum: minimum, maximum: maximum)
                    draft = next
                    let now = ProcessInfo.processInfo.systemUptime
                    // Draw every gesture update, but bound work sent to the camera queue.
                    if now - lastSent >= 1.0 / 30 { lastSent = now; changed(next) }
                }.onEnded { gesture in
                    guard let start = dragStart else { return }
                    let final = ZoomDialScale.value(start: start, translation: Double(gesture.translation.width),
                        pointsPerOctave: Double(spacing), minimum: minimum, maximum: maximum)
                    if canAdjust { draft = final; awaitingValue = final; changed(final) }
                    dragStart = nil
                    editing(false)
                })
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title + " fine zoom")
                .accessibilityValue(String(format: "%.2f times", displayed))
                .accessibilityHint(canAdjust ? "Drag left to zoom in, right to zoom out. Adjusts this lens only." : "Zoom unavailable on this lens")
                .accessibilityAdjustableAction { direction in
                    guard canAdjust else { return }
                    let multiplier: Double
                    switch direction {
                    case .increment: multiplier = pow(2, 0.05)
                    case .decrement: multiplier = pow(2, -0.05)
                    @unknown default: return
                    }
                    let next = ZoomDialScale.clamped(displayed * multiplier, minimum: minimum, maximum: maximum)
                    draft = next; awaitingValue = next; changed(next)
                    // Keep the dial open for VoiceOver; Done remains reachable.
                }
            }.frame(height: 72).opacity(canAdjust ? 1 : 0.5)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(background, in: RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.15), lineWidth: 0.5).allowsHitTesting(false) }
        .onChange(of: value) { _, current in
            if dragStart == nil && (awaitingValue == nil || abs(current - (awaitingValue ?? current)) < 0.001) {
                draft = nil; awaitingValue = nil
            }
        }
        .onChange(of: enabled) { _, active in
            if !active { dragStart = nil; draft = nil; awaitingValue = nil; editing(false) }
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
