import Photos
import AVFoundation
import UIKit

protocol PhotoSaving {
    func save(_ photo: CapturedPhoto) async throws
    func saveVideo(_ url: URL) async throws
}

struct PhotoLibrarySaver: PhotoSaving {
    enum SaveError: LocalizedError {
        case denied
        var errorDescription: String? {
            "Allow Add Photos access in Settings, then tap Retry save."
        }
    }

    func saveVideo(_ url: URL) async throws {
        var status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if status == .notDetermined { status = await PHPhotoLibrary.requestAuthorization(for: .addOnly) }
        guard status == .authorized || status == .limited else { throw SaveError.denied }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: nil)
        }
    }

    func save(_ photo: CapturedPhoto) async throws {
        var status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        }
        guard status == .authorized || status == .limited else { throw SaveError.denied }
        try await PHPhotoLibrary.shared().performChanges {
            for captured in [photo] + photo.companions {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: captured.data, options: nil)
            }
        }
    }
}

/// One recoverable capture and one recent capture, stored locally without cloud backup.
actor CaptureStore {
    struct Photo: Codable {
        var data: Data
        var fileName: String?
        let byteCount: Int?
        let width: Int32
        let height: Int32
        let label: String
        let details: CaptureDetails?
        let aspectRatio: String?
        init(_ photo: CapturedPhoto, index: Int) {
            data = photo.data; width = photo.dimensions.width; height = photo.dimensions.height
            byteCount = photo.data.count
            details = photo.details
            aspectRatio = photo.aspectRatio.rawValue
            label = photo.lensLabel ?? "Photo \(index + 1)"
        }
        var captured: CapturedPhoto {
            CapturedPhoto(data: data, dimensions: CMVideoDimensions(width: width, height: height), lensLabel: label, details: details,
                          aspectRatio: PhotoAspectRatio(rawValue: aspectRatio ?? "") ?? .full)
        }
    }
    struct Record: Codable {
        var captureID: String?
        var saveAttempted: Bool?
        var photos: [Photo]
        var videoName: String?
        var videoByteCount: Int64?
        var thumbnail: Data?
        var warning: String?
        var isDualPair: Bool? // Absent in older recovery records.
        var saved = false
        var date = Date()
        var isVideo: Bool { videoName != nil }
        var captured: CapturedPhoto? {
            guard var first = photos.first?.captured else { return nil }
            first.companions = photos.dropFirst().map(\.captured)
            first.warning = warning
            first.isDualPair = isDualPair ?? false
            return first
        }
    }
    private let root: URL
    init(root: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("CaptureRecovery", isDirectory: true)) {
        self.root = root
    }
    private func prepare() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var url = root
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }
    private func write(_ record: Record, name: String) throws {
        try prepare()
        let encoder = PropertyListEncoder(); encoder.outputFormat = .binary
        try encoder.encode(record).write(to: root.appendingPathComponent(name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    private struct SaveReceipt: Codable {
        let captureID: String
        let saved: Bool
    }
    func load(_ name: String, includingPhotos: Bool = true) throws -> Record? {
        let url = root.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var record = try PropertyListDecoder().decode(Record.self, from: Data(contentsOf: url))
        let receiptURL = root.appendingPathComponent("save-receipt.plist")
        if name == "pending.plist", FileManager.default.fileExists(atPath: receiptURL.path) {
            let receipt = try PropertyListDecoder().decode(SaveReceipt.self, from: Data(contentsOf: receiptURL))
            if receipt.captureID == record.captureID {
                record.saved = record.saved || receipt.saved
                record.saveAttempted = true
            }
        }
        let pending = name == "pending.plist" && !record.saved
        if pending {
            // A pending journal must identify exactly one recoverable media type.
            guard record.isVideo == record.photos.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            if let movie = record.videoName { _ = try videoFile(named: movie) }
        }
        for index in record.photos.indices {
            if includingPhotos, let file = record.photos[index].fileName {
                guard validPhotoName(file) else { throw CocoaError(.fileReadCorruptFile) }
                record.photos[index].data = try Data(contentsOf: root.appendingPathComponent(file), options: .mappedIfSafe)
            } else if !includingPhotos { record.photos[index].data = Data() }
            if includingPhotos {
                let photo = record.photos[index]
                if pending && photo.data.isEmpty { throw CocoaError(.fileReadCorruptFile) }
                if let expected = photo.byteCount, photo.data.count != expected {
                    throw CocoaError(.fileReadCorruptFile)
                }
            }
        }
        return record
    }
    func stage(_ photo: CapturedPhoto) throws {
        guard !photo.data.isEmpty, photo.companions.allSatisfy({ !$0.data.isEmpty }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try prepare()
        let id = UUID().uuidString
        var photos = ([photo] + photo.companions).enumerated().map { Photo($0.element, index: $0.offset) }
        var written: [URL] = []
        do {
            for index in photos.indices {
                let name = "\(id)-\(index).photo"
                let url = root.appendingPathComponent(name)
                try photos[index].data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                written.append(url)
                photos[index].data = Data(); photos[index].fileName = name
            }
            try write(Record(captureID: id, photos: photos, warning: photo.warning, isDualPair: photo.isDualPair), name: "pending.plist")
        } catch {
            for url in written { try? FileManager.default.removeItem(at: url) }
            throw error
        }
        cleanupCaptureFiles()
    }
    func stageVideo(_ source: URL) throws -> URL {
        let byteCount = try validateMovie(source)
        try prepare()
        let previous = try load("pending.plist", includingPhotos: false)
        if let name = previous?.videoName {
            let existing = try videoFile(named: name)
            if existing.standardizedFileURL == source.standardizedFileURL {
                if let expected = previous?.videoByteCount, byteCount != expected {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return existing
            }
        }

        let id = UUID().uuidString
        let name = "capture-" + id + ".mov"
        let destination = root.appendingPathComponent(name)
        let files = FileManager.default
        do {
            // Keep the source until the journal commits. A hard link uses no extra movie-sized allocation.
            do { try files.linkItem(at: source, to: destination) }
            catch { try files.copyItem(at: source, to: destination) }
            try files.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: destination.path)
            guard try validateMovie(destination) == byteCount else { throw CocoaError(.fileReadCorruptFile) }
            try write(Record(captureID: id, photos: [], videoName: name, videoByteCount: byteCount), name: "pending.plist")
        } catch {
            try? files.removeItem(at: destination)
            throw error
        }
        cleanupCaptureFiles()
        return destination
    }
    private func validateMovie(_ url: URL) throws -> Int64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.int64Value > 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return size.int64Value
    }
    private func videoFile(named name: String) throws -> URL {
        guard name == "pending.mov" || isManagedMovie(name) else { throw CocoaError(.fileReadCorruptFile) }
        return root.appendingPathComponent(name)
    }
    private func isManagedMovie(_ name: String) -> Bool {
        guard name.hasPrefix("capture-"), name.hasSuffix(".mov") else { return false }
        return UUID(uuidString: String(name.dropFirst(8).dropLast(4))) != nil
    }
    func videoURL() throws -> URL {
        guard let record = try load("pending.plist", includingPhotos: false),
              let name = record.videoName else { throw CocoaError(.fileReadNoSuchFile) }
        let url = try videoFile(named: name)
        let size = try validateMovie(url)
        if let expected = record.videoByteCount, size != expected { throw CocoaError(.fileReadCorruptFile) }
        return url
    }
    func finish(thumbnail: Data?) throws -> Record? {
        guard var record = try load("pending.plist", includingPhotos: false) else { return nil }
        // Legacy journals embed originals. Preserve them when finishing an older recovery.
        if record.photos.contains(where: { $0.fileName == nil }), let full = try load("pending.plist") { record = full }
        record.saved = true
        record.thumbnail = thumbnail
        // Mark saved before touching the optional recent cache, avoiding a duplicate retry.
        try write(record, name: "pending.plist")
        try write(record, name: "recent.plist")
        try discard()
        return record
    }
    func beginSave() throws {
        guard var record = try load("pending.plist", includingPhotos: false) else { throw CocoaError(.fileReadNoSuchFile) }
        if record.captureID == nil {
            guard let full = try load("pending.plist") else { throw CocoaError(.fileReadNoSuchFile) }
            record = full; record.captureID = UUID().uuidString
            try write(record, name: "pending.plist")
        }
        guard let id = record.captureID else { throw CocoaError(.fileReadCorruptFile) }
        try writeReceipt(id: id, saved: false)
    }
    func markSaved() throws {
        guard let id = try load("pending.plist", includingPhotos: false)?.captureID else { throw CocoaError(.fileReadNoSuchFile) }
        try writeReceipt(id: id, saved: true)
    }
    private func writeReceipt(id: String, saved: Bool) throws {
        try prepare()
        try PropertyListEncoder().encode(SaveReceipt(captureID: id, saved: saved)).write(
            to: root.appendingPathComponent("save-receipt.plist"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    private func validPhotoName(_ name: String) -> Bool {
        name.hasSuffix(".photo") && !name.contains("/") && !name.contains("\\") && !name.contains("..")
    }
    // Automatic maintenance is best effort. An explicit deletion must surface failures.
    private func cleanupCaptureFiles() {
        try? removeUnusedCaptureFiles()
    }
    private func removeUnusedCaptureFiles() throws {
        let pending = try load("pending.plist", includingPhotos: false)
        let recent = try load("recent.plist", includingPhotos: false)
        let keep = Set([pending, recent].compactMap { $0 }.flatMap { $0.photos.compactMap(\.fileName) })
        let files = FileManager.default
        guard files.fileExists(atPath: root.path) else { return }
        for url in try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            where (validPhotoName(url.lastPathComponent) && !keep.contains(url.lastPathComponent)) ||
                  (isManagedMovie(url.lastPathComponent) && url.lastPathComponent != pending?.videoName) {
            try files.removeItem(at: url)
        }
    }
    func discard() throws {
        for name in ["pending.plist", "pending.mov", "copy.mov", "save-receipt.plist"] {
            let url = root.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        }
        cleanupCaptureFiles()
    }
    func clearRecent() throws {
        // Refuse a partial clear if the recovery journal cannot be trusted.
        _ = try load("pending.plist", includingPhotos: false)
        let url = root.appendingPathComponent("recent.plist")
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        try removeUnusedCaptureFiles()
    }
    func availableBytes() -> Int64? {
        try? root.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
    }
    static func videoThumbnail(_ url: URL) async -> Data? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        guard let result = try? await generator.image(at: .zero) else { return nil }
        return UIImage(cgImage: result.image).jpegData(compressionQuality: 0.8)
    }
}
