import CoreMotion
import AVFoundation
import SwiftUI
import UIKit
import ImageIO
import PhotosUI
import Combine

/// Actions waiting for the same settings update share one camera acknowledgment.
@MainActor
final class ControlUpdateWaiters {
    private var pending: [Int: [(Bool) -> Void]] = [:]

    func begin(revision: Int, completion: ((Bool) -> Void)?) -> Bool {
        let needsUpdate = pending[revision] == nil
        if needsUpdate { pending[revision] = [] }
        if let completion { pending[revision, default: []].append(completion) }
        return needsUpdate
    }

    func finish(revision: Int, applied: Bool) {
        // Remove the batch before callbacks can enqueue more work. All actions in
        // this batch receive the same result, even when a focus action changes settings.
        let callbacks = pending.removeValue(forKey: revision) ?? []
        for callback in callbacks { callback(applied) }
    }
}

/// A settings acknowledgment can outlive the lens, mode or foreground session
/// that requested it. Keep focus actions ordered and accept only one shutter tap.
@MainActor
final class DeferredCameraActions {
    private var generation = 0
    private var shutterPending = false

    func cancel() {
        generation &+= 1
        shutterPending = false
    }

    func prepare(shutter: Bool, action: @escaping () -> Void) -> ((Bool) -> Void)? {
        if shutter && shutterPending { return nil }
        if shutter { shutterPending = true }
        let requested = generation
        return { [weak self] applied in
            guard let self, self.generation == requested else { return }
            if shutter { self.shutterPending = false }
            if applied { action() }
        }
    }
}

enum CameraLaunchPreferences {
    static let policyKey = "camera.rememberSetup"
    static let setupKey = "camera.savedSetup"
    static func prepare(_ defaults: UserDefaults) {
        guard defaults.object(forKey: policyKey) as? Bool == false else { return }
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("camera.") && key != policyKey {
            defaults.removeObject(forKey: key)
        }
    }
    private static let prepared: Void = prepare(.standard)
    static func prepareOnce() { _ = prepared }
}

struct SavedCameraSetup: Codable, Equatable {
    var lensID: String?
    var video: Bool
    var dual: Bool
    var dualMode: String
    var restoredDualMode: DualShotMode {
        style == "Night" ? .detail : DualShotMode(rawValue: dualMode) ?? .detail
    }
    var style: String
    var controls: CameraControls
    var bias: Float
    var dualBrightness: [Float]
    var zooms: [CameraZoom]
    var timer: Int
    var burst: Bool
    var videoWidth: Int32
    var videoFPS: Int32
    var depth: Bool
    var eye: Bool
    var analysis: String
    var exposurePointOnly: Bool
    var panorama: Bool? = nil
    var panoramaMethod: String? = nil
    var panoramaDirection: String? = nil
    var longExposureStyle: String? = nil
    var longExposureSeconds: Double? = nil
    var photoAspect: String? = nil
    var exposureBeforeAction: CameraControls? = nil
}

@MainActor
final class PhotoRescueModel: ObservableObject {
    @Published private(set) var result: RescuedPhoto?
    @Published private(set) var busy = false
    @Published private(set) var saved = false
    @Published var strength = 0.5
    @Published var look: PhotoLook = .natural
    @Published var message: String?
    private var source: Data?
    private var processingWork: NightWorkCancellation?
    func suspendProcessing() { processingWork?.cancel() }

    func load(_ item: PhotosPickerItem) async {
        guard !busy else { return }
        let work = NightWorkCancellation(); processingWork = work
        defer { processingWork = nil }
        busy = true
        message = "Loading photo…"
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else { throw CameraFailure.noPhoto }
            if work.cancelled { throw CancellationError() }
            message = "Adjusting on this iPhone…"
            let prepared = try await PhotoRescueProcessor.process(data, strength: strength, look: look, cancellation: work)
            guard !work.cancelled else { throw CancellationError() }
            source = data
            result = prepared
            saved = false
            message = nil
        } catch is CancellationError { message = "Processing paused. Choose the photo again when ready." }
        catch { message = "Could not prepare this photo. \(error.localizedDescription)" }
        busy = false
    }
    func apply() async {
        guard !busy, let source else { return }
        let work = NightWorkCancellation(); processingWork = work
        defer { processingWork = nil }
        busy = true
        message = "Adjusting on this iPhone…"
        do {
            result = try await PhotoRescueProcessor.process(source, strength: strength, look: look, cancellation: work)
            saved = false
            message = nil
        } catch { message = error.localizedDescription }
        busy = false
    }
    func save() async {
        guard !busy, !saved, let result else { return }
        busy = true
        do {
            try await PhotoLibrarySaver().save(result.photo)
            saved = true
            message = "Edited copy saved. Your original is unchanged."
        } catch { message = error.localizedDescription }
        busy = false
    }
}

enum CaptureMode: String, CaseIterable { case photo = "Photo", video = "Video" }
enum CameraArrangement: String, CaseIterable {
    case single = "Single", dual = "Dual", selfie = "Selfie"
    var symbol: String {
        switch self {
        case .single: return "rectangle"
        case .dual: return "rectangle.on.rectangle"
        case .selfie: return "person.crop.rectangle"
        }
    }
}

enum QuickCaptureTool: Equatable { case action, night, dual, depth, eye, burst, automatic }
extension CameraSnapshot {
    // A quick tool can change lenses, but only the camera flip control changes sides.
    func fallbackLens(for tool: QuickCaptureTool) -> CameraLens? {
        guard let current = lenses.first(where: { $0.id == selectedID }) else { return nil }
        let target: String
        switch tool {
        case .depth where !depthAvailable:
            target = current.isFront ? "Front Depth" : "Depth"
        case .action where !customExposureAvailable,
             .eye where !eyeFocusAvailable:
            guard !current.isFront else { return nil }
            target = "Wide"
        default: return nil
        }
        return lenses.first { $0.isFront == current.isFront && $0.name == target && $0.id != current.id }
    }
}

enum CaptureActivity: String { case preparing = "Preparing", taking = "Taking photos", processing = "Processing", saving = "Saving" }

enum SceneAdvice {
    static func text(shutter: Double, iso: Float, dual: Bool, night: Bool, panorama: Bool = false) -> String? {
        guard !panorama else { return nil }
        guard shutter.isFinite, iso.isFinite, shutter > 0, iso > 0,
              shutter >= 1.0 / 30 || iso >= 800 else { return nil }
        if night { return "Night: hold still until capture finishes." }
        return dual ? "Low light: Night for still scenes; Fast for moving subjects." : "Low light: try Night for a still scene."
    }
}

@MainActor
final class ViewfinderGuideState: ObservableObject {
    @Published var image: UIImage?
    @Published var histogram: [Double] = []
}

// Serial decoding bounds concurrent image memory and keeps ImageIO off the UI thread.
enum CapturePreviewDecoder {
    private static let queue = DispatchQueue(label: "camera.preview.decode", qos: .userInitiated)

    static func image(_ data: Data, maxSize: Int, aspect: PhotoAspectRatio = .full) async -> UIImage? {
        await withCheckedContinuation { continuation in
            queue.async {
                let image: UIImage? = autoreleasepool {
                    guard let source = CGImageSourceCreateWithData(data as CFData,
                            [kCGImageSourceShouldCache: false] as CFDictionary),
                          let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                            kCGImageSourceCreateThumbnailFromImageAlways: true,
                            kCGImageSourceCreateThumbnailWithTransform: true,
                            kCGImageSourceShouldCacheImmediately: true,
                            kCGImageSourceThumbnailMaxPixelSize: maxSize
                          ] as CFDictionary) else { return nil }
                    guard aspect != .full else { return UIImage(cgImage: cg) }
                    guard let crop = aspect.pixelCropRect(width: cg.width, height: cg.height),
                          let framed = cg.cropping(to: crop) else { return nil }
                    return UIImage(cgImage: framed)
                }
                continuation.resume(returning: image)
            }
        }
    }

    static func thumbnail(_ data: Data) async -> Data? {
        guard let image = await image(data, maxSize: 256) else { return nil }
        return await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: autoreleasepool { image.jpegData(compressionQuality: 0.85) })
            }
        }
    }
}

enum PhotoSaveStatus {
    static let dualSuccess = "Both photos saved"

    // Only called after Photos commits the entire transaction. Legacy recovery
    // records may carry a success string from before the save took place.
    static func confirmation(for photo: CapturedPhoto) -> String {
        if let warning = photo.warning, warning != dualSuccess { return warning }
        if photo.companions.count == 1 && (photo.isDualPair || photo.warning == dualSuccess) {
            return dualSuccess
        }
        return photo.companions.isEmpty ? "Saved" : "Saved \(1 + photo.companions.count) photos"
    }
}

enum VideoStorageEstimate {
    static let reserve: Int64 = 500_000_000

    // A planning estimate only. Codec and scene change the actual bitrate.
    static func minutes(bytes: Int64?, quality: VideoQuality?) -> Int? {
        guard let bytes, bytes >= reserve, let quality, quality.fps > 0 else { return nil }
        let bytesAt30: Double
        switch quality.width {
        case 1280: bytesAt30 = 60_000_000
        case 1920: bytesAt30 = 110_000_000
        case 3840: bytesAt30 = 350_000_000
        default: return nil
        }
        let perMinute = bytesAt30 * max(1, Double(quality.fps) / 30)
        return Int(Double(bytes - reserve) / perMinute)
    }
}

@MainActor
final class CameraViewModel: ObservableObject {
    private var settingsObservation: AnyCancellable?
    private var launchSetup: SavedCameraSetup?
    private var launchStage = 0
    private var lastSavedSetup: Data?
    private var lastObservedSetup: SavedCameraSetup?
    private var setupSaveTask: Task<Void, Never>?
    private func scheduleSetupSave() {
        guard setupSaveTask == nil else { return }
        setupSaveTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self else { return }
            self.setupSaveTask = nil
            self.saveSetup()
        }
    }

    private func saveSetup() {
        guard launchSetup == nil, camera.running, !configuring, !restoring,
              UserDefaults.standard.object(forKey: CameraLaunchPreferences.policyKey) as? Bool != false else { return }
        let setup = SavedCameraSetup(lensID: camera.selectedID, video: camera.videoMode,
            dual: camera.dualEnabled, dualMode: camera.dualMode.rawValue, style: captureStyle,
            controls: controls, bias: exposureBias, dualBrightness: dualBrightness, zooms: camera.zooms,
            timer: timerSeconds, burst: burstEnabled, videoWidth: videoWidth, videoFPS: videoFPS,
            depth: depthActive, eye: camera.eyeFocusEnabled,
            analysis: camera.analysisMode, exposurePointOnly: exposurePointOnly,
            panorama: panoramaSelected, panoramaMethod: panoramaMethod.rawValue, panoramaDirection: panoramaDirection.rawValue,
            longExposureStyle: longExposureStyle.rawValue, longExposureSeconds: LongExposureLimits.duration(longExposureSeconds),
            photoAspect: photoAspect.rawValue, exposureBeforeAction: exposureBeforeAction)
        guard setup != lastObservedSetup else { return }
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        if let data = try? encoder.encode(setup), data != lastSavedSetup {
            lastSavedSetup = data
            UserDefaults.standard.set(data, forKey: CameraLaunchPreferences.setupKey)
        }
        lastObservedSetup = setup
    }

    private func restoreSetupIfReady() {
        guard let saved = launchSetup, active, camera.running, !camera.previewUnavailable, canConfigure else { return }
        if launchStage == 0 {
            launchStage = 1
            if let id = saved.lensID, camera.lenses.contains(where: { $0.id == id }), camera.selectedID != id {
                engine.select(id, revision: beginConfiguration())
                return
            }
        }
        if launchStage == 1 {
            launchStage = 2
            // Each launch starts at the best supported recording preset.
            videoWidth = 0; videoFPS = 0
            if saved.dual && camera.dualAvailable {
                engine.setDualEnabled(true, mode: saved.restoredDualMode, revision: beginConfiguration())
                return
            } else if saved.video {
                engine.setVideoMode(true, width: videoWidth, fps: videoFPS, revision: beginConfiguration())
                return
            }
        }
        launchSetup = nil
        photoAspect = PhotoAspectRatio(rawValue: saved.photoAspect ?? "") ?? .full
        controls = saved.controls; exposureBias = saved.bias
        exposurePointOnly = saved.exposurePointOnly
        panoramaSelected = !saved.video && (saved.panorama ?? (saved.style == "Panorama"))
        panoramaMethod = PanoramaMethod(rawValue: saved.panoramaMethod ?? "") ?? .sweep
        panoramaDirection = PanoramaDirection(rawValue: saved.panoramaDirection ?? "") ?? .right
        longExposureStyle = LongExposureStyle(rawValue: saved.longExposureStyle ?? "") ?? .sky
        longExposureSeconds = LongExposureLimits.duration(saved.longExposureSeconds ?? 30)
        let styles = camera.dualEnabled ? ["Night"] : ["Night", "Action", "Long Exposure"]
        captureStyle = mode == .photo && !panoramaSelected && styles.contains(saved.style) ? saved.style : "Auto"
        exposureBeforeAction = captureStyle == "Action" ? saved.exposureBeforeAction : nil
        timerSeconds = mode == .photo && [3, 10].contains(saved.timer) ? saved.timer : 0
        burstEnabled = mode == .photo && !panoramaSelected && !camera.dualEnabled &&
            (captureStyle == "Action" || (captureStyle == "Auto" && saved.burst))
        dualBrightness = saved.dualBrightness.count == 2 ? saved.dualBrightness : [0, 0]
        if camera.dualEnabled {
            controlsNeedApply = true
            controlsRequireFullApply = true
        } else {
            applyControls()
            // Older saved setups can contain both depth and an incompatible style.
            let restoreDepth = saved.depth && supportsDepthCapture && camera.depthAvailable
            if restoreDepth { photoAspect = .full }
            engine.setDepthEnabled(restoreDepth)
            if saved.eye && !panoramaSelected && mode == .photo { engine.setEyeFocus(true) }
            else { engine.setAnalysis(saved.analysis) }
        }
        for (index, zoom) in saved.zooms.enumerated() {
            if camera.zooms.indices.contains(index), camera.zooms[index].deviceID == zoom.deviceID {
                engine.setZoom(zoom.value, deviceID: zoom.deviceID, dualIndex: camera.dualEnabled ? index : nil)
            }
        }
    }
    @Published private(set) var camera = CameraSnapshot()
    @Published private(set) var captureActivity: CaptureActivity = .preparing {
        didSet {
            if oldValue != captureActivity {
                switch captureActivity {
                case .taking: CameraDiagnostics.shared.record(.capture)
                case .processing: CameraDiagnostics.shared.record(.processing)
                case .saving: CameraDiagnostics.shared.record(.saving)
                case .preparing: break
                }
            }
            if oldValue != captureActivity && UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .announcement, argument: captureActivity.rawValue)
            }
        }
    }
    @Published private(set) var sceneAdvice: String?
    private var adviceCandidate: String?
    private var adviceSamples = 0
    @Published private(set) var permission = AVCaptureDevice.authorizationStatus(for: .video)
    @Published private(set) var busy = false
    @Published private(set) var restoring = true
    @Published private(set) var recent: CaptureStore.Record?
    @Published private(set) var recordingStarted: Date?
    @Published private(set) var availableStorage: Int64?
    var lowStorage: Bool { availableStorage.map { $0 < VideoStorageEstimate.reserve } ?? false }
    var remainingVideoMinutes: Int? {
        VideoStorageEstimate.minutes(bytes: availableStorage, quality: camera.videoQuality)
    }
    @Published private(set) var recoveryProtected = false
    @Published private(set) var saveNeedsConfirmation = false
    @Published var haptics = UserDefaults.standard.bool(forKey: "camera.haptics") {
        didSet { UserDefaults.standard.set(haptics, forKey: "camera.haptics") }
    }
    let guides = ViewfinderGuideState()
    @Published var exposurePointOnly = false
    @Published private(set) var dualBrightness: [Float] = [0, 0] {
        didSet {
            for index in dualBrightness.indices where !oldValue.indices.contains(index) || oldValue[index] != dualBrightness[index] {
                engine.setExposureBias(dualBrightness[index], dualIndex: index)
            }
        }
    }
    private let store: CaptureStore
    private var recoveryReadFailed = false
    @Published private(set) var recoveryActionRunning = false
    var canUseRecovery: Bool {
        !busy && !restoring && !recoveryActionRunning && !reviewingBurst &&
            (recoveryReadFailed || panoramaRecovery != nil || pendingPhoto != nil || pendingVideo != nil)
    }
    private var storageTask: Task<Void, Never>?
    // A changed selection, crop, or composite needs its own recovery checkpoint.
    private var pendingPhotoIsStaged = false
    @Published private(set) var pendingPhoto: CapturedPhoto? {
        didSet { pendingPhotoIsStaged = false }
    }

    private func stagePendingPhotoIfNeeded() async throws {
        guard !pendingPhotoIsStaged, let photo = pendingPhoto else { return }
        try await store.stage(photo)
        pendingPhotoIsStaged = true
    }
    @Published private(set) var lastSavedThumbnail: UIImage?
    @Published private(set) var lastSavedPhotoCount = 0
    private var messageTask: Task<Void, Never>?
    private var nightWork: NightWorkCancellation?
    // Mode instructions have a shorter lifetime than capture/recovery errors.
    @Published private(set) var modeAdvice: String?
    private func clearModeAdvice() {
        modeAdvice = nil
        // Clear only known idle Pano instructions; keep unrelated warnings and errors.
        if message == panoramaMethod.instructions { message = nil }
    }
    @Published var message: String? {
        didSet {
            messageTask?.cancel()
            guard let message, Self.isBriefStatus(message) else { return }
            messageTask = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 2_500_000_000) } catch { return }
                guard let self, self.message == message else { return }
                self.message = nil
            }
        }
    }
    nonisolated static func isBriefStatus(_ message: String) -> Bool {
        if ["Saved", "Video saved", PhotoSaveStatus.dualSuccess, "Depth capture ready", "Eye focus ready",
            "Ready to aim and shoot", "Unsaved capture discarded.", "Panorama saved.", "Both panoramas saved."].contains(message) { return true }
        let words = message.split(separator: " ")
        return words.count == 3 && words[0] == "Saved" && Int(words[1]).map { $0 > 0 } == true && words[2] == "photos"
    }

    @Published private(set) var mode: CaptureMode = .photo
    @Published private(set) var photoAspect: PhotoAspectRatio = .full
    private var captureAspect: PhotoAspectRatio = .full
    private var supportsDepthCapture: Bool {
        mode == .photo && !panoramaSelected && !camera.dualEnabled && captureStyle == "Auto" && !burstEnabled
    }
    var depthActive: Bool { supportsDepthCapture && camera.depthEnabled }

    var effectivePhotoAspect: PhotoAspectRatio {
        mode == .photo && !panoramaSelected && !depthActive ? photoAspect : .full
    }
    func selectPhotoAspect(_ aspect: PhotoAspectRatio) {
        guard canConfigure, mode == .photo, !panoramaSelected,
              !depthActive || aspect == .full else { return }
        photoAspect = aspect
    }
    @Published private(set) var preparingMode: CaptureMode?
    @Published private(set) var pendingVideo: URL?
    @Published var videoWidth: Int32 = 0
    @Published var videoFPS: Int32 = 0
    @Published var timerSeconds = 0
    @Published private(set) var countdown = 0
    private var timerTask: Task<Void, Never>?
    private var controlsTask: Task<Void, Never>?
    private(set) var controlsNeedApply = false
    private var controlsRevision = 0
    private let controlUpdateWaiters = ControlUpdateWaiters()
    private var controlsRequireFullApply = false
    var controlBinding: Binding<CameraControls> {
        Binding(get: { self.controls }, set: { value in
            guard self.canConfigure else { return }
            if self.captureStyle == "Action" && CameraControlChanges(from: self.controls, to: value).exposure {
                // A deliberate exposure edit supersedes the preset's shutter and ISO.
                self.exposureBeforeAction = value
                self.modeAdvice = "Action · 3 shots with your exposure settings."
            }
            self.controls = value
            self.scheduleControls()
        })
    }
    private var recordingRequested = false
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    @Published var controls = CameraControls() {
        didSet {
            controlsRevision &+= 1
            // Presets supersede delayed edits; user bindings schedule their new value below.
            controlsTask?.cancel(); controlsTask = nil; controlsNeedApply = false
        }
    }
    @Published var burstEnabled = false
    @Published var reviewingBurst = false
    @Published private(set) var burstPhotos: [CapturedPhoto] = []
    @Published private(set) var burstPreviews: [UIImage] = []
    @Published var selectedBurstIndex = 0
    @Published private(set) var recommendedBurstIndex = 0
    var hasPendingCapture: Bool { recoveryActionRunning || panoramaRecovery != nil || restoring || recoveryReadFailed || pendingPhoto != nil || pendingVideo != nil || !burstPhotos.isEmpty }
    // The session suppresses flash for bursts and stacked frames without
    // discarding the user's choice for the next ordinary photo.
    var canUseFlash: Bool {
        mode == .photo && !panoramaSelected && !camera.dualEnabled && camera.flashAvailable &&
            !burstEnabled && captureStyle == "Auto"
    }

    var canShutter: Bool {
        guard !browsingPhotos, !clearingRecent else { return false }
        if countdown > 0 { return true }
        if panoramaRunning { return active && !panoramaTakingPhoto && !finishPanoramaRequested }
        if camera.recording { return !busy }
        return active && camera.running && !camera.previewUnavailable && !busy && !configuring && preparingMode == nil && !hasPendingCapture
    }

    var videoButtonTitle: String {
        if busy { return captureActivity == .saving ? "Saving…" : camera.recording || captureActivity == .processing ? "Finishing…" : "Starting…" }
        if configuring || preparingMode != nil { return "Preparing…" }
        return camera.recording ? "Stop recording" : "Start video"
    }

    var shutterStatus: String {
        if camera.recording { return "Recording" }
        if countdown > 0 { return "Timer: \(countdown) \(countdown == 1 ? "second" : "seconds")" }
        if busy { return captureActivity.rawValue }
        if hasPendingCapture { return "Finish saving or reviewing this capture" }
        if configuring { return "Preparing camera" }
        return canShutter ? "Ready" : "Camera unavailable"
    }

    private var requestedPanorama: Bool?
    private var resumeDualAfterVideo = false
    private enum VideoFlip {
        case leavingVideo(CameraLens)
        case changingLens
    }
    private var videoFlip: VideoFlip?

    func chooseCaptureMode(_ index: Int) {
        guard canConfigure, (0...2).contains(index) else { return }
        if index == 2 {
            requestedPanorama = nil
            if mode != .video {
                resumeDualAfterVideo = camera.dualEnabled
                selectMode(.video)
            }
            return
        }
        if mode == .photo {
            if index == 1 { enablePanorama() }
            else if panoramaSelected { disablePanorama() }
        } else {
            requestedPanorama = index == 1
            selectMode(.photo)
        }
    }

    func selectMode(_ selected: CaptureMode) {
        guard !busy, !configuring, !hasPendingCapture, !camera.recording else { return }
        if camera.dualEnabled {
            modeAfterDual = selected
            engine.setDualEnabled(false, resumeSingleCamera: selected != .video,
                                  singleLensID: arrangementLens(.single)?.id, revision: beginConfiguration())
            return
        }
        preparingMode = selected
        if selected != mode { resetTemporarySettings() }
        engine.setVideoMode(selected == .video, width: videoWidth, fps: videoFPS, revision: beginConfiguration())
    }
    func applyVideoSettings() { selectMode(.video) }
    func selectVideoQuality(_ quality: VideoQuality) {
        guard canConfigure, mode == .video, camera.videoQualities.contains(quality),
              quality != camera.videoQuality else { return }
        videoWidth = quality.width; videoFPS = quality.fps
        applyVideoSettings()
    }
    private func cancelCountdown() {
        guard countdown > 0 else { return }
        timerTask?.cancel()
        timerTask = nil
        countdown = 0
        busy = false
    }

    func shutter() {
        if countdown > 0 { cancelCountdown(); return }
        if panoramaRunning {
            guard active else { return }
            if panoramaMethod == .sweep { finishPanoramaRequested = true }
            else if !panoramaTakingPhoto && !finishPanoramaRequested {
                panoramaTakingPhoto = true
                panoramaPhotoRequested = true
                panoramaWake?.yield(())
            }
            return
        }
        guard canShutter else { return }
        if controlsNeedApply && !camera.recording && !camera.dualEnabled {
            afterControlUpdate(shutter: true) { $0.shutter() }
            return
        }
        if haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        if camera.recording {
            captureActivity = .processing
            busy = true
            engine.stopRecording()
        } else if mode == .video {
            guard canShutter else { return }
            captureActivity = .preparing
            busy = true
            recordingRequested = true
            Task {
                let status = AVCaptureDevice.authorizationStatus(for: .audio)
                if status == .notDetermined { _ = await AVCaptureDevice.requestAccess(for: .audio) }
                guard active else { busy = false; recordingRequested = false; return }
                message = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized ? "Starting recording…" : "Starting without sound · microphone access is off"
                backgroundTask = UIApplication.shared.beginBackgroundTask { [weak self] in
                    self?.engine.stopRecording()
                    self?.endBackgroundTask()
                }
                engine.startRecording()
            }
        } else if timerSeconds > 0 {
            guard canCapture else { return }
            captureActivity = .preparing
            message = nil
            busy = true
            countdown = timerSeconds
            timerSeconds = 0
            timerTask = Task { [weak self] in
                guard let self else { return }
                while self.countdown > 0 {
                    do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                    guard !Task.isCancelled, self.countdown > 0 else { return }
                    self.countdown -= 1
                }
                self.busy = false
                self.timerTask = nil
                if self.active { self.capture() }
            }
        } else { capture() }
    }
    private func endBackgroundTask() {
        if backgroundTask != .invalid { UIApplication.shared.endBackgroundTask(backgroundTask); backgroundTask = .invalid }
    }
    let engine = CaptureSessionManager()
    private let saver: PhotoSaving
    private var active = false
    private var canResumePreview: Bool {
        active && permission == .authorized && !browsingPhotos && !reviewingBurst
    }
    @Published private var browsingPhotos = false
    @Published private var clearingRecent = false
    private var requestingPermission = false
    private var lastRearLensID: String?
    private var restoredLens = false
    private var pendingTool: QuickCaptureTool?
    private var expectingCaptureProgress = false
    private var modeAfterDual: CaptureMode?
    @Published private(set) var panoramaSelected = false {
        didSet {
            if panoramaSelected != oldValue { engine.setPanoramaZoom(panoramaSelected) }
        }
    }
    @Published private(set) var captureStyle = "Auto" {
        didSet { if captureStyle != oldValue { modeAdvice = nil } }
    }
    @Published private(set) var configuring = false
    private(set) var switchingLens = false
    private var configurationRevision = 0

    private func beginConfiguration(switchingLens: Bool = false) -> Int {
        self.switchingLens = switchingLens
        deferredActions.cancel()
        configurationRevision &+= 1
        configuring = true
        return configurationRevision
    }
    @Published var exposureBias: Float = 0 {
        didSet { engine.setExposureBias(exposureBias) }
    }
    func setDualEnabled(_ enabled: Bool) {
        guard !busy, !configuring, !hasPendingCapture, mode == .photo, enabled != camera.dualEnabled else { return }
        if enabled && (captureStyle == "Long Exposure" || captureStyle == "Action") {
            let previousStyle = captureStyle
            clearPhotoStyle()
            message = "\(previousStyle) is available in Single only. Switched to Dual Photo."
        }
        if enabled && burstEnabled { burstEnabled = false; clearModeAdvice() }
        engine.setDualEnabled(enabled, mode: enabled && captureStyle == "Night" ? .detail : nil,
                              revision: beginConfiguration(switchingLens: true))
    }
    func setDualMode(_ mode: DualShotMode) {
        guard canConfigure, camera.dualEnabled, mode != camera.dualMode else { return }
        engine.setDualEnabled(true, mode: mode, revision: beginConfiguration())
    }
    func focus(at point: CGPoint, locked: Bool) {
        guard !camera.dualEnabled, camera.running, canConfigure else { return }
        // Do not change focus until pending edits have actually reached the camera.
        if controlsNeedApply {
            afterControlUpdate { $0.focus(at: point, locked: locked) }
            return
        }
        if !exposurePointOnly { controls.automaticFocus = true; controls.facePriority = false }
        else {
            controls.automaticExposure = true
            if captureStyle == "Action" {
                exposureBeforeAction = controls
                modeAdvice = "Action · 3 shots with automatic exposure."
            }
        }
        engine.focus(at: point, locked: locked, exposureOnly: exposurePointOnly)
    }

    func focusDual(at point: CGPoint, index: Int, locked: Bool = false) {
        guard camera.dualEnabled, camera.running, !busy, !configuring, !hasPendingCapture else { return }
        engine.focus(at: point, locked: locked, dualIndex: index, exposureOnly: exposurePointOnly)
    }

    func unlockFocus(_ index: Int? = nil) {
        guard camera.running, canConfigure, camera.dualEnabled == (index != nil) else { return }
        if index == nil && controlsNeedApply {
            afterControlUpdate { $0.unlockFocus() }
            return
        }
        let target = index ?? 0
        guard camera.focusStates.indices.contains(target), camera.focusStates[target] == "Focus locked",
              camera.zooms.indices.contains(target) else { return }
        let id = camera.zooms[target].deviceID
        if index == nil { controls.automaticFocus = true; controls.facePriority = false }
        engine.resumeAutoFocus(deviceID: id, dualIndex: index)
    }

    private let deferredActions = DeferredCameraActions()

    private func afterControlUpdate(shutter: Bool = false, perform: @escaping (CameraViewModel) -> Void) {
        guard let completion = deferredActions.prepare(shutter: shutter, action: { [weak self] in
            guard let self, self.active, self.canConfigure,
                  self.camera.running, !self.camera.previewUnavailable else { return }
            perform(self)
        }) else { return }
        flushPendingControls(completion: completion)
    }

    func flushPendingControls(completion: ((Bool) -> Void)? = nil) {
        guard controlsNeedApply else { completion?(true); return }
        controlsTask?.cancel(); controlsTask = nil
        applyControls(completion: completion)
    }

    // Scheduled edits, shutter flushes and camera retries must keep the same shot style.
    func applyControls(completion: ((Bool) -> Void)? = nil) {
        guard !busy, !configuring, !hasPendingCapture else { completion?(false); return }
        guard !camera.dualEnabled else {
            // Reset or restored Single settings must reach the device when leaving Dual.
            controlsNeedApply = true
            controlsRequireFullApply = true
            completion?(false)
            return
        }
        let revision = controlsRevision
        guard controlUpdateWaiters.begin(revision: revision, completion: completion) else { return }
        if !controlsNeedApply { controlsRequireFullApply = true }
        let changedOnly = !controlsRequireFullApply
        controlsNeedApply = true
        engine.setControls(controls, changedOnly: changedOnly) { [weak self] applied in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard self.controlsRevision == revision else {
                    self.controlUpdateWaiters.finish(revision: revision, applied: false)
                    return
                }
                self.controlsNeedApply = !applied
                if applied { self.controlsRequireFullApply = false }
                self.controlUpdateWaiters.finish(revision: revision, applied: applied)
            }
        }
    }

    func scheduleControls() {
        controlsNeedApply = true
        controlsTask?.cancel()
        guard active else { controlsTask = nil; return }
        controlsTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 120_000_000) } catch { return }
            self?.applyControls()
            self?.controlsTask = nil
        }
    }
    func resetFocusAndMetering() {
        guard canConfigure else { return }
        exposurePointOnly = false
        if camera.dualEnabled {
            dualBrightness = [0, 0]
        } else {
            // Keep Single focus settings untouched when resetting a Dual pair.
            var adjusted = controls
            adjusted.automaticFocus = true
            adjusted.lensPosition = CameraControls().lensPosition
            adjusted.facePriority = false
            controls = adjusted
            exposureBias = 0
            if camera.eyeFocusEnabled { engine.setEyeFocus(false) }
            applyControls()
        }
        let center = CGPoint(x: 0.5, y: 0.5)
        let targets: [Int?] = camera.dualEnabled ? [0, 1] : [nil]
        for index in targets {
            engine.focus(at: center, locked: false, dualIndex: index)
            if camera.dualEnabled || controls.automaticExposure {
                engine.focus(at: center, locked: false, dualIndex: index, exposureOnly: true)
            }
        }
    }

    func resetControls() {
        photoAspect = .full
        resetTemporarySettings()
    }
    private func resetCameraAdjustments() {
        clearModeAdvice()
        captureStyle = "Auto"
        engine.setAnalysis("Off")
        engine.setEyeFocus(false)
        controls = CameraControls()
        exposureBias = 0
        dualBrightness = [0, 0]
        exposurePointOnly = false
        if camera.dualEnabled {
            for index in 0..<2 { engine.focus(at: CGPoint(x: 0.5, y: 0.5), locked: false, dualIndex: index) }
        }
        applyControls()
    }
    private var exposureBeforeAction: CameraControls?

    // End a preset without performing a full camera reset. Action owns the fast
    // shutter and ISO, but focus, white balance, timer and metering are independent.
    private func clearPhotoStyle() {
        let wasAction = captureStyle == "Action"
        burstEnabled = false
        captureStyle = "Auto"
        clearModeAdvice()
        if wasAction {
            let original = exposureBeforeAction ?? CameraControls()
            controls.automaticExposure = original.automaticExposure
            controls.shutterSeconds = original.shutterSeconds
            controls.iso = original.iso
            applyControls()
        }
        exposureBeforeAction = nil
    }

    private func actionPreset() {
        guard !panoramaSelected, mode == .photo, camera.customExposureAvailable, !camera.dualEnabled, canConfigure else { return }
        if captureStyle != "Action" { exposureBeforeAction = controls }
        engine.setDepthEnabled(false)
        controls.iso = min(camera.maxISO, max(camera.minISO, camera.currentISO * Float(camera.currentShutter * 500)))
        controls.shutterSeconds = 1.0 / 500
        controls.automaticExposure = false
        burstEnabled = true
        applyControls()
        captureStyle = "Action"
        modeAdvice = "Action · 3 shots at 1/500 s. Dim light may look noisy or dark."
    }

    func setNightEnabled(_ enabled: Bool) {
        guard !panoramaSelected else { modeAdvice = "Night is available in Photo mode."; return }
        guard canConfigure, mode == .photo else { return }
        if !enabled {
            if captureStyle == "Night" { clearPhotoStyle() }
            return
        }
        clearPhotoStyle()
        if camera.dualEnabled {
            setDualMode(.detail)
        } else {
            engine.setDepthEnabled(false)
            engine.setAnalysis("Off")
            setEyeFocus(false)
            applyControls()
        }
        captureStyle = "Night"
        modeAdvice = "Hold still for Night. Pixda combines matching shots and keeps a reference photo."
    }

    var canConfigure: Bool { !browsingPhotos && !clearingRecent && !busy && !configuring && !hasPendingCapture && !camera.recording }

    func activate(_ tool: QuickCaptureTool) {
        guard canConfigure else { return }
        guard !panoramaSelected else { modeAdvice = "Photo styles are available in Photo mode. Switch to Photo to use this feature."; return }
        if tool == .night && camera.dualEnabled { setNightEnabled(true); return }
        if camera.dualEnabled && tool != .dual { message = "Switching from Dual Shot to single-camera Photo for this feature." }
        else if camera.videoMode { message = "Switching from Video to Photo for this feature." }
        else if tool == .dual && (burstEnabled || camera.eyeFocusEnabled || camera.analysisMode != "Off") {
            message = "Dual Shot turns off burst, eye tracking, and viewfinder guides."
        }
        pendingTool = tool
        continueTool()
    }

    private func continueTool() {
        guard let tool = pendingTool, !configuring else { return }
        if camera.videoMode {
            engine.setVideoMode(false, revision: beginConfiguration())
            return
        }
        if camera.dualEnabled {
            engine.setDualEnabled(false, revision: beginConfiguration())
            return
        }
        if let lens = camera.fallbackLens(for: tool) {
            engine.select(lens.id, revision: beginConfiguration())
            return
        }
        pendingTool = nil
        switch tool {
        case .action:
            if camera.customExposureAvailable { actionPreset() }
            else { message = "Action needs a camera with manual exposure support." }
        case .night: setNightEnabled(true)
        case .dual:
            if camera.dualAvailable { setDualEnabled(true) }
            else { message = "Dual Shot is unavailable on this device." }
        case .depth:
            if camera.depthAvailable {
                clearPhotoStyle()
                // Keep depth's auxiliary image and the saved photo in identical geometry.
                photoAspect = .full
                engine.setDepthEnabled(true); message = "Depth capture ready"
            }
            else { message = "Depth is unavailable with this camera format." }
        case .eye:
            if camera.eyeFocusAvailable { setEyeFocus(true); message = "Eye focus ready" }
            else { message = "Eye focus is unavailable with this camera." }
        case .burst:
            clearPhotoStyle()
            engine.setDepthEnabled(false)
            burstEnabled = true
            modeAdvice = "Three photos, then choose your favorite."
        case .automatic:
            clearPhotoStyle()
            message = "Ready to aim and shoot"
        }
    }

    func resetTemporarySettings() {
        if panoramaSelected { panoramaReference = nil }
        clearModeAdvice()
        panoramaSelected = false
        timerSeconds = 0
        exposureBeforeAction = nil
        burstEnabled = false
        captureStyle = "Auto"
        // Framing is a persistent composition choice, rather than a temporary style.
        resetCameraAdjustments()
        engine.setDepthEnabled(false)
    }

    func enteredBackground() { saveSetup(); nightWork?.cancel(); panoramaWake?.yield(()); longExposureDelay?.cancel() }


    init(saver: PhotoSaving = PhotoLibrarySaver(), store: CaptureStore = CaptureStore()) {
        self.store = store
        self.saver = saver
        CameraLaunchPreferences.prepareOnce()
        haptics = UserDefaults.standard.bool(forKey: "camera.haptics")
        lastRearLensID = UserDefaults.standard.string(forKey: "camera.preferredRearLens")
        if let data = UserDefaults.standard.data(forKey: CameraLaunchPreferences.setupKey) {
            launchSetup = try? JSONDecoder().decode(SavedCameraSetup.self, from: data)
        }
        restoredLens = launchSetup != nil
        settingsObservation = objectWillChange.sink { [weak self] _ in
            self?.scheduleSetupSave()
        }
        engine.onCaptureProgress = { [weak self] progress in
            Task { @MainActor [weak self] in
                guard let self, self.expectingCaptureProgress else { return }
                self.message = progress
            }
        }
        engine.onWarning = { [weak self] warning in Task { @MainActor [weak self] in self?.message = warning } }
        engine.onAnalysis = { [weak self] image, bins in
            Task { @MainActor [weak self] in
                guard let self, self.active else { return }
                self.guides.image = image; self.guides.histogram = bins
            }
        }
        Task {
            await PanoramaFileStore.cleanupAbandonedStacks()
            await restoreCaptures()
        }
        engine.onMeter = { [weak self] meter in
            Task { @MainActor [weak self] in
                guard let self, meter.configurationRevision == self.configurationRevision else { return }
                var updated = self.camera
                updated.exposureLabel = meter.exposureLabel
                updated.focusLabel = meter.focusLabel
                updated.currentISO = meter.currentISO
                updated.currentShutter = meter.currentShutter
                updated.flashAvailable = meter.flashAvailable
                updated.focusLocked = meter.focusLocked
                updated.focusStates = meter.focusStates
                updated.cooling = meter.cooling
                if self.camera.exposureLabel != updated.exposureLabel || self.camera.focusLabel != updated.focusLabel ||
                    self.camera.currentISO != updated.currentISO || self.camera.currentShutter != updated.currentShutter ||
                    self.camera.flashAvailable != updated.flashAvailable ||
                    self.camera.focusLocked != updated.focusLocked || self.camera.focusStates != updated.focusStates ||
                    self.camera.cooling != updated.cooling {
                    self.camera = updated
                }
                let advice = self.mode == .photo && self.camera.running
                    ? SceneAdvice.text(shutter: meter.currentShutter, iso: meter.currentISO,
                                       dual: self.camera.dualEnabled, night: self.captureStyle == "Night", panorama: self.panoramaSelected) : nil
                if advice == self.adviceCandidate { self.adviceSamples += 1 }
                else { self.adviceCandidate = advice; self.adviceSamples = 1 }
                if self.adviceSamples >= 3 && self.sceneAdvice != advice { self.sceneAdvice = advice }
                self.restoreSetupIfReady()
                if self.active && !self.camera.dualEnabled && self.controlsNeedApply &&
                    self.controlsTask == nil && self.canConfigure {
                    self.applyControls()
                }
            }
        }
        engine.onMovie = { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.recordingRequested = false
                switch result {
                case .success(let url): self.pendingVideo = url; await self.savePending()
                case .failure(let error): self.message = error.localizedDescription; self.busy = false
                }
                self.endBackgroundTask()
            }
        }
        engine.onChange = { [weak self] snapshot in
            Task { @MainActor [weak self] in self?.receive(snapshot) }
        }
    }

    private func receive(_ snapshot: CameraSnapshot) {
        // Ignore reports queued before a lens or mode change. Only the new
        // configuration can unlock the shutter or advance setup restoration.
        guard snapshot.configurationRevision == configurationRevision else { return }
        let leavingDual = camera.dualEnabled && !snapshot.dualEnabled
        if !snapshot.running || snapshot.previewUnavailable || snapshot.videoMode != camera.videoMode ||
            snapshot.selectedID != camera.selectedID || snapshot.dualEnabled != camera.dualEnabled {
            deferredActions.cancel()
            cancelCountdown()
        }
        if snapshot.running, !snapshot.previewUnavailable, let warning = snapshot.message,
           !hasPendingCapture && !busy {
            message = warning
        }
        if snapshot.recording && recordingStarted == nil { recordingStarted = Date() }
        if !snapshot.recording { recordingStarted = nil }
        camera = snapshot
        if snapshot.videoMode, let quality = snapshot.videoQuality {
            videoWidth = quality.width
            videoFPS = quality.fps
        }
        // Keep the camera locked and the UI in Video during intermediate photo
        // configurations. Each step gets its own revision to reject stale updates.
        if let step = videoFlip {
            videoFlip = nil
            if active && !busy && !hasPendingCapture && snapshot.running &&
                !snapshot.videoMode && !snapshot.previewUnavailable {
                if case .leavingVideo(let target) = step, snapshot.message == nil {
                    videoFlip = .changingLens
                    engine.select(target.id, revision: beginConfiguration(switchingLens: true))
                } else {
                    // Reconnect Video on the previous lens if switching failed.
                    engine.setVideoMode(true, width: videoWidth, fps: videoFPS,
                                        revision: beginConfiguration(switchingLens: true))
                }
                return
            }
        }
        switchingLens = false
        configuring = false
        mode = snapshot.videoMode ? .video : .photo
        if preparingMode != nil {
            preparingMode = nil
            if let panorama = requestedPanorama {
                requestedPanorama = nil
                if mode == .photo {
                    let resumeDual = resumeDualAfterVideo
                    resumeDualAfterVideo = false
                    if panorama { enablePanorama() }
                    if resumeDual && active && canConfigure && cameraArrangement == .single && !snapshot.cooling &&
                        snapshot.message == nil && snapshot.running && snapshot.dualAvailable {
                        setDualEnabled(true)
                        if configuring { return }
                    }
                }
            }
            if let failure = snapshot.message { message = failure }
        }
        if snapshot.recording && recordingRequested {
            busy = false
            recordingRequested = false
            message = nil
            UIAccessibility.post(notification: .announcement, argument: snapshot.audioRecording ? "Recording started" : "Recording started without sound")
        }
        if leavingDual && controlsNeedApply && !snapshot.videoMode && canConfigure && modeAfterDual == nil {
            applyControls()
        }
        if let failure = snapshot.message, modeAfterDual != nil {
            modeAfterDual = nil
            resumeDualAfterVideo = false
            message = failure
        }
        if let selected = modeAfterDual, !snapshot.dualEnabled {
            modeAfterDual = nil
            selectMode(selected)
            return
        }
        if !restoredLens && !snapshot.lenses.isEmpty {
            restoredLens = true
            if let id = lastRearLensID,
               snapshot.lenses.contains(where: { $0.id == id && !$0.isFront }), id != snapshot.selectedID {
                engine.select(id, revision: beginConfiguration())
                return
            }
        }
        if let failure = snapshot.message, pendingTool != nil {
            pendingTool = nil
            message = failure
        } else { continueTool() }
        restoreSetupIfReady()
    }

    var selectedLens: CameraLens? { camera.lenses.first { $0.id == camera.selectedID } }
    var canCapture: Bool { camera.running && !camera.previewUnavailable && canConfigure && mode == .photo }
    var canSwitch: Bool { camera.running && canConfigure && !camera.dualEnabled && !camera.videoMode }

    func setEyeFocus(_ enabled: Bool) {
        guard !busy, !configuring, !hasPendingCapture else { return }
        if enabled {
            controls.automaticFocus = true
            applyControls()
        }
        engine.setEyeFocus(enabled)
    }

    func setBrowsingPhotos(_ value: Bool) {
        guard browsingPhotos != value else { return }
        browsingPhotos = value
        if value { deferredActions.cancel(); engine.stop() }
        else if canResumePreview { engine.start() }
    }

    func setActive(_ value: Bool) {
        if !value {
            deferredActions.cancel()
            saveSetup()
            nightWork?.cancel(); panoramaWake?.yield(()); longExposureDelay?.cancel()
            controlsTask?.cancel(); controlsTask = nil
            messageTask?.cancel(); messageTask = nil
            if let message, Self.isBriefStatus(message) { self.message = nil }
            guides.image = nil; guides.histogram = []
            sceneAdvice = nil; adviceCandidate = nil; adviceSamples = 0
        }
        active = value
        storageTask?.cancel()
        if value {
            storageTask = Task { [weak self] in
                while !Task.isCancelled {
                    await self?.refreshStorage()
                    do { try await Task.sleep(nanoseconds: 15_000_000_000) } catch { return }
                }
            }
        }
        if !value { cancelCountdown() }
        permission = AVCaptureDevice.authorizationStatus(for: .video)
        let processingFrames = captureActivity == .processing && (nightWork != nil || (burstEnabled && busy))
        if canResumePreview && !processingFrames {
            engine.start()
            if !camera.dualEnabled && controlsNeedApply && canConfigure { applyControls() }
        } else { engine.stop() }
    }

    private func refreshStorage() async {
        let bytes = await store.availableBytes()
        guard active, !Task.isCancelled else { return }
        if availableStorage != bytes { availableStorage = bytes }
        if lowStorage && camera.recording && (bytes ?? .max) < 150_000_000 {
            engine.stopRecording()
            message = "Recording stopped to protect the remaining storage."
        }
    }

    func requestCamera() async {
        guard !requestingPermission else { return }
        requestingPermission = true
        _ = await AVCaptureDevice.requestAccess(for: .video)
        requestingPermission = false
        permission = AVCaptureDevice.authorizationStatus(for: .video)
        if canResumePreview { engine.start() }
    }

    func selectZoom(_ choice: ZoomShortcut) {
        if mode == .video {
            guard canConfigure, camera.running, let zoom = camera.zooms.first,
                  choice.value >= zoom.minimum, choice.value <= zoom.maximum else { return }
            engine.setZoom(choice.value, deviceID: zoom.deviceID, animated: !UIAccessibility.isReduceMotionEnabled)
        } else { select(choice.lens, zoom: choice.multiplier) }
    }

    func select(_ lens: CameraLens, zoom: Double? = nil) {
        guard canSwitch else { return }
        if !lens.isFront {
            lastRearLensID = lens.id
            UserDefaults.standard.set(lens.id, forKey: "camera.preferredRearLens")
        }
        engine.select(lens.id, zoom: zoom, revision: beginConfiguration(switchingLens: lens.id != camera.selectedID))
    }

    var cameraArrangement: CameraArrangement {
        if camera.dualEnabled { return .dual }
        return selectedLens?.isFront == true ? .selfie : .single
    }

    func supportsArrangement(_ choice: CameraArrangement) -> Bool {
        switch choice {
        case .dual: return camera.dualAvailable
        case .single, .selfie: return camera.lenses.contains { $0.isFront == (choice == .selfie) }
        }
    }

    private var rearArrangementBeforeSelfie: CameraArrangement = .single

    var flipDestination: CameraArrangement {
        if cameraArrangement != .selfie { return .selfie }
        if mode == .video { return .single }
        return supportsArrangement(rearArrangementBeforeSelfie) ? rearArrangementBeforeSelfie : .single
    }

    private func arrangementLens(_ choice: CameraArrangement) -> CameraLens? {
        let candidates = camera.lenses.filter { $0.isFront == (choice == .selfie) }
        return candidates.first(where: { $0.id == lastRearLensID })
            ?? candidates.first(where: { $0.name == "Wide" }) ?? candidates.first
    }

    func chooseArrangement(_ choice: CameraArrangement) {
        guard canConfigure, camera.running, supportsArrangement(choice), choice != cameraArrangement else { return }
        if mode == .video {
            guard active, !camera.previewUnavailable, choice != .dual,
                  let target = arrangementLens(choice) else { return }
            if let selectedLens, !selectedLens.isFront { lastRearLensID = selectedLens.id }
            videoFlip = .leavingVideo(target)
            preparingMode = .video
            engine.setVideoMode(false, revision: beginConfiguration(switchingLens: true))
            return
        }
        if choice == .selfie { rearArrangementBeforeSelfie = cameraArrangement }
        if !camera.dualEnabled, let selectedLens, !selectedLens.isFront { lastRearLensID = selectedLens.id }
        if choice == .dual { setDualEnabled(true); return }
        guard let target = arrangementLens(choice) else { return }
        if camera.dualEnabled {
            engine.setDualEnabled(false, singleLensID: target.id, revision: beginConfiguration(switchingLens: true))
        } else {
            select(target)
        }
    }

    func capture() {
        guard canCapture else { return }
        captureAspect = effectivePhotoAspect
        captureActivity = .taking
        busy = true
        if panoramaSelected { capturePanorama(); return }
        if captureStyle == "Long Exposure" && !camera.dualEnabled { captureLongExposure(); return }
        if captureStyle == "Night" { captureNight(); return }
        if burstEnabled && !camera.dualEnabled {
            message = "Capturing burst…"
            engine.captureBurst { [weak self] result in
                switch result {
                case .failure(let error):
                    Task { @MainActor [weak self] in self?.busy = false; self?.message = error.localizedDescription }
                case .success(let rawPhotos):
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        let photos = rawPhotos.map { $0.framed(aspect: self.captureAspect) }
                        guard var recovery = photos.first else {
                            self.busy = false; self.message = "No burst photos were returned. Try again."; return
                        }
                        self.captureActivity = .processing
                        self.engine.stop()
                        recovery.companions = Array(photos.dropFirst())
                        recovery.warning = "Recovered burst: saving keeps every frame."
                        do { try await self.store.stage(recovery); self.recoveryProtected = true }
                        catch { self.recoveryProtected = false }
                        PhotoRanker.recommend(photos) { index in
                            Task { @MainActor [weak self] in
                                guard let self else { return }
                                self.burstPhotos = photos
                                var previews: [UIImage] = []
                                for photo in photos {
                                    previews.append(await CapturePreviewDecoder.image(photo.data, maxSize: 1200, aspect: photo.aspectRatio) ?? UIImage())
                                }
                                self.burstPreviews = previews
                                self.selectedBurstIndex = max(0, index)
                                self.recommendedBurstIndex = index
                                self.busy = false
                                self.message = self.recoveryProtected ? "Choose your favorite" : "Keep Pixda open: these frames could not be protected on disk. Free storage, then save."
                                self.reviewingBurst = true
                            }
                        }
                    }
                }
            }
            return
        }
        message = "Capturing…"
        expectingCaptureProgress = true
        engine.capture { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                switch result {
                case .success(let photo):
                    self.expectingCaptureProgress = false
                    self.pendingPhoto = photo.framed(aspect: self.captureAspect)
                    await self.savePending()
                case .failure(let error):
                    self.expectingCaptureProgress = false
                    self.message = error.localizedDescription
                    self.busy = false
                }
            }
        }
    }

    @Published private(set) var panoramaRecovery: PanoramaFileStore.Journal?
    private var panoramaWake: AsyncStream<Void>.Continuation?
    private var panoramaUndoRequested = false
    var canUndoPanorama: Bool { panoramaRunning && panoramaMethod == .stitch && panoramaFrames > 1 && !panoramaTakingPhoto && !finishPanoramaRequested }
    func undoPanorama() {
        guard canUndoPanorama else { return }
        panoramaUndoRequested = true
        panoramaTakingPhoto = true
        panoramaWake?.yield(())
    }
    @Published private(set) var panoramaReference: UIImage?
    @Published var panoramaMethod: PanoramaMethod = .sweep
    @Published private(set) var panoramaTakingPhoto = false
    private var panoramaPhotoRequested = false
    var canFinishPanorama: Bool {
        panoramaRunning && !finishPanoramaRequested && PanoramaPolicy.canFinish(frames: panoramaFrames, takingPhoto: panoramaTakingPhoto)
    }
    func finishPanorama(automatic: Bool = false) {
        guard panoramaRunning else { return }
        if !automatic && panoramaMethod == .stitch && !canFinishPanorama {
            message = "Take at least 3 overlapping photos before finishing."
            return
        }
        finishPanoramaRequested = true
        panoramaWake?.yield(())
    }
    @Published var panoramaDirection: PanoramaDirection = .right
    @Published private(set) var panoramaRunning = false
    @Published private(set) var panoramaFrames = 0
    @Published private(set) var panoramaElapsed = 0
    private var finishPanoramaRequested = false
    private let panoramaMotion = CMMotionManager()
    func enablePanorama() {
        guard canConfigure, mode == .photo, !panoramaSelected else { return }
        controlsTask?.cancel(); controlsTask = nil
        resetTemporarySettings()
        panoramaSelected = true
    }
    func disablePanorama() {
        guard canConfigure else { return }
        clearModeAdvice()
        deferredActions.cancel()
        panoramaSelected = false
        panoramaReference = nil
    }
    private func capturePanorama() {
        let token = NightWorkCancellation(); nightWork = token
        let paired = camera.dualEnabled, direction = panoramaDirection
        let method = panoramaMethod
        panoramaReference = nil
        panoramaPhotoRequested = true; panoramaTakingPhoto = method == .stitch
        panoramaRunning = true; finishPanoramaRequested = false; panoramaFrames = 0; panoramaElapsed = 0
        panoramaUndoRequested = false
        let wake = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        panoramaWake = wake.continuation
        Task { [weak self] in
            guard let self else { return }
            let directory = PanoramaFileStore.recoveryDirectory
            var iterator = wake.stream.makeAsyncIterator()
            let deadline = Task { @MainActor [weak self] in
                do { try await Task.sleep(nanoseconds: UInt64(method.maximumSeconds) * 1_000_000_000) }
                catch { return }
                self?.finishPanorama(automatic: true)
            }
            let memoryObserver = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
                token.cancel(); wake.continuation.yield(())
            }
            let thermalObserver = NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { _ in
                if token.cancelled { wake.continuation.yield(()) }
            }
            var original: CapturedPhoto?
            var files = [[URL]](repeating: [], count: paired ? 2 : 1)
            var labels: [String] = []
            var bytes = 0, startedSequence = false
            var stopNotice: String?
            defer {
                self.panoramaMotion.stopDeviceMotionUpdates()
                if startedSequence { self.engine.endLongExposure() }
                deadline.cancel()
                NotificationCenter.default.removeObserver(memoryObserver)
                NotificationCenter.default.removeObserver(thermalObserver)
                wake.continuation.finish(); self.panoramaWake = nil
                self.panoramaReference = nil
                self.panoramaRunning = false; self.panoramaTakingPhoto = false; self.panoramaPhotoRequested = false; self.nightWork = nil
                if self.canResumePreview { self.engine.start() }
            }
            do {
                guard await withCheckedContinuation({ continuation in self.engine.beginPanorama { continuation.resume(returning: $0) } }) else { throw CameraFailure.unavailable }
                startedSequence = true
                if self.panoramaMotion.isDeviceMotionAvailable {
                    self.panoramaMotion.deviceMotionUpdateInterval = 0.1
                    self.panoramaMotion.startDeviceMotionUpdates()
                }
                let started = ProcessInfo.processInfo.systemUptime
                var initialGravity: CMAcceleration?
                while self.panoramaFrames < PanoramaPolicy.maximumFrames {
                    guard self.active, !token.cancelled else { throw CancellationError() }
                    self.panoramaElapsed = Int(ProcessInfo.processInfo.systemUptime - started)
                    if self.finishPanoramaRequested || self.panoramaElapsed >= method.maximumSeconds { break }
                    if self.panoramaUndoRequested {
                        self.panoramaUndoRequested = false
                        if self.panoramaFrames > 1 {
                            let removed = files.compactMap { $0.last }
                            let updated = files.map { Array($0.dropLast()) }
                            let journal = PanoramaFileStore.Journal(files: updated.map { $0.map(\.lastPathComponent) }, labels: labels, direction: direction.rawValue)
                            try await PanoramaFileStore.checkpoint(journal)
                            self.panoramaRecovery = journal
                            files = updated
                            PanoramaFileStore.deleteFiles(removed)
                            self.panoramaFrames -= 1
                            bytes = try await PanoramaFileStore.byteCount(files.flatMap { $0 })
                            if let file = files.first?.last, let thumbnail = try? await PanoramaFileStore.thumbnailFile(file) {
                                self.panoramaReference = UIImage(data: thumbnail)
                            } else { self.panoramaReference = nil }
                            self.message = "Last photo removed. Line up with the previous photo and retake."
                        }
                        self.panoramaTakingPhoto = false
                    }
                    if method == .stitch && !self.panoramaPhotoRequested {
                        _ = await iterator.next()
                        continue
                    }
                    if let motion = self.panoramaMotion.deviceMotion {
                        if initialGravity == nil { initialGravity = motion.gravity }
                        let rate = motion.rotationRate
                        let speed = sqrt(rate.x * rate.x + rate.y * rate.y + rate.z * rate.z)
                        let g = initialGravity ?? motion.gravity
                        let tilt = sqrt(pow(g.x - motion.gravity.x, 2) + pow(g.y - motion.gravity.y, 2) + pow(g.z - motion.gravity.z, 2))
                        if let warning = PanoramaPolicy.motionWarning(speed: speed, tilt: tilt) {
                            self.message = warning
                            try await Task.sleep(nanoseconds: 120_000_000); continue
                        }
                    }
                    self.panoramaPhotoRequested = false
                    self.message = method == .sweep
                        ? "Sweep slowly " + direction.rawValue.lowercased() + " · tap the shutter to finish"
                        : "Taking photo… hold steady"
                    let captureStart = ProcessInfo.processInfo.systemUptime
                    let photo: CapturedPhoto = try await withCheckedThrowingContinuation { continuation in
                        self.engine.capture(panorama: true) { continuation.resume(with: $0) }
                    }
                    if original == nil {
                        original = photo; self.pendingPhoto = photo
                        try await self.stagePendingPhotoIfNeeded(); self.recoveryProtected = true
                    }
                    guard self.active, !token.cancelled else { throw CancellationError() }
                    let parts = [photo] + photo.companions
                    guard parts.count == files.count else { throw PanoramaFailure.changedCamera }
                    let added = parts.reduce(0) { $0 + $1.data.count }
                    if bytes + added > PanoramaPolicy.maximumDiskBytes {
                        stopNotice = "Capture stopped at the storage limit; panorama coverage may be shorter than intended."
                        break
                    }
                    if method == .stitch && self.panoramaFrames > 0 {
                        let accepted = try await PanoramaStitcher.checkOverlap(
                            previous: files.compactMap { $0.last }, next: parts.map { $0.data },
                            direction: direction, cancellation: token)
                        guard self.active, !token.cancelled else { throw CancellationError() }
                        if !accepted {
                            self.panoramaTakingPhoto = false
                            self.message = "Not enough matching overlap. Move back toward the previous photo, keep level, and retake."
                            continue
                        }
                    }
                    let stored = try await PanoramaFileStore.write(parts.map { $0.data }, directory: directory, frame: self.panoramaFrames)
                    for (index, file) in stored.enumerated() { files[index].append(file) }
                    if method == .stitch {
                        if let thumbnail = try? await PanoramaFileStore.thumbnail(photo.data) {
                            self.panoramaReference = UIImage(data: thumbnail)
                        } else { self.panoramaReference = nil }
                    }
                    if labels.isEmpty { labels = parts.map { $0.lensLabel ?? "Camera" } }
                    let journal = PanoramaFileStore.Journal(files: files.map { $0.map(\.lastPathComponent) }, labels: labels, direction: direction.rawValue)
                    try await PanoramaFileStore.checkpoint(journal)
                    self.panoramaRecovery = journal
                    bytes += added; self.panoramaFrames += 1
                    if method == .stitch {
                        self.panoramaTakingPhoto = false
                        self.message = "Overlap two-thirds · tap shutter for next photo"
                    }
                    let pause = max(0, 0.45 - (ProcessInfo.processInfo.systemUptime - captureStart))
                    if pause > 0 { try await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000)) }
                }
                if stopNotice == nil && (self.panoramaFrames >= PanoramaPolicy.maximumFrames || self.panoramaElapsed >= method.maximumSeconds || (self.finishPanoramaRequested && ProcessInfo.processInfo.systemUptime - started >= Double(method.maximumSeconds))) {
                    stopNotice = "Capture stopped at the time or photo limit; panorama coverage may be shorter than intended."
                }
                if var journal = self.panoramaRecovery, let stopNotice {
                    journal.stopNotice = stopNotice
                    try await PanoramaFileStore.checkpoint(journal)
                    self.panoramaRecovery = journal
                }
                self.panoramaRunning = false; self.panoramaMotion.stopDeviceMotionUpdates()
                self.captureActivity = .processing; self.engine.stop()
                self.message = paired ? "Finishing two panoramas, one lens at a time…" : "Finishing panorama…"
                var result = try await PanoramaStitcher.process(files: files, labels: labels, direction: direction, cancellation: token)
                if let stopNotice { result.warning = [result.warning, stopNotice].compactMap { $0 }.joined(separator: " ") }
                self.pendingPhoto = result
                try await self.stagePendingPhotoIfNeeded()
                if var journal = self.panoramaRecovery {
                    journal.readyToSave = true
                    try await PanoramaFileStore.checkpoint(journal)
                    self.panoramaRecovery = journal
                }
                await self.savePending()
            } catch {
                self.panoramaRunning = false
                if self.panoramaRecovery != nil {
                    self.busy = false
                    self.message = "Panorama shots are protected on this iPhone. Retry to finish stitching, or discard the session. Check Photos before retrying an interrupted save."
                } else if var reference = original {
                    reference.warning = "Panorama could not finish; saved the starting photo\(paired ? " pair" : "") instead. " + error.localizedDescription
                    self.pendingPhoto = reference; await self.savePending()
                } else { self.busy = false; self.message = error.localizedDescription }
            }
        }
    }

    @Published var longExposureStyle: LongExposureStyle = .sky
    @Published var longExposureSeconds = 30.0
    @Published private(set) var longExposureRunning = false
    private var finishLongExposureRequested = false
    private var longExposureDelay: Task<Void, Error>?
    func finishLongExposure() {
        finishLongExposureRequested = true
        longExposureDelay?.cancel()
    }
    func enableLongExposure() {
        guard canConfigure, mode == .photo, !camera.dualEnabled, !panoramaSelected else { return }
        clearPhotoStyle()
        engine.setDepthEnabled(false)
        engine.setAnalysis("Off"); engine.setEyeFocus(false)
        applyControls()
        captureStyle = "Long Exposure"
        modeAdvice = "Use a tripod. Set focus and exposure before starting."
    }
    private func captureLongExposure() {
        let work = NightWorkCancellation(); nightWork = work
        let style = longExposureStyle, duration = LongExposureLimits.duration(longExposureSeconds)
        longExposureRunning = true; finishLongExposureRequested = false
        Task { [weak self] in
            guard let self else { return }
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("camera-xt-stack-" + UUID().uuidString, isDirectory: true)
            var reference: CapturedPhoto?
            var files: [URL] = []
            var bytes = 0
            var sequenceBegan = false
            defer {
                if sequenceBegan { self.engine.endLongExposure() }
                PanoramaFileStore.remove(directory)
                self.longExposureDelay?.cancel(); self.longExposureDelay = nil
                self.nightWork = nil; self.longExposureRunning = false
                if self.canResumePreview { self.engine.start() }
            }
            do {
                guard await withCheckedContinuation({ continuation in self.engine.beginLongExposure { continuation.resume(returning: $0) } }) else { throw CameraFailure.unavailable }
                sequenceBegan = true
                let started = ProcessInfo.processInfo.systemUptime
                while files.count < LongExposureLimits.frameCount && bytes < LongExposureLimits.diskBytes {
                    guard self.active, !work.cancelled else { throw CancellationError() }
                    if !files.isEmpty && (self.finishLongExposureRequested || ProcessInfo.processInfo.systemUptime - started >= duration) { break }
                    let frameStart = ProcessInfo.processInfo.systemUptime
                    self.message = "\(style.rawValue) · \(Int(frameStart - started)) / \(Int(duration)) s · \(files.count) frames"
                    let photo: CapturedPhoto = try await withCheckedThrowingContinuation { continuation in
                        self.engine.capture(night: true) { continuation.resume(with: $0) }
                    }
                    if reference == nil {
                        var original = photo.framed(aspect: self.captureAspect); original.lensLabel = "\(photo.lensLabel ?? "Camera") · Reference"
                        reference = original; self.pendingPhoto = original
                        try await self.stagePendingPhotoIfNeeded(); self.recoveryProtected = true
                    }
                    guard self.active, !work.cancelled else { throw CancellationError() }
                    guard bytes + photo.data.count <= LongExposureLimits.diskBytes else { break }
                    let written = try await PanoramaFileStore.write([photo.data], directory: directory, frame: files.count)
                    files.append(contentsOf: written); bytes += photo.data.count
                    guard self.active, !work.cancelled else { throw CancellationError() }
                    let interval = max(0, duration / Double(LongExposureLimits.frameCount) - (ProcessInfo.processInfo.systemUptime - frameStart))
                    if interval > 0 && !self.finishLongExposureRequested {
                        let delay = Task { try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000)) }
                        self.longExposureDelay = delay
                        do { try await delay.value }
                        catch {
                            guard self.finishLongExposureRequested && self.active && !work.cancelled else { throw CancellationError() }
                        }
                        self.longExposureDelay = nil
                    }
                }
                self.longExposureRunning = false; self.captureActivity = .processing
                self.engine.stop()
                self.message = "Combining \(files.count) frames on this iPhone…"
                var output = try await LongExposureRenderer.process(files, style: style, cancellation: work)
                if let reference { output.companions = [reference] }
                self.pendingPhoto = output.framed(aspect: self.captureAspect)
                await self.savePending()
            } catch {
                self.longExposureRunning = false
                if let reference {
                    var recovered = reference
                    recovered.warning = "Sequence ended: saved the reference original. \(error is CancellationError ? "Capture interrupted." : error.localizedDescription)"
                    self.pendingPhoto = recovered
                    await self.savePending()
                } else { self.busy = false; self.message = error.localizedDescription }
            }
        }
    }

    private func captureNight() {
        let work = NightWorkCancellation()
        nightWork = work
        expectingCaptureProgress = true
        message = "Night · hold still"
        engine.captureNight(cancellation: work) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.expectingCaptureProgress = false
                defer { self.nightWork = nil }
                switch result {
                case .failure(let error):
                    self.busy = false
                    self.message = error.localizedDescription
                case .success(let frames):
                    let references = NightPhotoProcessor.references(frames).map { $0.framed(aspect: self.captureAspect) }
                    guard var protected = references.first else {
                        self.busy = false; self.message = "Night did not return a photo."; return
                    }
                    protected.companions = Array(references.dropFirst())
                    protected.warning = "Night reference original(s) recovered."
                    self.pendingPhoto = protected
                    do {
                        try await self.stagePendingPhotoIfNeeded()
                        self.recoveryProtected = true
                    } catch {
                        self.busy = false
                        self.message = "Night originals could not be protected. Keep the app open and retry saving."
                        return
                    }
                    // Release live camera work while the bounded image merge runs.
                    self.engine.stop()
                    if !self.active { work.cancel() }
                    self.message = "Night · checking alignment and preserving detail…"
                    self.captureActivity = .processing
                    if let photo = await NightPhotoProcessor.process(frames, cancellation: work) {
                        self.pendingPhoto = photo.framed(aspect: self.captureAspect)
                    }
                    await self.savePending()
                    if self.canResumePreview { self.engine.start() }
                }
            }
        }
    }

    func saveBurst(all: Bool) async {
        guard reviewingBurst, !busy, burstPhotos.indices.contains(selectedBurstIndex) else { return }
        var photo = burstPhotos[selectedBurstIndex]
        if all {
            photo.companions = burstPhotos.enumerated().filter { $0.offset != selectedBurstIndex }.map(\.element)
        }
        pendingPhoto = photo
        burstPhotos = []
        burstPreviews = []
        reviewingBurst = false
        await savePending()
        if canResumePreview { engine.start() }
    }

    var canSavePanoramaPhoto: Bool {
        canUseRecovery && !saveNeedsConfirmation && panoramaRecovery?.saved == false && panoramaRecovery?.readyToSave == false && pendingPhoto != nil
    }
    func saveAvailablePanoramaPhoto() async {
        guard canSavePanoramaPhoto, var journal = panoramaRecovery else { return }
        busy = true
        do {
            pendingPhoto?.warning = "Available photo saved. Panorama could not be completed."
            try await stagePendingPhotoIfNeeded()
            journal.readyToSave = true
            try await PanoramaFileStore.checkpoint(journal)
            panoramaRecovery = journal
            await savePending()
        } catch {
            message = "Could not prepare the recovered photo. Your shots are still protected."
        }
        busy = false
        restoreSetupIfReady()
    }

    func retrySave(confirmPossibleDuplicate: Bool = false) async {
        guard canUseRecovery else { return }
        guard !saveNeedsConfirmation || confirmPossibleDuplicate else {
            message = "This capture may already be in Photos. Check before saving another copy."
            return
        }
        saveNeedsConfirmation = false
        recoveryActionRunning = true
        defer {
            recoveryActionRunning = false
            restoreSetupIfReady()
        }
        if recoveryReadFailed { restoring = true; await restoreCaptures(); return }
        if panoramaRecovery?.saved == true {
            do {
                try await store.discard()
                try await PanoramaFileStore.clear()
                panoramaRecovery = nil; pendingPhoto = nil; pendingVideo = nil; recoveryProtected = false
                message = "Saved panorama cleanup completed."
            }
            catch { message = "Saved to Photos. Could not finish local cleanup." }
            return
        }
        if let journal = panoramaRecovery, !journal.readyToSave {
            busy = true; captureActivity = .processing
            let work = NightWorkCancellation(); nightWork = work
            defer { nightWork = nil; busy = false; if canResumePreview { engine.start() } }
            engine.stop()
            do {
                var photo = try await PanoramaStitcher.process(files: journal.urls(in: PanoramaFileStore.recoveryDirectory),
                    labels: journal.labels, direction: PanoramaDirection(rawValue: journal.direction) ?? .right, cancellation: work)
                if let notice = journal.stopNotice { photo.warning = [photo.warning, notice].compactMap { $0 }.joined(separator: " ") }
                pendingPhoto = photo
                try await stagePendingPhotoIfNeeded()
                var updated = journal; updated.readyToSave = true
                try await PanoramaFileStore.checkpoint(updated)
                panoramaRecovery = updated
            } catch {
                message = "Could not finish the panorama. Your accepted shots are still protected. " + error.localizedDescription
                return
            }
        }
        await savePending()
    }

    private func savePending() async {
        guard !saveNeedsConfirmation, pendingVideo != nil || pendingPhoto != nil else { return }
        captureActivity = .saving
        busy = true
        message = "Saving · protecting a local recovery copy…"
        defer { busy = false }
        do {
            if let video = pendingVideo {
                let protected = try await store.stageVideo(video)
                pendingVideo = protected
                if video != protected { try? FileManager.default.removeItem(at: video) }
            } else { try await stagePendingPhotoIfNeeded() }
            recoveryProtected = true
        } catch {
            recoveryProtected = false
            CameraDiagnostics.shared.record(.saveFailed, value: (error as NSError).code)
            message = "Could not protect this capture on disk. Keep Pixda open, free storage, then retry. \(error.localizedDescription)"
            return
        }
        message = "Saving to Photos…"
        let saveStarted = ProcessInfo.processInfo.systemUptime
        do {
            let thumbnail: Data?
            let savedMessage: String
            if let video = pendingVideo {
                thumbnail = await CaptureStore.videoThumbnail(video)
                try await store.beginSave()
                try await saver.saveVideo(video)
                savedMessage = "Video saved"
            } else if let photo = pendingPhoto {
                let rendered = try await PhotoAspectRenderer.render(photo)
                if rendered.data != photo.data || zip(rendered.companions, photo.companions).contains(where: { $0.0.data != $0.1.data }) {
                    try await store.stage(rendered)
                    pendingPhoto = rendered
                    pendingPhotoIsStaged = true
                }
                thumbnail = await CapturePreviewDecoder.thumbnail(rendered.data)
                try await store.beginSave()
                try await saver.save(rendered)
                savedMessage = PhotoSaveStatus.confirmation(for: rendered)
            } else { return }
            let lastSaveMilliseconds = Int((ProcessInfo.processInfo.systemUptime - saveStarted) * 1000)
            CameraDiagnostics.shared.record(.saved, value: lastSaveMilliseconds)
            // If this tiny receipt fails, the pre-save attempt remains ambiguous
            // on relaunch. Never interpret that as permission to save twice.
            try? await store.markSaved()
            // Photos has committed. Cache failures must never offer an automatic duplicate save.
            pendingPhoto = nil; pendingVideo = nil
            if var journal = panoramaRecovery {
                journal.saved = true
                panoramaRecovery = journal
                try? await PanoramaFileStore.checkpoint(journal)
            }
            var localSaveCompleted = false
            do {
                _ = try await store.finish(thumbnail: thumbnail)
                recent = try await store.load("recent.plist", includingPhotos: false)
                localSaveCompleted = true
                await updateRecentThumbnail()
                message = savedMessage
            } catch {
                recent = nil
                await updateRecentThumbnail()
                message = "Saved to Photos, but local history could not be updated."
            }
            if panoramaRecovery != nil && localSaveCompleted {
                do { try await PanoramaFileStore.clear(); panoramaRecovery = nil }
                catch { message = "Saved to Photos. Local panorama cleanup is pending; restart the app before another capture." }
            }
            recoveryProtected = false
            if haptics { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            if UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .announcement, argument: message == "Saved" ? "Saved to Photos" : (message ?? savedMessage))
            }
        } catch {
            CameraDiagnostics.shared.record(.saveFailed, value: (error as NSError).code)
            message = "Not saved to Photos. A recovery copy is on this iPhone. \(error.localizedDescription)"
            if haptics { UINotificationFeedbackGenerator().notificationOccurred(.error) }
        }
    }

    private func restoreCaptures() async {
        defer {
            restoring = false
            restoreSetupIfReady()
        }
        recent = try? await store.load("recent.plist", includingPhotos: false)
        await updateRecentThumbnail()
        do {
            recoveryReadFailed = false
            saveNeedsConfirmation = false
            panoramaRecovery = try await PanoramaFileStore.load()
            if panoramaRecovery?.saved == true {
                try await store.discard()
                try await PanoramaFileStore.clear()
                panoramaRecovery = nil; pendingPhoto = nil; pendingVideo = nil; recoveryProtected = false
                message = "Panorama already saved to Photos."
                return
            }
            if panoramaRecovery == nil { try await PanoramaFileStore.clear() }
            if let metadata = try await store.load("pending.plist", includingPhotos: false) {
                var record = metadata
                if !metadata.saved {
                    guard let pending = try await store.load("pending.plist") else { throw CocoaError(.fileReadCorruptFile) }
                    record = pending
                }
                if record.saved {
                    try await store.discard()
                    if panoramaRecovery != nil { try await PanoramaFileStore.clear(); panoramaRecovery = nil }
                }
                else {
                    let video: URL?
                    if record.isVideo { video = try await store.videoURL() } else { video = nil }
                    saveNeedsConfirmation = record.saveAttempted == true || record.captureID == nil
                    pendingPhoto = record.captured
                    pendingPhotoIsStaged = pendingPhoto != nil
                    pendingVideo = video
                    recoveryProtected = true
                    message = saveNeedsConfirmation ? "This capture may already be in Photos. Check before saving another copy." : "Recovered an unfinished capture. Retry to save it."
                }
            }
            if let journal = panoramaRecovery {
                if journal.readyToSave && pendingPhoto == nil {
                    var updated = journal; updated.readyToSave = false
                    panoramaRecovery = updated
                }
                recoveryProtected = true
                message = "Recovered panorama shots. Retry to finish or discard this session. Check Photos first to avoid duplicates."
            }
        } catch {
            saveNeedsConfirmation = false
            recoveryReadFailed = true
            message = "Capture recovery could not be read. Keep this app installed and free storage before trying again."
        }
    }

    private func updateRecentThumbnail() async {
        guard let record = recent else {
            lastSavedThumbnail = nil; lastSavedPhotoCount = 0
            return
        }
        let data = record.thumbnail
        let image = if let data { await CapturePreviewDecoder.image(data, maxSize: 256) } else { nil as UIImage? }
        guard recent?.date == record.date else { return }
        lastSavedThumbnail = image
        lastSavedPhotoCount = record.photos.count
    }

    func loadRecentForReview() async throws -> CaptureStore.Record? {
        try await store.load("recent.plist")
    }

    func clearRecent() async -> Bool {
        guard canConfigure else { return false }
        clearingRecent = true
        defer { clearingRecent = false }
        do {
            try await store.clearRecent()
            recent = nil
            lastSavedThumbnail = nil
            lastSavedPhotoCount = 0
            return true
        } catch {
            // The journal may be gone even if removal of a file failed.
            recent = try? await store.load("recent.plist", includingPhotos: false)
            await updateRecentThumbnail()
            return false
        }
    }

    func setDualBrightness(_ value: Float, index: Int) {
        guard camera.dualEnabled, canConfigure, dualBrightness.indices.contains(index), value.isFinite else { return }
        dualBrightness[index] = min(2, max(-2, value))
    }

    func discard() {
        guard canUseRecovery || (reviewingBurst && !busy) else { return }
        busy = true
        Task {
            do {
                try await PanoramaFileStore.clear()
                panoramaRecovery = nil
                try await store.discard()
                pendingPhoto = nil; burstPhotos = []; burstPreviews = []; reviewingBurst = false
                if let video = pendingVideo, video.deletingLastPathComponent().standardizedFileURL.path == FileManager.default.temporaryDirectory.standardizedFileURL.path,
                   FileManager.default.fileExists(atPath: video.path) {
                    try FileManager.default.removeItem(at: video)
                }
                pendingVideo = nil; recoveryProtected = false; recoveryReadFailed = false
                saveNeedsConfirmation = false
                message = "Unsaved capture discarded."
            } catch { message = "Could not discard the recovery copy. Try again." }
            busy = false
            self.restoreSetupIfReady()
            if canResumePreview { engine.start() }
        }
    }
}
