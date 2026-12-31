import XCTest
import Combine
import AVFoundation
import UIKit
import ImageIO
import UniformTypeIdentifiers
@testable import LocalCamera

final class CaptureStoreTests: XCTestCase {
    func testPhotoRatioLabelsDescribeBothNativeCamerasAndPreserveSavedSetups() throws {
        let main = CMVideoDimensions(width: 8064, height: 6048)
        let ultra = CMVideoDimensions(width: 3024, height: 4032)
        XCTAssertEqual(PhotoAspectRatio.full.label(nativeDimensions: [main, ultra]), "4:3")
        let wide = CMVideoDimensions(width: 3840, height: 2160)
        XCTAssertEqual(PhotoAspectRatio.full.label(nativeDimensions: [wide]), "16:9")
        XCTAssertEqual(PhotoAspectRatio.full.label(nativeDimensions: [main, wide]), "Original")
        XCTAssertEqual(PhotoAspectRatio.full.label(nativeDimensions: []), "Original")
        XCTAssertEqual(PhotoAspectRatio.full.label(nativeDimensions: [CMVideoDimensions(width: 0, height: 300)]), "Original")
        XCTAssertEqual(PhotoAspectRatio.full.label(nativeDimensions: [CMVideoDimensions(width: 403, height: 301)]), "Original")
        XCTAssertEqual(PhotoAspectRatio.square.label(nativeDimensions: [main]), "1:1")
        XCTAssertEqual(PhotoAspectRatio.wide.label(nativeDimensions: [main]), "16:9")
        XCTAssertEqual(try JSONDecoder().decode(PhotoAspectRatio.self, from: Data("\"Full\"".utf8)), .full)
    }

    func testAspectCropsFitBothOrientationsWithoutUpscaling() throws {
        for size in [CGSize(width: 4032, height: 3024), CGSize(width: 3024, height: 4032), CGSize(width: 301, height: 403)] {
            let bounds = CGRect(origin: CGPoint(x: 13, y: 27), size: size)
            XCTAssertEqual(PhotoAspectRatio.full.cropRect(in: bounds), bounds)
            for aspect in [PhotoAspectRatio.square, .wide] {
                let crop = aspect.cropRect(in: bounds)
                XCTAssertTrue(bounds.contains(crop))
                XCTAssertEqual(crop.midX, bounds.midX, accuracy: 0.0001)
                XCTAssertEqual(crop.midY, bounds.midY, accuracy: 0.0001)
                let pixels = try XCTUnwrap(aspect.pixelCropRect(width: Int(size.width), height: Int(size.height)))
                XCTAssertTrue(CGRect(origin: .zero, size: size).contains(pixels))
                let ratio: CGFloat = aspect == .square ? 1 : size.width < size.height ? 9.0 / 16 : 16.0 / 9
                XCTAssertEqual(crop.width / crop.height, ratio, accuracy: 0.00001)
                XCTAssertEqual(pixels.width / pixels.height, ratio, accuracy: 0.00001)
                XCTAssertEqual(pixels.minX.rounded(.down), pixels.minX)
                XCTAssertEqual(pixels.minY.rounded(.down), pixels.minY)
            }
        }
        XCTAssertEqual(PhotoAspectRatio.wide.cropRect(in: .zero), .zero)
        XCTAssertEqual(PhotoAspectRatio.square.cropRect(in: CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 1)), .zero)
        XCTAssertNil(PhotoAspectRatio.wide.pixelCropRect(width: 0, height: 300))
        XCTAssertNil(PhotoAspectRatio.wide.pixelCropRect(width: 1, height: 1))
    }

    func testCenteredAspectFitUsesTheMaximumAvailableArea() {
        for bounds in [CGRect(x: 0, y: 0, width: 430, height: 932), CGRect(x: 8, y: 10, width: 844, height: 390)] {
            for size in [CGSize(width: 3, height: 4), CGSize(width: 9, height: 16), CGSize(width: 1, height: 1)] {
                let fitted = PreviewGeometry.fittedFrame(size: size, bounds: bounds)
                XCTAssertEqual(fitted.midX, bounds.midX, accuracy: 0.0001)
                XCTAssertEqual(fitted.midY, bounds.midY, accuracy: 0.0001)
                XCTAssertLessThanOrEqual(fitted.width, bounds.width + 0.0001)
                XCTAssertLessThanOrEqual(fitted.height, bounds.height + 0.0001)
                XCTAssertTrue(abs(fitted.width - bounds.width) < 0.0001 || abs(fitted.height - bounds.height) < 0.0001)
                XCTAssertEqual(fitted.width / fitted.height, size.width / size.height, accuracy: 0.0001)
            }
        }
        XCTAssertEqual(PreviewGeometry.fittedFrame(size: .zero, bounds: CGRect(x: 0, y: 0, width: 430, height: 932)), .zero)
    }

    func testLensControlsStayInTheirOwnImageColumnAndAvoidInsetCamera() {
        let bounds = CGRect(x: 0, y: 0, width: 430, height: 932)
        let image = CGRect(x: 40, y: 0, width: 350, height: 932)
        let bottom = PreviewGeometry.lensControlFrame(image: image, bounds: bounds, topInset: 60, bottomInset: 150)
        XCTAssertGreaterThanOrEqual(bottom.minX, image.minX)
        XCTAssertLessThanOrEqual(bottom.maxX, image.maxX)
        XCTAssertEqual(bottom.height, 44)
        let alternate = PreviewGeometry.lensControlFrame(image: image, bounds: bounds, topInset: 60, bottomInset: 150, obscured: bottom)
        XCTAssertFalse(alternate.intersects(bottom))
        XCTAssertGreaterThanOrEqual(alternate.minY, 60)
        XCTAssertEqual(PreviewGeometry.lensControlFrame(image: image, bounds: bounds, topInset: 60, bottomInset: 150, obscured: bounds), .zero)
        XCTAssertEqual(PreviewGeometry.lensControlFrame(image: image, bounds: bounds, topInset: 900, bottomInset: 0), .zero)
    }

    func testDualEditorFallsBackToSheetWhenInsetOrShortPaneBlocksIt() {
        let bounds = CGRect(x: 0, y: 0, width: 430, height: 700)
        let inset = CGRect(x: 240, y: 290, width: 180, height: 310)
        XCTAssertTrue(PreviewGeometry.editorFits(bounds: bounds, topInset: 140, bottomInset: 100, height: 300))
        let occluded = PreviewGeometry.lensControlFrame(image: bounds, bounds: bounds, topInset: 140, bottomInset: 100, height: 300, obscured: inset)
        XCTAssertEqual(occluded, .zero)
        XCTAssertFalse(PreviewGeometry.editorFits(frame: occluded, height: 300))
        let clipped = PreviewGeometry.lensControlFrame(image: bounds, bounds: bounds, topInset: 400, bottomInset: 150, height: 190)
        XCTAssertEqual(clipped, .zero, "An editor must not be placed in a shorter frame")
        XCTAssertFalse(PreviewGeometry.editorFits(frame: CGRect(x: 0, y: 0, width: 210, height: 300), height: 190))
        XCTAssertTrue(PreviewGeometry.editorFits(frame: CGRect(x: 0, y: 0, width: 300, height: 190), height: 190))
    }

    func testCropStopsBeforeDecodingUnderMemoryPressureAndFullStillPassesThrough() async throws {
        let work = NightWorkCancellation(); work.cancel()
        let original = photo()
        do {
            _ = try await PhotoAspectRenderer.render(original.framed(aspect: .wide), cancellation: work)
            XCTFail("Cancelled crop must not decode the image")
        } catch PhotoAspectRenderer.CropError.memoryPressure { }
        let full = try await PhotoAspectRenderer.render(original, cancellation: work)
        XCTAssertEqual(full.data, original.data)
    }

    func testFullAspectPreservesOriginalAndPairedBytesWithoutDecoding() async throws {
        var original = photo(bytes: [0, 1, 2, 3]) // Deliberately not an encoded image.
        original.companions = [photo("Second", bytes: [4, 5, 6])]
        let result = try await PhotoAspectRenderer.render(original)
        XCTAssertEqual(result.data, original.data)
        XCTAssertEqual(result.companions.first?.data, original.companions.first?.data)
        XCTAssertEqual(result.dimensions.width, original.dimensions.width)
        XCTAssertEqual(result.companions.first?.aspectRatio, .full)
    }

    private func aspectFixture(width: Int, height: Int, orientation: Int = 1) throws -> CapturedPhoto {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: CGFloat(width), height: CGFloat(height)), format: format).image { context in
            UIColor.green.setFill(); context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        }
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(image.cgImage), [
            kCGImagePropertyOrientation: orientation,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifISOSpeedRatings: [125]]
        ] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return CapturedPhoto(data: data as Data, dimensions: CMVideoDimensions(width: Int32(width), height: Int32(height)))
    }

    func testWidePairedExportKeepsOrientationMetadataAndIsRetrySafe() async throws {
        var original = try aspectFixture(width: 403, height: 301, orientation: 6)
        original.companions = [try aspectFixture(width: 301, height: 403)]
        let rendered = try await PhotoAspectRenderer.render(original.framed(aspect: .wide))
        XCTAssertEqual(rendered.dimensions.width, 400)
        XCTAssertEqual(rendered.dimensions.height, 225)
        XCTAssertEqual(rendered.companions.first?.dimensions.width, 225)
        XCTAssertEqual(rendered.companions.first?.dimensions.height, 400)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(rendered.data as CFData, nil))
        let metadata = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any])
        XCTAssertEqual((metadata[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue, 6)
        let exif = try XCTUnwrap(metadata[kCGImagePropertyExifDictionary as String] as? [String: Any])
        XCTAssertEqual((exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first?.intValue, 125)
        let preview = await CapturePreviewDecoder.image(rendered.data, maxSize: 1000)
        XCTAssertEqual(preview?.cgImage?.width, 225)
        XCTAssertEqual(preview?.cgImage?.height, 400)
        let retried = try await PhotoAspectRenderer.render(rendered)
        XCTAssertEqual(retried.data, rendered.data, "Retry must not re-encode an already prepared crop")
        XCTAssertEqual(retried.companions.first?.data, rendered.companions.first?.data)
        let square = try await PhotoAspectRenderer.render(original.framed(aspect: .square))
        XCTAssertEqual(square.dimensions.width, 301)
        XCTAssertEqual(square.dimensions.height, 301)
    }

    func testCropRecoverySurvivesRelaunchAndOlderJournalsDefaultToFull() async throws {
        let original = photo().framed(aspect: .wide)
        try await CaptureStore(root: root).stage(original)
        let restored = try await CaptureStore(root: root).load("pending.plist")
        XCTAssertEqual(restored?.captured?.aspectRatio, .wide)
        do { _ = try await PhotoAspectRenderer.render(original); XCTFail("Invalid encoded pixels must fail safely") }
        catch { }
        let protected = try await CaptureStore(root: root).load("pending.plist")
        XCTAssertEqual(protected?.captured?.data, original.data)
        XCTAssertEqual(protected?.captured?.aspectRatio, .wide)
        let encoded = try PropertyListEncoder().encode(CaptureStore.Photo(original, index: 0))
        var legacy = try XCTUnwrap(PropertyListSerialization.propertyList(from: encoded, format: nil) as? [String: Any])
        legacy.removeValue(forKey: "aspectRatio")
        legacy.removeValue(forKey: "byteCount")
        let data = try PropertyListSerialization.data(fromPropertyList: legacy, format: .binary, options: 0)
        let decoded = try PropertyListDecoder().decode(CaptureStore.Photo.self, from: data)
        XCTAssertEqual(decoded.captured.aspectRatio, .full)
        XCTAssertEqual(decoded.data, original.data)
    }

    func testRailSideAndImageAlignmentPreserveTheWholeFrame() {
        let bounds = CGRect(x: 0, y: 0, width: 430, height: 466)
        let original = CGRect(x: 40.25, y: 0, width: 349.5, height: 466)
        let rightAligned = original.offsetBy(dx: PreviewGeometry.trailingOffset(image: original, bounds: bounds), dy: 0)
        XCTAssertEqual(rightAligned.maxX, bounds.maxX - 20.125)
        XCTAssertEqual(rightAligned.size, original.size)
        XCTAssertTrue(bounds.contains(rightAligned))
        let leftRail = PreviewGeometry.sideRailFrame(bounds: bounds, topInset: 8, bottomInset: 88, onLeft: true)
        let rightRail = PreviewGeometry.sideRailFrame(bounds: bounds, topInset: 8, bottomInset: 88)
        XCTAssertEqual(leftRail.minX, 6)
        XCTAssertEqual(leftRail.size, rightRail.size)
        XCTAssertEqual(leftRail.minY, rightRail.minY)
        XCTAssertEqual(PreviewGeometry.trailingOffset(image: .zero, bounds: bounds), 0)
    }

    func testEssentialRailControlsPinOnlyWhenTheOtherControlsStayReachable() {
        XCTAssertTrue(CameraChromePolicy.pinsEssentials(height: 160, count: 2))
        XCTAssertFalse(CameraChromePolicy.pinsEssentials(height: 159, count: 2))
        XCTAssertTrue(CameraChromePolicy.pinsEssentials(height: 208, count: 3))
        XCTAssertFalse(CameraChromePolicy.pinsEssentials(height: 200, count: 3))
        XCTAssertFalse(CameraChromePolicy.pinsEssentials(height: .nan, count: 2))
        XCTAssertFalse(CameraChromePolicy.pinsEssentials(height: 500, count: 0))
    }

    func testFixedFocusLensesNeverDisplayAnUnlockFocusBadge() {
        XCTAssertEqual(CameraFocusStatus.label(automaticAvailable: false, adjusting: false, locked: true), "Fixed focus")
        XCTAssertEqual(CameraFocusStatus.label(automaticAvailable: true, adjusting: false, locked: true), "Focus locked")
        XCTAssertEqual(CameraFocusStatus.label(automaticAvailable: true, adjusting: true, locked: true), "Focusing…")
        XCTAssertEqual(CameraFocusStatus.label(automaticAvailable: true, adjusting: false, locked: false), "Auto focus")
    }

    func testFloatingLensPreservesAspectAndStaysInsideComposition() {
        for area in [CGRect(x: 8, y: 30, width: 304, height: 320), CGRect(x: 100, y: 8, width: 500, height: 180)] {
            for aspect in [CGFloat(0.75), 1, 16.0 / 9.0] {
                let home = PreviewGeometry.companionFrame(in: area, aspect: aspect, scale: 0.38, position: .zero)
                XCTAssertEqual(home.origin, area.origin)
                let moved = PreviewGeometry.companionFrame(in: area, aspect: aspect, scale: 0.38,
                    position: .zero, translation: CGSize(width: 10_000, height: 10_000))
                XCTAssertEqual(moved.maxX, area.maxX, accuracy: 0.001)
                XCTAssertEqual(moved.maxY, area.maxY, accuracy: 0.001)
                XCTAssertEqual(moved.width / moved.height, aspect, accuracy: 0.001)
                let resized = PreviewGeometry.companionFrame(in: area, aspect: aspect, scale: 2,
                    position: CGPoint(x: 1, y: 1), translation: CGSize(width: -10_000, height: -10_000))
                XCTAssertGreaterThanOrEqual(resized.width, home.width)
                XCTAssertEqual(resized.origin, home.origin)
                XCTAssertTrue(area.insetBy(dx: -0.001, dy: -0.001).contains(resized))
            }
        }
        XCTAssertEqual(PreviewGeometry.companionFrame(in: .zero, aspect: 1, scale: 0.38, position: .zero), .zero)
        XCTAssertEqual(PreviewGeometry.companionFrame(in: CGRect(x: 0, y: 0, width: 320, height: 568),
            aspect: .nan, scale: 0.38, position: .zero), .zero)
    }

    func testFloatingLensSnapsOnlyAfterDraggingNearBothEdges() {
        let area = CGRect(x: 15, y: 30, width: 400, height: 600)
        let drag = FloatingLensPlacement.Motion.move(CGSize(width: 10, height: 10))
        func placed(_ x: CGFloat, _ y: CGFloat) -> FloatingLensPlacement {
            FloatingLensPlacement(area: area, aspect: 0.75, scale: 0.4, position: CGPoint(x: x, y: y))
        }
        XCTAssertEqual(placed(0.05, 0.05).snapCorner(after: drag), 0)
        XCTAssertEqual(placed(0.95, 0.05).snapCorner(after: drag), 1)
        XCTAssertEqual(placed(0.05, 0.95).snapCorner(after: drag), 2)
        XCTAssertEqual(placed(0.95, 0.95).snapCorner(after: drag), 3)
        XCTAssertNil(placed(0.5, 0.5).snapCorner(after: drag))
        XCTAssertNil(placed(0.5, 0).snapCorner(after: drag))
        XCTAssertNil(placed(0.95, 0.95).snapCorner(after: .pinch(1.1)))
        XCTAssertNil(placed(0.95, 0.95).snapCorner(after: .handle(CGSize(width: 1, height: 2))))
        XCTAssertNil(placed(0.95, 0.95).snapCorner(after: .move(.zero)))
        let constrained = FloatingLensPlacement(area: CGRect(x: 0, y: 0, width: 150, height: 130),
                                               aspect: 0.75, scale: 0.4, position: CGPoint(x: 0, y: 0.5))
        XCTAssertNil(constrained.snapCorner(after: drag))
    }

    func testHorizonUsesNearestOrientationAndHidesWhenFlat() {
        XCTAssertEqual(HorizonAngle.degrees(x: 0, y: -1), 0)
        XCTAssertEqual(HorizonAngle.degrees(x: -1, y: 0.005), 0)
        XCTAssertEqual(HorizonAngle.degrees(x: 1, y: 0), 0)
        XCTAssertEqual(HorizonAngle.degrees(x: 0.1, y: -1), -5.5)
        XCTAssertEqual(HorizonAngle.degrees(x: -0.1, y: -1), 5.5)
        XCTAssertNil(HorizonAngle.degrees(x: 0.1, y: 0.1))
        XCTAssertNil(HorizonAngle.degrees(x: 0.7, y: 0.7))
        XCTAssertNil(HorizonAngle.degrees(x: .nan, y: 1))
    }

    func testZoomFeedbackRecognizesCrossingsAndIgnoresJitter() {
        let stops = [0.5, 1, 2, 5, 8]
        func crosses(_ old: Double, _ new: Double) -> Bool {
            CameraChromePolicy.crossedStop(from: old, to: new, stops: stops)
        }
        XCTAssertTrue(crosses(1.9, 2.1))
        XCTAssertTrue(crosses(5.2, 4.9))
        XCTAssertTrue(crosses(7, 8))
        XCTAssertTrue(crosses(0.7, 0.501))
        XCTAssertFalse(crosses(1, 1.5))
        XCTAssertFalse(crosses(1.999, 2.001))
        XCTAssertFalse(crosses(.nan, 1))
    }

    func testRecordingEstimateProtectsReserveAndReflectsFormat() {
        let quality = VideoQuality(width: 3840, fps: 30)
        let bytes: Int64 = 4_000_000_000
        XCTAssertNil(VideoStorageEstimate.minutes(bytes: nil, quality: quality))
        XCTAssertNil(VideoStorageEstimate.minutes(bytes: bytes, quality: nil))
        XCTAssertNil(VideoStorageEstimate.minutes(bytes: -1, quality: quality))
        XCTAssertNil(VideoStorageEstimate.minutes(bytes: bytes, quality: VideoQuality(width: 3840, fps: 0)))
        XCTAssertEqual(VideoStorageEstimate.minutes(bytes: VideoStorageEstimate.reserve, quality: quality), 0)
        XCTAssertEqual(VideoStorageEstimate.minutes(bytes: bytes, quality: quality), 10)
        XCTAssertEqual(VideoStorageEstimate.minutes(bytes: bytes, quality: VideoQuality(width: 3840, fps: 60)), 5)
        XCTAssertEqual(VideoStorageEstimate.minutes(bytes: bytes, quality: VideoQuality(width: 1920, fps: 30)), 31)
    }

    func testDualConfirmationRequiresBothViewsAndPreservesWarnings() {
        var main = photo(CaptureLensLabel.make(name: "Main", base: 1, factor: 1))
        main.warning = PhotoSaveStatus.dualSuccess
        XCTAssertEqual(PhotoSaveStatus.confirmation(for: main), "Saved")
        main.warning = nil
        main.companions = [main]
        XCTAssertEqual(PhotoSaveStatus.confirmation(for: main), "Saved 2 photos")
        main.companions = [photo(CaptureLensLabel.make(name: "Ultra Wide", base: 0.5, factor: 1))]
        main.isDualPair = true
        XCTAssertEqual(PhotoSaveStatus.confirmation(for: main), PhotoSaveStatus.dualSuccess)
        main.warning = "Check recovery"
        XCTAssertEqual(PhotoSaveStatus.confirmation(for: main), "Check recovery")
    }

    func testFloatingLensDragKeepsCanvasAndTracksFingerUntilEdge() {
        let area = CGRect(x: 10, y: 22, width: 380, height: 500)
        let start = FloatingLensPlacement(area: area, aspect: 0.75, scale: 0.38, position: CGPoint(x: 1, y: 0))
        for step in 0...300 {
            let d = CGFloat(step)
            let moved = start.applying(.move(CGSize(width: -d, height: d)))
            XCTAssertEqual(moved.frame.minX, max(area.minX, start.frame.minX - d), accuracy: 0.001)
            XCTAssertEqual(moved.frame.minY, min(area.maxY - start.frame.height, area.minY + d), accuracy: 0.001)
            XCTAssertEqual(moved.canvasSize, start.canvasSize)
            XCTAssertEqual(moved.scale, start.scale)
        }
    }

    func testFloatingResizeHandleTracksBothAxesAndKeepsOppositeCorner() {
        let start = FloatingLensPlacement(area: CGRect(x: 10, y: 22, width: 400, height: 500),
                                          aspect: 0.75, scale: 0.38, position: CGPoint(x: 0.4, y: 0.2))
        let grown = start.applying(.handle(CGSize(width: 30, height: 40)))
        XCTAssertEqual(grown.frame.minX, start.frame.minX, accuracy: 0.001)
        XCTAssertEqual(grown.frame.minY, start.frame.minY, accuracy: 0.001)
        XCTAssertEqual(grown.frame.maxX, start.frame.maxX + 30, accuracy: 0.001)
        XCTAssertEqual(grown.frame.maxY, start.frame.maxY + 40, accuracy: 0.001)
        XCTAssertGreaterThan(start.applying(.handle(CGSize(width: 0, height: 40))).frame.width, start.frame.width)
        XCTAssertEqual(grown.canvasSize, start.canvasSize)
        let restored = grown.applying(.handle(CGSize(width: -30, height: -40)))
        XCTAssertEqual(restored.frame.width, start.frame.width, accuracy: 0.001)
        XCTAssertEqual(restored.frame.minX, start.frame.minX, accuracy: 0.001)
    }

    func testFloatingResizeStartsFromVisibleSizeAfterRotation() {
        let area = CGRect(x: 8, y: 16, width: 600, height: 210)
        let start = FloatingLensPlacement(area: area, aspect: 1, scale: 0.62, position: CGPoint(x: 1, y: 1))
        XCTAssertEqual(start.frame.width, 210, accuracy: 0.001)
        let shrunk = start.applying(.pinch(0.95))
        XCTAssertEqual(shrunk.frame.width, 199.5, accuracy: 0.001)
        XCTAssertEqual(shrunk.frame.maxX, area.maxX, accuracy: 0.001)
        XCTAssertEqual(shrunk.frame.maxY, area.maxY, accuracy: 0.001)
        XCTAssertEqual(shrunk.canvasSize, start.canvasSize)
        XCTAssertEqual(start.applying(.move(CGSize(width: -20, height: 0))).position.y, 1)
        XCTAssertEqual(start.applying(.handle(CGSize(width: -5, height: -5))).frame.width, 205, accuracy: 0.001)
    }

    func testFloatingLensRejectsInvalidGesturesAndRespectsLimits() {
        let start = FloatingLensPlacement(area: CGRect(x: 10, y: 12, width: 400, height: 500),
                                          aspect: 0.75, scale: 0.38, position: CGPoint(x: 1, y: 1))
        XCTAssertEqual(start.applying(.move(CGSize(width: CGFloat.nan, height: 2))).frame, start.frame)
        XCTAssertEqual(start.applying(.pinch(.infinity)).frame, start.frame)
        XCTAssertEqual(start.applying(.pinch(0)).frame, start.frame)
        XCTAssertEqual(start.applying(.handle(CGSize(width: 0, height: CGFloat.nan))).frame, start.frame)
        let grown = start.applying(.handle(CGSize(width: 900, height: 900)))
        XCTAssertEqual(grown.frame.size, start.canvasSize)
        XCTAssertEqual(grown.frame.maxX, start.area.maxX, accuracy: 0.001)
        XCTAssertEqual(grown.frame.maxY, start.area.maxY, accuracy: 0.001)
        XCTAssertEqual(grown.applying(.pinch(0.01)).frame.width, 120, accuracy: 0.001)
    }

    func testFloatingPinchRetainsDragWhenFingerCountChanges() {
        typealias Motion = FloatingLensPlacement.Motion
        let start = FloatingLensPlacement(area: CGRect(x: 6, y: 12, width: 380, height: 500),
                                          aspect: 0.75, scale: 0.38, position: CGPoint(x: 1, y: 0))
        let offset = CGSize(width: -90, height: 80)
        let drag = Motion.combined(previous: nil, translation: offset, magnification: nil)
        let moved = start.applying(drag)
        let touch = Motion.combined(previous: drag, translation: .zero, magnification: 1)
        XCTAssertEqual(start.applying(touch).frame, moved.frame)
        let pinch = Motion.combined(previous: touch, translation: nil, magnification: 1.2)
        XCTAssertEqual(start.applying(pinch).frame, moved.applying(.pinch(1.2)).frame)
        let lift = Motion.combined(previous: pinch, translation: .zero, magnification: nil)
        XCTAssertEqual(lift, pinch)
        XCTAssertEqual(Motion.combined(previous: nil, translation: offset, magnification: 1.2), .pinch(1.2))
    }

    func testFloatingResizeCyclesOnlyThroughDistinctVisibleSizes() throws {
        for (width, height, ratio) in [(600.0, 210.0, 1.0), (560.0, 100.0, 16.0 / 9.0),
                                       (480.0, 190.0, 4.0 / 3.0), (380.0, 500.0, 0.75)] {
            var lens = FloatingLensPlacement(area: CGRect(x: 8, y: 12, width: width, height: height),
                                             aspect: CGFloat(ratio), scale: 0.38, position: CGPoint(x: 1, y: 1))
            for _ in 0..<8 {
                let next = try XCTUnwrap(lens.nextPreset)
                let resized = FloatingLensPlacement(area: lens.area, aspect: lens.aspect,
                                                     scale: next, position: lens.position)
                XCTAssertGreaterThanOrEqual(abs(lens.frame.width - resized.frame.width), 1)
                XCTAssertEqual(resized.frame.maxX, lens.area.maxX, accuracy: 0.001)
                XCTAssertEqual(resized.frame.maxY, lens.area.maxY, accuracy: 0.001)
                lens = resized
            }
        }
        let fixed = FloatingLensPlacement(area: CGRect(x: 0, y: 0, width: 600, height: 150),
                                          aspect: 1, scale: 0.50, position: .zero)
        XCTAssertNil(fixed.nextPreset)
    }

    func testPinchUsesTheActiveLensLimitsAndRejectsFixedCameras() {
        var pinch = CameraPinch()
        let fixed = CameraZoom(deviceID: "fixed")
        XCTAssertNil(pinch.update(camera: fixed, index: nil, scale: 2, now: 0))
        let wide = CameraZoom(deviceID: "wide", value: 1, minimum: 0.5, maximum: 4)
        XCTAssertNil(pinch.update(camera: wide, index: 1, scale: 2, now: .nan))
        XCTAssertNil(pinch.initial)
        XCTAssertEqual(pinch.update(camera: wide, index: 1, scale: 0.1, now: 1), 0.5)
        XCTAssertEqual(pinch.update(camera: wide, index: 1, scale: .greatestFiniteMagnitude, now: 2), 4)
        XCTAssertEqual(pinch.update(camera: wide, index: 1, scale: 1.25, now: 2, final: true), 1.25)
    }

    func testInterruptedPinchResetsLensBaselineAndIgnoresLateEnd() {
        let main = CameraZoom(deviceID: "main", value: 2, minimum: 1, maximum: 8)
        let wide = CameraZoom(deviceID: "wide", value: 0.5, minimum: 0.5, maximum: 2)
        var pinch = CameraPinch()
        XCTAssertEqual(pinch.update(camera: main, index: 0, scale: 1.5, now: 1), 3)
        XCTAssertNil(pinch.update(camera: wide, index: 1, scale: 2, now: 2))
        XCTAssertNil(pinch.update(camera: wide, index: 0, scale: 2, now: 2, final: true))
        pinch.reset()
        XCTAssertNil(pinch.update(camera: main, index: 0, scale: 2, now: 2, final: true))
        XCTAssertEqual(pinch.update(camera: wide, index: 1, scale: 2, now: 2), 1)
        XCTAssertNil(pinch.update(camera: wide, index: 1, scale: 2.5, now: 2.001))
        XCTAssertEqual(pinch.update(camera: wide, index: 1, scale: 3, now: 2.002, final: true), 1.5)
        pinch.reset()
        let current = CameraZoom(deviceID: "wide", value: 1.5, minimum: 0.5, maximum: 2)
        XCTAssertEqual(pinch.update(camera: current, index: 1, scale: 0.5, now: 2.003), 0.75)
    }

    func testZoomDialFollowsCameraAfterMatchingReleaseAndLateReports() {
        var dial = ZoomDialDraft()
        dial.drag(from: 1, to: 2)
        dial.received(2)
        XCTAssertEqual(dial.start, 1)
        dial.finish(at: 2, camera: 2)
        XCTAssertNil(dial.value)
        dial.received(2.4)
        XCTAssertNil(dial.value)

        dial.finish(at: 3, camera: 2.4)
        dial.received(2.6)
        XCTAssertEqual(dial.pending, 3)
        dial.received(3.0001)
        XCTAssertNil(dial.value)
        dial.finish(at: 4, camera: 3)
        dial.expire(3)
        XCTAssertEqual(dial.pending, 4)
        dial.expire(4)
        XCTAssertNil(dial.value)
        dial.drag(from: 3, to: 4)
        dial.expire(4)
        XCTAssertEqual(dial.value, 4)
    }

    func testObscuredRailWithNoRoomIsHidden() {
        let rail = CGRect(x: 100, y: 10, width: 52, height: 44)
        XCTAssertEqual(PreviewGeometry.avoidingOverlay(rail: rail, overlay: rail), .zero)
    }

    func testCollapsedControlsStillShowCaptureFailuresAndRecoveryMessages() {
        XCTAssertTrue(CameraChromePolicy.showsMessage(collapsed: true, brief: false, busy: false, pending: false))
        XCTAssertTrue(CameraChromePolicy.showsMessage(collapsed: true, brief: true, busy: true, pending: false))
        XCTAssertTrue(CameraChromePolicy.showsMessage(collapsed: true, brief: true, busy: false, pending: true))
        XCTAssertFalse(CameraChromePolicy.showsMessage(collapsed: true, brief: true, busy: false, pending: false))
        XCTAssertTrue(CameraChromePolicy.showsMessage(collapsed: false, brief: true, busy: false, pending: false))
        XCTAssertFalse(CameraViewModel.isBriefStatus("No burst photos were returned. Try again."))
    }

    func testSideRailUsesOneMarginAndNeverExtendsBeyondItsPane() {
        for size in [CGSize(width: 320, height: 568), CGSize(width: 430, height: 466), CGSize(width: 160, height: 220)] {
            let bounds = CGRect(origin: .zero, size: size)
            let rail = PreviewGeometry.sideRailFrame(bounds: bounds, topInset: 8, bottomInset: 88)
            XCTAssertTrue(bounds.contains(rail))
            XCTAssertEqual(rail.maxX, bounds.maxX - 6)
            XCTAssertEqual(rail.width, 52)
            XCTAssertLessThanOrEqual(rail.maxY, bounds.maxY - 88)
            XCTAssertFalse(PreviewGeometry.acceptsFocus(at: CGPoint(x: rail.midX, y: rail.midY), bounds: bounds,
                controlStripHeight: 88, exclusionRects: [rail]))
            XCTAssertTrue(PreviewGeometry.acceptsFocus(at: CGPoint(x: 30, y: rail.midY), bounds: bounds,
                controlStripHeight: 88, exclusionRects: [rail]))
        }
        XCTAssertEqual(PreviewGeometry.sideRailFrame(bounds: .zero, topInset: 0, bottomInset: 0), .zero)
        XCTAssertEqual(PreviewGeometry.sideRailFrame(bounds: CGRect(x: 0, y: 0, width: 320, height: 100), topInset: 20, bottomInset: 88), .zero)
    }

    func testLeadingAlignmentPreservesImageSizeAndFullFrame() {
        let bounds = CGRect(x: 0, y: 0, width: 430, height: 466)
        let original = CGRect(x: 40.25, y: 0, width: 349.5, height: 466)
        let shifted = original.offsetBy(dx: PreviewGeometry.leadingOffset(image: original, bounds: bounds), dy: 0)
        XCTAssertEqual(shifted.minX, 20.125)
        XCTAssertEqual(shifted.size, original.size)
        XCTAssertTrue(bounds.contains(shifted))
        XCTAssertEqual(PreviewGeometry.leadingOffset(image: bounds, bounds: bounds), 0)
        XCTAssertEqual(PreviewGeometry.leadingOffset(image: .zero, bounds: bounds), 0)
        XCTAssertEqual(PreviewGeometry.leadingOffset(image: bounds.insetBy(dx: -10, dy: 0), bounds: bounds), 0)
    }

    func testBalancedPreviewPreservesBothEdgesInSingleDualAndInsetSizes() {
        for size in [CGSize(width: 320, height: 568), CGSize(width: 390, height: 760),
                     CGSize(width: 430, height: 466), CGSize(width: 160, height: 220),
                     CGSize(width: 844, height: 390)] {
            let bounds = CGRect(origin: CGPoint(x: 12, y: 18), size: size)
            for aspect in [CGFloat(3.0 / 4), CGFloat(9.0 / 16), CGFloat(4.0 / 3), CGFloat(16.0 / 9)] {
                let width = min(bounds.width, bounds.height * aspect)
                let height = width / aspect
                let image = CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2,
                                   width: width, height: height)
                let margin = bounds.width - width
                let offsets = [PreviewGeometry.leadingOffset(image: image, bounds: bounds),
                               PreviewGeometry.trailingOffset(image: image, bounds: bounds)]
                for offset in offsets {
                    let shifted = image.offsetBy(dx: offset, dy: 0)
                    XCTAssertEqual(shifted.size, image.size)
                    XCTAssertGreaterThanOrEqual(shifted.minX - bounds.minX, margin / 4 - 0.001)
                    XCTAssertGreaterThanOrEqual(bounds.maxX - shifted.maxX, margin / 4 - 0.001)
                    XCTAssertLessThanOrEqual(abs(shifted.midX - bounds.midX), 32.001)
                    XCTAssertEqual(shifted.minY, image.minY)
                }
                XCTAssertEqual(offsets[0], -offsets[1], accuracy: 0.001)
            }
        }
    }

    @MainActor func testShiftedPreviewRetainsCorrectLayerCoordinatesForFocus() {
        let view = CameraPreview.PreviewView(frame: CGRect(x: 0, y: 0, width: 430, height: 466))
        view.previewLayer.frame = view.bounds.offsetBy(dx: -40, dy: 0)
        let tappedPoint = CGPoint(x: 50, y: 100)
        let layerPoint = view.previewLayer.convert(tappedPoint, from: view.layer)
        XCTAssertEqual(layerPoint.x, 90, accuracy: 0.01)
        XCTAssertEqual(layerPoint.y, 100, accuracy: 0.01)
        XCTAssertEqual(view.previewLayer.convert(layerPoint, to: view.layer), tappedPoint)
    }

    func testChromeSwipeRequiresDeliberateVerticalMovementAndKeepsStitchActionsReachable() {
        XCTAssertTrue(CameraChromePolicy.collapsed(after: CGSize(width: 5, height: 45), current: false, canCollapse: true))
        XCTAssertFalse(CameraChromePolicy.collapsed(after: CGSize(width: 5, height: -45), current: true, canCollapse: true))
        XCTAssertFalse(CameraChromePolicy.collapsed(after: CGSize(width: 60, height: 40), current: false, canCollapse: true))
        XCTAssertFalse(CameraChromePolicy.collapsed(after: CGSize(width: 0, height: 27), current: false, canCollapse: true))
        XCTAssertFalse(CameraChromePolicy.collapsed(after: CGSize(width: 0, height: 45), current: false, canCollapse: false))
        XCTAssertFalse(CameraChromePolicy.collapsed(after: CGSize(width: CGFloat.nan, height: 45), current: false, canCollapse: true))
        XCTAssertTrue(CameraChromePolicy.collapsed(after: CGSize(width: 50, height: 5), current: true, canCollapse: true))
    }

    func testEditorsFallBackWhenLandscapeSpaceOrPanelWidthIsInsufficient() {
        let landscapePanel = CGRect(x: 0, y: 0, width: 420, height: 300)
        // The per-lens row plus brightness editor cannot fit in the 82pt gap.
        XCTAssertFalse(PreviewGeometry.editorFits(bounds: landscapePanel, topInset: 60, bottomInset: 158, height: 162))
        XCTAssertFalse(PreviewGeometry.editorFits(bounds: CGRect(x: 0, y: 0, width: 200, height: 700), topInset: 60, bottomInset: 150, height: 162))
        XCTAssertTrue(PreviewGeometry.editorFits(bounds: CGRect(x: 0, y: 0, width: 390, height: 760), topInset: 60, bottomInset: 150, height: 112))
        XCTAssertFalse(PreviewGeometry.editorFits(bounds: .zero, topInset: 0, bottomInset: 0, height: 112))
        XCTAssertFalse(PreviewGeometry.editorFits(bounds: landscapePanel, topInset: 60, bottomInset: 158, height: .nan))
    }

    func testFloatingCameraAndLensControlsExcludeFocusIndependently() {
        let bounds = CGRect(x: 0, y: 0, width: 390, height: 520)
        let controls = CGRect(x: 6, y: 470, width: 378, height: 44)
        let inset = PreviewGeometry.companionFrame(in: bounds, aspect: 0.75, scale: 0.4,
                                                   position: CGPoint(x: 1, y: 0))
        func accepts(_ point: CGPoint, companion: CGRect) -> Bool {
            PreviewGeometry.acceptsFocus(at: point, bounds: bounds, controlStripHeight: 0,
                                         exclusionRects: [controls, companion])
        }
        let behind = CGPoint(x: inset.midX, y: inset.midY)
        XCTAssertFalse(accepts(behind, companion: inset))
        XCTAssertFalse(accepts(CGPoint(x: controls.midX, y: controls.midY), companion: inset))
        XCTAssertTrue(accepts(CGPoint(x: 40, y: inset.midY), companion: inset))
        XCTAssertTrue(accepts(behind, companion: .zero))
    }

    @MainActor func testFocusTogglesLeaveOtherGesturesAlone() {
        let coordinator = CameraPreview.Coordinator(engine: CaptureSessionManager()) { _, _ in }
        let view = UIView()
        let tap = UITapGestureRecognizer()
        let hold = UILongPressGestureRecognizer()
        let pinch = UIPinchGestureRecognizer()
        view.addGestureRecognizer(tap)
        view.addGestureRecognizer(hold)
        view.addGestureRecognizer(pinch)
        coordinator.focusTap = tap
        coordinator.focusHold = hold
        coordinator.allowsFocus = false
        XCTAssertFalse(tap.isEnabled)
        XCTAssertFalse(hold.isEnabled)
        XCTAssertTrue(pinch.isEnabled)
        pinch.isEnabled = false
        coordinator.allowsFocus = true
        XCTAssertTrue(tap.isEnabled)
        XCTAssertTrue(hold.isEnabled)
        XCTAssertFalse(pinch.isEnabled)
    }

    @MainActor func testExposureTapReachesCallbackWithoutAutofocusFeedback() {
        var received: [(CGPoint, Bool)] = []
        let coordinator = CameraPreview.Coordinator(engine: CaptureSessionManager()) { received.append(($0, $1)) }
        coordinator.showsFocusFeedback = false
        coordinator.exposureOnly = true
        let point = CGPoint(x: 0.25, y: 0.75)
        XCTAssertTrue(coordinator.requestFocus(at: point, locked: false))
        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(received.first?.0, point)
        XCTAssertEqual(received.first?.1, false)
        coordinator.allowsFocus = false
        XCTAssertFalse(coordinator.requestFocus(at: point, locked: true))
        coordinator.allowsFocus = true
        XCTAssertFalse(coordinator.requestFocus(at: CGPoint(x: CGFloat.nan, y: 0.5), locked: false))
        XCTAssertFalse(coordinator.requestFocus(at: CGPoint(x: 1.1, y: 0.5), locked: false))
        XCTAssertEqual(received.count, 1)
    }

    @MainActor func testLockedMarkerIsClearedWhenPreviewIsResized() {
        let view = CameraPreview.PreviewView(frame: CGRect(x: 0, y: 0, width: 390, height: 760))
        view.layoutSubviews()
        let marker = UILabel(frame: CGRect(x: 300, y: 460, width: 64, height: 64))
        marker.text = "Locked"
        view.addSubview(marker); view.focusMarker = marker
        view.bounds.size = CGSize(width: 844, height: 300)
        view.layoutSubviews()
        XCTAssertNil(marker.superview)
        XCTAssertNil(view.focusMarker)
    }

    func testFineZoomUsesConsistentLogarithmicDistanceAndBounds() {
        XCTAssertEqual(ZoomDialScale.value(start: 1, translation: -160, pointsPerOctave: 160, minimum: 0.5, maximum: 10), 2, accuracy: 0.0001)
        XCTAssertEqual(ZoomDialScale.value(start: 2, translation: -160, pointsPerOctave: 160, minimum: 0.5, maximum: 10), 4, accuracy: 0.0001)
        XCTAssertEqual(ZoomDialScale.value(start: 2, translation: 160, pointsPerOctave: 160, minimum: 0.5, maximum: 10), 1, accuracy: 0.0001)
        for translation in [-Double.greatestFiniteMagnitude, -1_000_000, 1_000_000, Double.greatestFiniteMagnitude] {
            let value = ZoomDialScale.value(start: 1, translation: translation, pointsPerOctave: 160, minimum: 0.5, maximum: 10)
            XCTAssertTrue(value.isFinite)
            XCTAssertTrue((0.5...10).contains(value))
        }
    }

    func testFineZoomRejectsInvalidAndFixedRanges() {
        XCTAssertEqual(ZoomDialScale.value(start: 2, translation: .nan, pointsPerOctave: 160, minimum: 1, maximum: 5), 2)
        XCTAssertEqual(ZoomDialScale.value(start: 2, translation: 100, pointsPerOctave: 0, minimum: 1, maximum: 5), 2)
        XCTAssertEqual(ZoomDialScale.value(start: 2, translation: -100, pointsPerOctave: 160, minimum: 1, maximum: 1), 1)
        XCTAssertEqual(ZoomDialScale.clamped(.nan, minimum: 0.5, maximum: 5), 0.5)
        XCTAssertEqual(ZoomDialScale.clamped(2, minimum: 0, maximum: 5), 1)
        XCTAssertEqual(ZoomDialScale.clamped(2, minimum: 5, maximum: 1), 1)
    }

    func testControlsUseLetterboxSpaceAndKeepTheShutterClear() {
        let bounds = CGRect(x: 0, y: 0, width: 390, height: 760)
        let photo = CGRect(x: 0, y: 130, width: 390, height: 420)
        let top = PreviewGeometry.controlFrame(image: photo, bounds: bounds, topInset: 60, bottomInset: 150, height: 44, atTop: true)
        let bottom = PreviewGeometry.controlFrame(image: photo, bounds: bounds, topInset: 60, bottomInset: 150, height: 44, atTop: false)
        XCTAssertLessThanOrEqual(top.maxY, photo.minY)
        XCTAssertGreaterThanOrEqual(bottom.minY, photo.maxY)
        XCTAssertLessThanOrEqual(bottom.maxY, bounds.maxY - 150)
        let dial = PreviewGeometry.controlFrame(image: bounds, bounds: bounds, topInset: 60, bottomInset: 150, height: 140, atTop: false)
        XCTAssertEqual(dial.maxY, 610, accuracy: 0.001)
        XCTAssertFalse(PreviewGeometry.acceptsFocus(at: CGPoint(x: 195, y: dial.midY), bounds: bounds,
            controlStripHeight: 150, topControlStripHeight: 60, exclusionRects: [dial]))
        XCTAssertTrue(PreviewGeometry.acceptsFocus(at: CGPoint(x: 195, y: 300), bounds: bounds,
            controlStripHeight: 150, topControlStripHeight: 60, exclusionRects: [dial]))
    }

    func testControlPlacementFitsSmallAndInvalidLayouts() {
        for bounds in [CGRect(x: 0, y: 0, width: 150, height: 120), CGRect(x: 20, y: 30, width: 5, height: 10)] {
            let frame = PreviewGeometry.controlFrame(image: .zero, bounds: bounds, topInset: 1, bottomInset: 1, height: 176, atTop: true)
            XCTAssertTrue(bounds.contains(frame))
        }
        XCTAssertEqual(PreviewGeometry.controlFrame(image: .zero, bounds: .zero, topInset: 0, bottomInset: 0, height: 44, atTop: true), .zero)
        XCTAssertEqual(PreviewGeometry.controlFrame(image: .zero, bounds: CGRect(x: 0, y: 0, width: 100, height: 50), topInset: 30, bottomInset: 30, height: 44, atTop: true), .zero)
    }

    func testOverlayChromeProtectsTopAndBottomWithoutBlockingComposition() {
        let frame = CGRect(x: 0, y: 0, width: 390, height: 760)
        for x in stride(from: 0, through: 389, by: 17) {
            for y in [0, 30, 59, 540, 650, 759] {
                XCTAssertFalse(PreviewGeometry.acceptsFocus(at: CGPoint(x: x, y: y), bounds: frame,
                    controlStripHeight: 220, topControlStripHeight: 60))
            }
        }
        XCTAssertTrue(PreviewGeometry.acceptsFocus(at: CGPoint(x: 195, y: 300), bounds: frame,
            controlStripHeight: 220, topControlStripHeight: 60))
        XCTAssertFalse(PreviewGeometry.acceptsFocus(at: CGPoint(x: 195, y: 100), bounds: frame,
            controlStripHeight: 220, topControlStripHeight: 156))
        XCTAssertFalse(PreviewGeometry.acceptsFocus(at: CGPoint(x: 195, y: 300), bounds: frame,
            controlStripHeight: 220, topControlStripHeight: .nan))
    }

    func testPreviewControlsNeverBecomeFocusTaps() {
        let bounds = CGRect(x: 0, y: 0, width: 390, height: 520)
        // Reject the entire strip, including gaps between controls.
        for x in stride(from: 0, through: 389, by: 17) {
            for y in [476, 490, 519] {
                XCTAssertFalse(PreviewGeometry.acceptsFocus(at: CGPoint(x: x, y: y), bounds: bounds, controlStripHeight: 44))
            }
        }
        XCTAssertTrue(PreviewGeometry.acceptsFocus(at: CGPoint(x: 195, y: 475), bounds: bounds, controlStripHeight: 44))
        XCTAssertFalse(PreviewGeometry.acceptsFocus(at: CGPoint(x: 195, y: 400), bounds: bounds, controlStripHeight: 140))
        XCTAssertFalse(PreviewGeometry.acceptsFocus(at: CGPoint(x: CGFloat.nan, y: 20), bounds: bounds, controlStripHeight: 44))
        XCTAssertFalse(PreviewGeometry.acceptsFocus(at: .zero, bounds: .zero, controlStripHeight: 44))
    }

    func testPreviewRecoveryWaitsForFiveChecksAndDoesNotInterruptCapture() {
        var health = PreviewHealth()
        for time in 0..<4 { XCTAssertFalse(health.shouldRestart(previewing: false, eligible: true, now: Double(time))) }
        XCTAssertFalse(health.shouldRestart(previewing: false, eligible: false, now: 4))
        for time in 5..<9 { XCTAssertFalse(health.shouldRestart(previewing: false, eligible: true, now: Double(time))) }
        XCTAssertTrue(health.shouldRestart(previewing: false, eligible: true, now: 9))
        XCTAssertFalse(health.shouldRestart(previewing: true, eligible: true, now: 10))
        XCTAssertEqual(health.missedChecks, 0)
    }

    func testPreviewRecoveryHasCooldownAndStopsAfterTwoAttempts() {
        var health = PreviewHealth()
        var restarts: [Int] = []
        for time in 0..<60 {
            if health.shouldRestart(previewing: false, eligible: true, now: Double(time)) { restarts.append(time) }
        }
        XCTAssertEqual(restarts, [4, 19])
        XCTAssertEqual(health.attempts, 2)
    }

    func testPreviewRecoveryRearmsAfterSustainedPlayback() {
        var health = PreviewHealth()
        for time in 0...19 { _ = health.shouldRestart(previewing: false, eligible: true, now: Double(time)) }
        XCTAssertEqual(health.attempts, 2)
        for time in 20...34 { _ = health.shouldRestart(previewing: true, eligible: true, now: Double(time)) }
        XCTAssertEqual(health.attempts, 2)
        XCTAssertFalse(health.shouldRestart(previewing: true, eligible: true, now: 35))
        XCTAssertEqual(health.attempts, 0)
        for time in 36...39 { XCTAssertFalse(health.shouldRestart(previewing: false, eligible: true, now: Double(time))) }
        XCTAssertTrue(health.shouldRestart(previewing: false, eligible: true, now: 40))
    }

    func testZoomCanStopAtTheCurrentValueDuringARamp() {
        XCTAssertTrue(ZoomLimits.needsUpdate(current: 2, target: 2, ramping: true))
        XCTAssertFalse(ZoomLimits.needsUpdate(current: 2, target: 2, ramping: false))
        XCTAssertTrue(ZoomLimits.needsUpdate(current: 2, target: 1, ramping: false))
    }

    func testCaptureLabelsUseActualZoomAndRejectInvalidValues() {
        XCTAssertEqual(CaptureLensLabel.make(name: "Main", base: 1, factor: 2), "Main · 2.00×")
        XCTAssertEqual(CaptureLensLabel.make(name: "Ultra Wide", base: 0.5, factor: 1.5), "Ultra Wide · 0.75×")
        XCTAssertEqual(CaptureLensLabel.make(name: "Main", base: 1, factor: .nan), "Main")
    }

    func testRecentSummaryDoesNotKeepPhotoBytesButReviewLoadsOriginals() async throws {
        let store = CaptureStore(root: root)
        try await store.stage(photo())
        _ = try await store.finish(thumbnail: Data([7]))
        let summary = try await store.load("recent.plist", includingPhotos: false)
        XCTAssertEqual(summary?.photos.first?.data.count, 0)
        XCTAssertNotNil(summary?.photos.first?.fileName)
        XCTAssertEqual(summary?.thumbnail, Data([7]))
        let full = try await store.load("recent.plist")
        XCTAssertEqual(full?.photos.first?.data, Data([1, 2, 3]))
    }

    @MainActor
    func testRetryUsesExistingProtectedPhotoAndRequiresConfirmationAfterInterruptedSave() async throws {
        struct DeniedSaver: PhotoSaving {
            func save(_ photo: CapturedPhoto) async throws { throw PhotoLibrarySaver.SaveError.denied }
            func saveVideo(_ url: URL) async throws { throw PhotoLibrarySaver.SaveError.denied }
        }
        let store = CaptureStore(root: root)
        try await store.stage(photo())
        let before = try await store.load("pending.plist")
        try await store.beginSave()
        let model = CameraViewModel(saver: DeniedSaver(), store: store)
        for _ in 0..<200 {
            if !model.restoring { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(model.saveNeedsConfirmation)
        await model.retrySave()
        XCTAssertTrue(model.saveNeedsConfirmation)
        await model.retrySave(confirmPossibleDuplicate: true)
        XCTAssertTrue(model.recoveryProtected)
        XCTAssertNotNil(model.pendingPhoto)
        XCTAssertTrue(model.message?.contains("Not saved to Photos") == true)
        let after = try await store.load("pending.plist")
        XCTAssertEqual(after?.captureID, before?.captureID)
        XCTAssertEqual(after?.photos.first?.fileName, before?.photos.first?.fileName)
        XCTAssertEqual(after?.photos.first?.data, Data([1, 2, 3]))
    }

    func testUncertainSaveAndConfirmedSaveSurviveRelaunch() async throws {
        let store = CaptureStore(root: root)
        try await store.stage(photo())
        try await store.beginSave()
        let attempted = try await CaptureStore(root: root).load("pending.plist")
        XCTAssertEqual(attempted?.saveAttempted, true)
        XCTAssertEqual(attempted?.saved, false)
        try await store.markSaved()
        let saved = try await CaptureStore(root: root).load("pending.plist")
        XCTAssertEqual(saved?.saved, true)
        XCTAssertEqual(saved?.photos.first?.data, Data([1, 2, 3]))
    }

    func testSavedReceiptCannotMarkADifferentCaptureSaved() async throws {
        let store = CaptureStore(root: root)
        try await store.stage(photo())
        try await store.beginSave(); try await store.markSaved()
        try await store.stage(photo("Next", bytes: [9]))
        let pending = try await CaptureStore(root: root).load("pending.plist")
        XCTAssertEqual(pending?.saved, false)
        XCTAssertNotEqual(pending?.saveAttempted, true)
        XCTAssertEqual(pending?.photos.first?.data, Data([9]))
    }

    func testCorruptReceiptDoesNotOfferBlindRetry() async throws {
        let store = CaptureStore(root: root)
        try await store.stage(photo())
        try Data([1, 2]).write(to: root.appendingPathComponent("save-receipt.plist"))
        do { _ = try await store.load("pending.plist"); XCTFail("Unreadable save outcome must not be ignored") }
        catch { }
    }

    func testLegacyEmbeddedPhotoRecoveryCanStillBeFinished() async throws {
        let legacy = CaptureStore.Record(photos: [CaptureStore.Photo(photo(), index: 0)])
        try PropertyListEncoder().encode(legacy).write(to: root.appendingPathComponent("pending.plist"))
        let store = CaptureStore(root: root)
        let recovered = try await store.load("pending.plist")
        XCTAssertEqual(recovered?.photos.first?.data, Data([1, 2, 3]))
        try await store.beginSave(); try await store.markSaved()
        _ = try await store.finish(thumbnail: Data([7]))
        let recent = try await store.load("recent.plist")
        XCTAssertEqual(recent?.photos.first?.data, Data([1, 2, 3]))
        XCTAssertEqual(recent?.saved, true)
    }

    func testClearingRecentDeletesOnlyItsOriginalFiles() async throws {
        let store = CaptureStore(root: root)
        try await store.stage(photo())
        _ = try await store.finish(thumbnail: nil)
        try await store.stage(photo("Pending", bytes: [9]))
        try await store.clearRecent()
        let pending = try await store.load("pending.plist")
        XCTAssertEqual(pending?.photos.first?.data, Data([9]))
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".photo") }
        XCTAssertEqual(files.count, 1)
    }
    func testDiagnosticHistoryIsBoundedAndSurvivesEncoding() throws {
        var history = CameraDiagnosticHistory()
        for index in 0..<150 { history.append("event-\(index)") }
        XCTAssertEqual(history.entries.count, 120)
        XCTAssertEqual(history.entries.first, "event-30")
        XCTAssertEqual(history.entries.last, "event-149")
        history.append(String(repeating: "x", count: 1000))
        XCTAssertEqual(history.entries.last?.count, 240)
        let restored = try JSONDecoder().decode(CameraDiagnosticHistory.self, from: JSONEncoder().encode(history))
        XCTAssertEqual(restored.entries, history.entries)
    }

    func testRecoveryNeverRestartsDuringCaptureInterruptionOrBackground() {
        XCTAssertFalse(CameraRecoveryPolicy.mayAttempt(active: false, interrupted: false, busy: false, attempts: 0, lastAttempt: nil, now: 100))
        XCTAssertFalse(CameraRecoveryPolicy.mayAttempt(active: true, interrupted: true, busy: false, attempts: 0, lastAttempt: nil, now: 100))
        XCTAssertFalse(CameraRecoveryPolicy.mayAttempt(active: true, interrupted: false, busy: true, attempts: 0, lastAttempt: nil, now: 100))
        XCTAssertTrue(CameraRecoveryPolicy.mayAttempt(active: true, interrupted: false, busy: false, attempts: 0, lastAttempt: nil, now: 100))
    }

    func testRecoveryBackoffAndRetryLimit() {
        XCTAssertFalse(CameraRecoveryPolicy.mayAttempt(active: true, interrupted: false, busy: false, attempts: 1, lastAttempt: 95, now: 100))
        XCTAssertTrue(CameraRecoveryPolicy.mayAttempt(active: true, interrupted: false, busy: false, attempts: 1, lastAttempt: 90, now: 100))
        XCTAssertFalse(CameraRecoveryPolicy.mayAttempt(active: true, interrupted: false, busy: false, attempts: 2, lastAttempt: 80, now: 100))
    }

    func testPanoramaGuidancePrioritizesMotionAndRejectsInvalidSamples() {
        XCTAssertNil(PanoramaPolicy.motionWarning(speed: 0.1, tilt: 0.1))
        XCTAssertEqual(PanoramaPolicy.motionWarning(speed: 0.4, tilt: 0.3), "Slow down")
        XCTAssertEqual(PanoramaPolicy.motionWarning(speed: 0.1, tilt: 0.3), "Keep level")
        XCTAssertNotNil(PanoramaPolicy.motionWarning(speed: .nan, tilt: 0))
        XCTAssertNotNil(PanoramaPolicy.motionWarning(speed: 0, tilt: .infinity))
    }

    func testShutterChoicesRespectVideoFrameDurationAndKeepSelectionValid() {
        let choices = ShutterOptions.values(minimum: 1.0 / 8000, maximum: 1.0 / 120, requested: 1)
        XCTAssertTrue(choices.allSatisfy { $0 >= 1.0 / 8000 && $0 <= 1.0 / 120 })
        XCTAssertTrue(choices.contains(1.0 / 120))
        XCTAssertEqual(Set(choices).count, choices.count)
        XCTAssertTrue(ShutterOptions.values(minimum: 0, maximum: 1, requested: 1).isEmpty)
        XCTAssertTrue(ShutterOptions.values(minimum: 1, maximum: 0.5, requested: 1).isEmpty)
        XCTAssertTrue(ShutterOptions.values(minimum: 0.001, maximum: 1, requested: .nan).allSatisfy { $0.isFinite })
    }

    func testVideoPresetRecoversAfterSwitchingToLessCapableLens() {
        let options = [VideoQuality(width: 1920, fps: 60), VideoQuality(width: 1920, fps: 30)]
        XCTAssertEqual(VideoQuality.resolve(width: 3840, fps: 120, from: options), options[0])
        XCTAssertEqual(VideoQuality.resolve(width: 1920, fps: 120, from: options), options[0])
        XCTAssertEqual(VideoQuality.resolve(width: 1920, fps: 30, from: options), options[1])
        XCTAssertEqual(VideoQuality.resolve(width: 0, fps: 0, from: options), options[0])
        XCTAssertNil(VideoQuality.resolve(width: 3840, fps: 60, from: []))
    }

    func testResolutionChangePreservesCompatibleRateAndFallsBackSafely() {
        let options = [VideoQuality(width: 3840, fps: 60), VideoQuality(width: 3840, fps: 30),
                       VideoQuality(width: 1920, fps: 120), VideoQuality(width: 1920, fps: 30)]
        XCTAssertEqual(VideoQuality.selectWidth(3840, keepingFPS: 30, from: options)?.fps, 30)
        XCTAssertEqual(VideoQuality.selectWidth(3840, keepingFPS: 120, from: options)?.fps, 60)
        XCTAssertEqual(VideoQuality.selectWidth(1920, keepingFPS: nil, from: options)?.fps, 120)
        XCTAssertNil(VideoQuality.selectWidth(1280, keepingFPS: 30, from: options))
        XCTAssertNil(VideoQuality.selectWidth(3840, keepingFPS: 60, from: []))
    }

    func testAdaptiveToolPanelLeavesPreviewVisibleAndAvoidsShutterArea() {
        let bounds = CGRect(x: 0, y: 0, width: 820, height: 280)
        let image = CGRect(x: 40, y: 0, width: 740, height: 402)
        let side = PreviewGeometry.panelRect(image: image, bounds: bounds, preferredHeight: 460, sidePanel: true)
        XCTAssertTrue(image.intersection(bounds).contains(side))
        XCTAssertLessThanOrEqual(side.width, 340)
        XCTAssertGreaterThan(side.minX, image.midX)
        XCTAssertEqual(side.maxY, bounds.maxY - 10)
        let portrait = PreviewGeometry.panelRect(image: image, bounds: bounds, preferredHeight: 120)
        XCTAssertEqual(portrait.maxY, bounds.maxY - 10)
        XCTAssertEqual(portrait.height, 120)
    }

    func testSquareLandscapeSettingsUseReadableFullWidthPanel() {
        for size in [CGSize(width: 844, height: 390), CGSize(width: 932, height: 430), CGSize(width: 667, height: 375)] {
            let bounds = CGRect(x: 0, y: 0, width: size.width, height: size.height - 152)
            let image = CGRect(x: (size.width - size.height) / 2, y: 0, width: size.height, height: size.height)
            let visible = image.intersection(bounds).insetBy(dx: 10, dy: 10)
            let panel = PreviewGeometry.panelRect(image: image, bounds: bounds, preferredHeight: .infinity, sidePanel: true)
            XCTAssertTrue(bounds.contains(panel))
            XCTAssertEqual(panel.width, visible.width, accuracy: 0.001)
            XCTAssertGreaterThanOrEqual(panel.width, 320, "Header controls need room for their title too")
            XCTAssertEqual(panel.minX, visible.minX, accuracy: 0.001)
        }
        let tiny = CGRect(x: 0, y: 0, width: 240, height: 180)
        XCTAssertTrue(tiny.contains(PreviewGeometry.panelRect(image: tiny, bounds: tiny, preferredHeight: .infinity, sidePanel: true)))
    }

    func testToolbarSkipsRetiredShortcutsWithoutReorderingTheRest() {
        let saved = "Timer,Stabilizer,Grid,Flash,Grid"
        XCTAssertEqual(ToolbarItemChoice.restored(from: saved), [.timer, .grid, .flash])
        XCTAssertTrue(ToolbarItemChoice.restored(from: "Stabilizer").isEmpty)
        XCTAssertNil(ToolbarItemChoice(rawValue: "Stabilizer"))
    }

    func testDefaultToolbarAndEmptyCustomization() {
        XCTAssertEqual(ToolbarItemChoice.restored(from: ToolbarItemChoice.initial), [.flash, .format, .timer, .exposure])
        XCTAssertTrue(ToolbarItemChoice.restored(from: "").isEmpty)
    }

    func testQuickControlsReflectModeAndCameraSupport() {
        XCTAssertEqual(ToolbarItemChoice.restored(from: "Flash,Format,Timer,Shot style"), [.flash, .format, .timer, .style])
        let photo = CameraQuickItem.items(video: false, panorama: false, dual: false, depth: true,
                                          whiteBalance: true, flash: true, canPair: true)
        XCTAssertEqual(photo, [.framing, .timer, .flash, .layout, .exposure, .grid, .level, .style, .color, .focus, .depth, .longExposure])
        let fixed = CameraQuickItem.items(video: false, panorama: false, dual: false, depth: false,
                                          whiteBalance: false, flash: false, canPair: false)
        XCTAssertEqual(fixed, [.framing, .timer, .exposure, .grid, .level, .style, .focus, .longExposure])
        let dual = CameraQuickItem.items(video: false, panorama: false, dual: true, depth: true,
                                         whiteBalance: true, flash: true, canPair: true)
        XCTAssertEqual(dual, [.framing, .timer, .layout, .exposure, .grid, .level, .style, .focus])
        let pano = CameraQuickItem.items(video: false, panorama: true, dual: true, depth: true,
                                         whiteBalance: true, flash: true, canPair: true)
        XCTAssertEqual(pano, [.panorama, .timer, .layout, .exposure, .grid, .focus])
        let video = CameraQuickItem.items(video: true, panorama: false, dual: false, depth: true,
                                          whiteBalance: true, flash: true, canPair: true)
        XCTAssertEqual(video, [.video, .exposure, .grid, .level, .color, .focus])
    }

    func testQuickControlGridHasNoDuplicatesOrUnsupportedPairedTools() {
        for flags in 0..<128 {
            let video = flags & 1 != 0
            let pano = flags & 2 != 0
            let dual = flags & 4 != 0
            let items = CameraQuickItem.items(video: video, panorama: pano, dual: dual,
                depth: flags & 8 != 0, whiteBalance: flags & 16 != 0,
                flash: flags & 32 != 0, canPair: flags & 64 != 0)
            XCTAssertEqual(Set(items).count, items.count)
            XCTAssertEqual(items.contains(.timer), !video)
            XCTAssertEqual(items.contains(.layout), !video && (dual || flags & 64 != 0))
            XCTAssertEqual(items.contains(.framing), !video && !pano)
            XCTAssertTrue(items.contains(.grid) && items.contains(.exposure) && items.contains(.focus))
            if dual {
                XCTAssertFalse(items.contains(.color) || items.contains(.depth) || items.contains(.flash))
            }
        }
    }

    func testZoomMemoryKeepsPhysicalFactorsSeparateByModeAndLens() {
        var memory = CameraZoomMemory()
        memory.remember(2, deviceID: "main", mode: .photo)
        memory.remember(3, deviceID: "main", mode: .dual)
        memory.remember(1.5, deviceID: "wide", mode: .dual)
        memory.remember(4, deviceID: "main", mode: .video)
        memory.remember(1.25, deviceID: "main", mode: .pano)
        memory.remember(.infinity, deviceID: "main", mode: .photo)
        memory.remember(.nan, deviceID: "main", mode: .photo)
        memory.remember(0, deviceID: "main", mode: .photo)
        XCTAssertEqual(memory.factor(for: "main", mode: .photo), 2)
        XCTAssertEqual(memory.factor(for: "front", mode: .photo), 1)
        XCTAssertEqual(memory.values(for: .dual), ["main": 3, "wide": 1.5])
        XCTAssertTrue(memory.values(for: .dualPano).isEmpty)
        XCTAssertEqual(memory.factor(for: "main", mode: .video), 4)
        XCTAssertEqual(memory.factor(for: "main", mode: .pano), 1.25)
    }

    func testQuickControlsRequireADeliberateUpwardSwipe() {
        XCTAssertTrue(CameraChromePolicy.isUpwardSwipe(CGSize(width: 6, height: -45)))
        XCTAssertFalse(CameraChromePolicy.isUpwardSwipe(CGSize(width: 45, height: -30)))
        XCTAssertFalse(CameraChromePolicy.isUpwardSwipe(CGSize(width: 0, height: -27)))
        XCTAssertFalse(CameraChromePolicy.isUpwardSwipe(CGSize(width: 0, height: 45)))
        XCTAssertFalse(CameraChromePolicy.isUpwardSwipe(CGSize(width: 0, height: -CGFloat.infinity)))
    }

    func testRecordingPrefersAutomaticSupportWithinTheSelectedPreset() {
        XCTAssertEqual(MovieFormatSelection.preferredIndex(count: 3, current: 0) { $0 > 0 }, 1)
        XCTAssertEqual(MovieFormatSelection.preferredIndex(count: 3, current: 2) { $0 > 0 }, 2)
    }

    func testRecordingCanKeepThePresetWithoutStabilizationSupport() {
        XCTAssertEqual(MovieFormatSelection.preferredIndex(count: 3, current: 2) { _ in false }, 2)
        XCTAssertEqual(MovieFormatSelection.preferredIndex(count: 3, current: 9) { _ in false }, 0)
        XCTAssertEqual(MovieFormatSelection.preferredIndex(count: 3, current: nil) { _ in false }, 0)
        XCTAssertNil(MovieFormatSelection.preferredIndex(count: 0, current: nil) { _ in true })
    }

    func testVideoQualityPrefersResolutionThenFrameRate() {
        let options = [VideoQuality(width: 1920, fps: 240), VideoQuality(width: 3840, fps: 30),
                       VideoQuality(width: 3840, fps: 120), VideoQuality(width: 3840, fps: 120)]
        let ranked = VideoQuality.ranked(options)
        XCTAssertEqual(ranked.first, VideoQuality(width: 3840, fps: 120))
        XCTAssertEqual(ranked.count, 3)
        XCTAssertEqual(VideoQuality.ranked([VideoQuality(width: 1280, fps: 30)]).first?.width, 1280)
        XCTAssertTrue(VideoQuality.ranked([]).isEmpty)
    }

    func testToolPanelStaysInsideVisibleImageAcrossOrientations() {
        for bounds in [CGRect(x: 0, y: 0, width: 402, height: 820), CGRect(x: 0, y: 0, width: 820, height: 402)] {
            let image = bounds.insetBy(dx: 20, dy: 80)
            for height in [CGFloat(360), 620, .infinity] {
                let panel = PreviewGeometry.panelRect(image: image, bounds: bounds, preferredHeight: height)
                XCTAssertTrue(PreviewGeometry.isValid(panel))
                XCTAssertTrue(image.contains(panel), "Menus must not extend into letterboxing")
                XCTAssertLessThanOrEqual(panel.height, image.height - 20)
            }
        }
    }

    func testToolPanelHandlesCameraStartupAndInvalidFrames() {
        let bounds = CGRect(x: 0, y: 0, width: 402, height: 820)
        for image in [CGRect.zero, CGRect.null, CGRect(x: 900, y: 900, width: 100, height: 100)] {
            let panel = PreviewGeometry.panelRect(image: image, bounds: bounds, preferredHeight: 360)
            XCTAssertTrue(PreviewGeometry.isValid(panel))
            XCTAssertTrue(bounds.contains(panel))
        }
        XCTAssertEqual(PreviewGeometry.panelRect(image: .zero, bounds: .zero, preferredHeight: 360), .zero)
    }

    @MainActor
    func testFocusThenShutterShareOneControlAcknowledgment() {
        let waiters = ControlUpdateWaiters()
        var revision = 1
        var actions: [String] = []
        // A scheduled settings update may already be in flight before either tap.
        XCTAssertTrue(waiters.begin(revision: revision, completion: nil))
        XCTAssertFalse(waiters.begin(revision: revision) { applied in
            if applied { actions.append("focus A"); revision += 1 }
        })
        XCTAssertFalse(waiters.begin(revision: revision) { applied in
            if applied { actions.append("focus B"); revision += 1 }
        })
        XCTAssertFalse(waiters.begin(revision: revision) { applied in
            if applied { actions.append("shutter") }
        })
        waiters.finish(revision: 1, applied: true)
        XCTAssertEqual(actions, ["focus A", "focus B", "shutter"],
                       "Focus changes must not discard later actions waiting on the same update")
        waiters.finish(revision: 1, applied: true)
        XCTAssertEqual(actions.count, 3, "An acknowledgment must not repeat actions")
    }

    @MainActor
    func testRejectedControlsReleaseWaitersAndAllowRetry() {
        let waiters = ControlUpdateWaiters()
        var results: [Bool] = []
        XCTAssertTrue(waiters.begin(revision: 1) { results.append($0) })
        XCTAssertFalse(waiters.begin(revision: 1) { results.append($0) })
        waiters.finish(revision: 1, applied: false)
        XCTAssertEqual(results, [false, false])
        XCTAssertTrue(waiters.begin(revision: 1) { results.append($0) })
        waiters.finish(revision: 1, applied: true)
        XCTAssertEqual(results, [false, false, true])
    }

    @MainActor
    func testOldControlAcknowledgmentDoesNotDrainNewerActions() {
        let waiters = ControlUpdateWaiters()
        var actions: [String] = []
        XCTAssertTrue(waiters.begin(revision: 1) { applied in
            if applied { actions.append("old") }
        })
        XCTAssertTrue(waiters.begin(revision: 2) { applied in
            if applied { actions.append("new") }
        })
        waiters.finish(revision: 1, applied: false)
        XCTAssertTrue(actions.isEmpty)
        waiters.finish(revision: 2, applied: true)
        XCTAssertEqual(actions, ["new"])
    }

    @MainActor
    func testDeferredShutterCoalescesTapsAndRecoversAfterRejection() throws {
        let actions = DeferredCameraActions()
        var shots = 0
        let first = try XCTUnwrap(actions.prepare(shutter: true) { shots += 1 })
        XCTAssertNil(actions.prepare(shutter: true) { shots += 1 })
        first(false)
        XCTAssertEqual(shots, 0)
        let next = try XCTUnwrap(actions.prepare(shutter: true) { shots += 1 })
        next(true)
        XCTAssertEqual(shots, 1)
    }

    @MainActor
    func testCameraSwitchInvalidatesWaitingFocusAndShutter() throws {
        let actions = DeferredCameraActions()
        var events: [String] = []
        let focus = try XCTUnwrap(actions.prepare(shutter: false) { events.append("old focus") })
        let shutter = try XCTUnwrap(actions.prepare(shutter: true) { events.append("old shutter") })
        actions.cancel()
        let next = try XCTUnwrap(actions.prepare(shutter: true) { events.append("new shutter") })
        focus(true)
        shutter(true)
        XCTAssertNil(actions.prepare(shutter: true) { events.append("duplicate") })
        next(true)
        XCTAssertEqual(events, ["new shutter"])
    }

    @MainActor
    func testOldPreviewReportsCannotReplaceTheNewMode() async throws {
        let model = CameraViewModel(store: CaptureStore(root: root))
        for _ in 0..<200 where model.restoring { try await Task.sleep(nanoseconds: 10_000_000) }
        model.selectMode(.video)
        // With no device configured the engine rejects video but still acknowledges the request.
        for _ in 0..<200 where model.configuring { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(model.configuring)
        XCTAssertNil(model.preparingMode)
        XCTAssertEqual(model.camera.configurationRevision, 1)
        var old = CameraSnapshot()
        old.dualEnabled = true
        old.flashAvailable = true
        let updated = expectation(description: "Current meter received")
        var receivedStaleReport = false
        let observation = model.$camera.sink { snapshot in
            if snapshot.dualEnabled || snapshot.flashAvailable { receivedStaleReport = true }
            if snapshot.exposureLabel == "New meter" { updated.fulfill() }
        }
        model.engine.onChange?(old)
        model.engine.onMeter?(old)
        var current = model.camera
        current.exposureLabel = "New meter"
        current.flashAvailable = false
        model.engine.onMeter?(current)
        await fulfillment(of: [updated], timeout: 2)
        observation.cancel()
        XCTAssertFalse(receivedStaleReport)
        XCTAssertFalse(model.camera.dualEnabled)
        XCTAssertEqual(model.camera.configurationRevision, 1)
        XCTAssertFalse(model.camera.flashAvailable)
    }

    @MainActor
    func testPanoramaModeCannotBeReplacedByPhotoStyles() async throws {
        let model = CameraViewModel()
        for _ in 0..<200 {
            if !model.restoring { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(model.restoring, "Recovery loading must complete before testing mode changes")
        XCTAssertTrue(model.canConfigure)
        model.selectPhotoAspect(.wide)
        model.enablePanorama()
        XCTAssertTrue(model.panoramaSelected)
        XCTAssertEqual(model.photoAspect, .wide, "Temporary mode changes must retain the photo framing choice")
        XCTAssertEqual(model.effectivePhotoAspect, .full, "Pano must not use the photo crop")
        model.exposureBias = 1
        model.chooseCaptureMode(1)
        XCTAssertEqual(model.exposureBias, 1, "Selecting the current mode must not reset adjustments")
        model.setNightEnabled(true)
        model.enableLongExposure()
        XCTAssertTrue(model.panoramaSelected)
        XCTAssertEqual(model.captureStyle, "Auto")
        model.chooseCaptureMode(0)
        XCTAssertFalse(model.panoramaSelected)
        XCTAssertEqual(model.effectivePhotoAspect, .wide)
        model.enableLongExposure()
        XCTAssertEqual(model.captureStyle, "Long Exposure")
        model.setDualEnabled(true)
        XCTAssertEqual(model.captureStyle, "Auto")
        XCTAssertEqual(model.photoAspect, .wide, "Dropping a Single-only style must not reset framing")
        model.timerSeconds = 10
        model.burstEnabled = true
        model.resetControls()
        XCTAssertEqual(model.timerSeconds, 0)
        XCTAssertFalse(model.burstEnabled)
        XCTAssertEqual(model.photoAspect, .full, "An explicit reset restores the original framing")
        model.setActive(false)
    }

    @MainActor
    func testFocusMeteringResetPreservesFramingColorAndManualCaptureStyle() async throws {
        let model = CameraViewModel()
        for _ in 0..<200 {
            if !model.restoring { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(model.canConfigure)
        model.selectPhotoAspect(.wide)
        model.enableLongExposure()
        var custom = model.controls
        custom.automaticWhiteBalance = false; custom.temperature = 6400; custom.tint = 12
        custom.automaticExposure = false; custom.iso = 320; custom.shutterSeconds = 0.5
        custom.automaticFocus = false; custom.lensPosition = 0.8
        model.controls = custom
        model.exposureBias = 1
        model.exposurePointOnly = true
        model.resetFocusAndMetering()
        XCTAssertEqual(model.photoAspect, .wide)
        XCTAssertEqual(model.captureStyle, "Long Exposure")
        XCTAssertEqual(model.controls.automaticWhiteBalance, custom.automaticWhiteBalance)
        XCTAssertEqual(model.controls.temperature, custom.temperature)
        XCTAssertEqual(model.controls.tint, custom.tint)
        XCTAssertEqual(model.controls.automaticExposure, custom.automaticExposure)
        XCTAssertEqual(model.controls.iso, custom.iso)
        XCTAssertEqual(model.controls.shutterSeconds, custom.shutterSeconds)
        XCTAssertEqual(model.controls.flash, custom.flash)
        XCTAssertTrue(model.controls.automaticFocus)
        XCTAssertFalse(model.controls.facePriority)
        XCTAssertFalse(model.exposurePointOnly)
        XCTAssertEqual(model.exposureBias, 0)
        model.setActive(false)
    }

    @MainActor
    func testModeAdviceClearsWithoutDiscardingCaptureWarnings() async throws {
        let model = CameraViewModel()
        for _ in 0..<200 {
            if !model.restoring { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(model.canConfigure)
        let warning = "Not saved to Photos. A recovery copy is on this iPhone."
        model.message = warning
        model.setNightEnabled(true)
        XCTAssertNotNil(model.modeAdvice)
        XCTAssertEqual(model.message, warning)
        // Photo-to-Video invokes this reset before reconfiguring the camera.
        model.resetTemporarySettings()
        XCTAssertNil(model.modeAdvice)
        XCTAssertEqual(model.message, warning)
        model.enableLongExposure()
        XCTAssertNotNil(model.modeAdvice)
        model.resetTemporarySettings()
        XCTAssertNil(model.modeAdvice)
        XCTAssertEqual(model.message, warning)
        model.activate(.burst)
        XCTAssertNotNil(model.modeAdvice)
        model.resetTemporarySettings()
        XCTAssertNil(model.modeAdvice)
        XCTAssertEqual(model.message, warning)
        model.enablePanorama()
        model.activate(.night)
        XCTAssertNotNil(model.modeAdvice)
        model.disablePanorama()
        XCTAssertNil(model.modeAdvice)
        XCTAssertEqual(model.message, warning)
        model.setActive(false)
    }

    @MainActor
    func testPanoramaGuidanceDoesNotLeakAcrossModes() async throws {
        let model = CameraViewModel()
        for _ in 0..<200 {
            if !model.restoring { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(model.restoring)
        for method in PanoramaMethod.allCases {
            model.panoramaMethod = method
            model.enablePanorama()
            XCTAssertTrue(model.panoramaSelected)
            XCTAssertNil(model.message, "Idle instructions must not enter the shared status banner")
            model.message = method.instructions
            model.chooseCaptureMode(0)
            XCTAssertFalse(model.panoramaSelected)
            XCTAssertNil(model.message)
            model.enablePanorama()
            model.message = method.instructions
            // Photo-to-Video uses this reset before asynchronous camera reconfiguration.
            model.resetTemporarySettings()
            XCTAssertFalse(model.panoramaSelected)
            XCTAssertNil(model.message)
        }
        model.setActive(false)
    }

    func testQuickToolsOnlyChangeLensesOnTheCurrentSide() {
        let wide = CameraLens(id: "wide", name: "Wide", isFront: false)
        let ultra = CameraLens(id: "ultra", name: "Ultra Wide", isFront: false)
        let front = CameraLens(id: "front", name: "Front", isFront: true)
        let rearDepth = CameraLens(id: "rearDepth", name: "Depth", isFront: false)
        let selfieDepth = CameraLens(id: "selfieDepth", name: "Front Depth", isFront: true)
        var camera = CameraSnapshot()
        camera.lenses = [wide, ultra, front, selfieDepth]
        XCTAssertNil(camera.fallbackLens(for: .depth))
        camera.selectedID = ultra.id
        XCTAssertNil(camera.fallbackLens(for: .depth), "Front-only Depth must not flip the camera")
        XCTAssertEqual(camera.fallbackLens(for: .action), wide)
        camera.lenses.insert(rearDepth, at: 0)
        XCTAssertEqual(camera.fallbackLens(for: .depth), rearDepth)
        camera.selectedID = front.id
        XCTAssertNil(camera.fallbackLens(for: .action))
        XCTAssertNil(camera.fallbackLens(for: .eye))
        XCTAssertEqual(camera.fallbackLens(for: .depth), selfieDepth)
        camera.selectedID = selfieDepth.id
        XCTAssertNil(camera.fallbackLens(for: .depth), "Do not retry the same unsupported lens")
        camera.selectedID = wide.id
        camera.depthAvailable = true
        XCTAssertNil(camera.fallbackLens(for: .depth))
    }

    @MainActor
    func testQuickStylesKeepTimerAndIndependentAdjustments() async throws {
        let model = CameraViewModel(store: CaptureStore(root: root))
        for _ in 0..<200 where model.restoring { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(model.canConfigure)
        model.timerSeconds = 10
        model.exposureBias = 1
        model.exposurePointOnly = true
        model.controls.automaticFocus = false
        model.controls.lensPosition = 0.7
        model.controls.automaticWhiteBalance = false
        model.controls.temperature = 4700
        model.controls.flash = .auto
        let adjustments = model.controls
        model.activate(.burst)
        XCTAssertTrue(model.burstEnabled)
        XCTAssertEqual(model.timerSeconds, 10)
        model.activate(.automatic)
        XCTAssertFalse(model.burstEnabled)
        XCTAssertEqual(model.timerSeconds, 10)
        model.activate(.night)
        XCTAssertEqual(model.captureStyle, "Night")
        XCTAssertEqual(model.timerSeconds, 10)
        model.setNightEnabled(false)
        model.enableLongExposure()
        model.activate(.automatic)
        XCTAssertEqual(model.timerSeconds, 10)
        XCTAssertEqual(model.controls, adjustments)
        XCTAssertEqual(model.exposureBias, 1)
        XCTAssertTrue(model.exposurePointOnly)
        model.resetControls()
        XCTAssertEqual(model.timerSeconds, 0)
        XCTAssertEqual(model.controls, CameraControls())
    }

    @MainActor
    func testNightAndActionKeepTheirStyleOnScheduledAndImmediateUpdates() async throws {
        let model = CameraViewModel(store: CaptureStore(root: root))
        for _ in 0..<200 where model.restoring { try await Task.sleep(nanoseconds: 10_000_000) }
        var camera = CameraSnapshot()
        camera.customExposureAvailable = true
        model.engine.onChange?(camera)
        for _ in 0..<200 where !model.camera.customExposureAvailable { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(model.camera.customExposureAvailable)
        model.timerSeconds = 3
        model.controls.automaticExposure = false
        model.controls.iso = 320
        model.controls.shutterSeconds = 0.02
        model.activate(.night)
        model.controlBinding.automaticWhiteBalance.wrappedValue = false
        model.applyControls()
        XCTAssertEqual(model.captureStyle, "Night")
        model.controlBinding.temperature.wrappedValue = 4800
        model.flushPendingControls()
        XCTAssertEqual(model.captureStyle, "Night")
        model.activate(.action)
        XCTAssertEqual(model.controls.shutterSeconds, 1.0 / 500)
        model.controlBinding.automaticFocus.wrappedValue = false
        model.applyControls()
        XCTAssertEqual(model.captureStyle, "Action")
        model.controlBinding.lensPosition.wrappedValue = 0.6
        model.flushPendingControls()
        XCTAssertEqual(model.captureStyle, "Action")
        XCTAssertTrue(model.burstEnabled)
        XCTAssertEqual(model.timerSeconds, 3)
        model.activate(.automatic)
        XCTAssertFalse(model.burstEnabled)
        XCTAssertFalse(model.controls.automaticExposure)
        XCTAssertEqual(model.controls.iso, 320)
        XCTAssertEqual(model.controls.shutterSeconds, 0.02)
        XCTAssertFalse(model.controls.automaticFocus)
        XCTAssertEqual(model.controls.lensPosition, 0.6)
        XCTAssertEqual(model.controls.temperature, 4800)
        XCTAssertEqual(model.timerSeconds, 3)
        model.activate(.action)
        model.controlBinding.shutterSeconds.wrappedValue = 0.01
        model.activate(.automatic)
        XCTAssertEqual(model.controls.shutterSeconds, 0.01)
    }

    @MainActor
    func testLongExposureAndDepthCannotBothControlFraming() async throws {
        let model = CameraViewModel(store: CaptureStore(root: root))
        for _ in 0..<200 where model.restoring { try await Task.sleep(nanoseconds: 10_000_000) }
        var camera = CameraSnapshot()
        camera.depthAvailable = true
        camera.depthEnabled = true
        model.engine.onChange?(camera)
        for _ in 0..<200 where !model.camera.depthEnabled { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(model.depthActive)
        model.timerSeconds = 3
        model.enableLongExposure()
        XCTAssertFalse(model.depthActive, "A stale depth report must not lock the crop")
        model.selectPhotoAspect(.wide)
        XCTAssertEqual(model.effectivePhotoAspect, .wide)
        model.activate(.depth)
        XCTAssertEqual(model.captureStyle, "Auto")
        XCTAssertFalse(model.burstEnabled)
        XCTAssertEqual(model.effectivePhotoAspect, .full)
        XCTAssertEqual(model.timerSeconds, 3)
    }

    @MainActor
    func testControlEditsSurviveInterruptionAndPreserveLongExposure() async throws {
        let model = CameraViewModel()
        for _ in 0..<200 {
            if !model.restoring { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(model.restoring)
        model.controlBinding.flash.wrappedValue = .on
        XCTAssertTrue(model.controlsNeedApply, "A shortcut must schedule the camera update without a settings panel")
        model.setActive(false)
        XCTAssertTrue(model.controlsNeedApply, "An interruption must retain the unapplied edit")
        let applied = await withCheckedContinuation { continuation in
            model.flushPendingControls { continuation.resume(returning: $0) }
        }
        XCTAssertFalse(applied, "An unconfigured camera must reject the update")
        XCTAssertTrue(model.controlsNeedApply, "A rejected edit must remain pending for retry")
        XCTAssertEqual(model.controls.flash, .on)
        model.enableLongExposure()
        model.controlBinding.lensPosition.wrappedValue = 0.7
        model.controlBinding.automaticFocus.wrappedValue = false
        model.applyControls()
        XCTAssertEqual(model.captureStyle, "Long Exposure")
        XCTAssertTrue(model.controlsNeedApply, "An update stays pending until acknowledged")
        model.controlBinding.iso.wrappedValue = 200
        XCTAssertTrue(model.controlsNeedApply)
        model.resetControls()
        XCTAssertTrue(model.controlsNeedApply, "Reset must also wait for camera acknowledgment")
        XCTAssertEqual(model.controls, CameraControls(), "Reset must supersede the prior values")
        model.setActive(false)
    }

    @MainActor
    func testRetryingPresetDoesNotReplaceNightStyle() async throws {
        let model = CameraViewModel()
        for _ in 0..<200 {
            if !model.restoring { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(model.restoring)
        model.setNightEnabled(true)
        XCTAssertEqual(model.captureStyle, "Night")
        let applied = await withCheckedContinuation { continuation in
            model.flushPendingControls { continuation.resume(returning: $0) }
        }
        XCTAssertFalse(applied)
        XCTAssertTrue(model.controlsNeedApply)
        XCTAssertEqual(model.captureStyle, "Night", "Retrying settings must not change the selected capture style")
        model.setActive(false)
    }

    func testStitchFinishRequiresEnoughCompletedPhotos() {
        XCTAssertFalse(PanoramaPolicy.canFinish(frames: 0, takingPhoto: false))
        XCTAssertFalse(PanoramaPolicy.canFinish(frames: 2, takingPhoto: false))
        XCTAssertFalse(PanoramaPolicy.canFinish(frames: 3, takingPhoto: true))
        XCTAssertTrue(PanoramaPolicy.canFinish(frames: 3, takingPhoto: false))
    }

    func testPanoramaStopNoticeSurvivesRecoveryAndOldJournalsDecode() throws {
        let old = Data(#"{"files":[],"labels":[],"direction":"Right","readyToSave":false,"saved":false}"#.utf8)
        var journal = try JSONDecoder().decode(PanoramaFileStore.Journal.self, from: old)
        XCTAssertNil(journal.stopNotice)
        journal.stopNotice = "Capture stopped at the storage limit."
        let restored = try JSONDecoder().decode(PanoramaFileStore.Journal.self, from: JSONEncoder().encode(journal))
        XCTAssertEqual(restored.stopNotice, journal.stopNotice)
    }

    func testUnrelatedControlChangesDoNotReapplyFocus() {
        let original = CameraControls()
        var updated = original; updated.flash = .on
        var changes = CameraControlChanges(from: original, to: updated)
        XCTAssertFalse(changes.focus)
        XCTAssertFalse(changes.exposure)
        XCTAssertFalse(changes.whiteBalance)
        updated = original; updated.temperature = 6200
        changes = CameraControlChanges(from: original, to: updated)
        XCTAssertTrue(changes.whiteBalance)
        XCTAssertFalse(changes.focus)
        XCTAssertFalse(changes.exposure)
        updated = original; updated.iso = 800
        changes = CameraControlChanges(from: original, to: updated)
        XCTAssertTrue(changes.exposure)
        XCTAssertFalse(changes.focus)
        updated = original; updated.automaticFocus = false
        XCTAssertTrue(CameraControlChanges(from: original, to: updated).focus)
    }

    @MainActor
    func testRecoveryActionsAreUnavailableDuringStartup() async throws {
        let model = CameraViewModel()
        XCTAssertTrue(model.restoring)
        XCTAssertFalse(model.canUseRecovery)
        model.discard()
        XCTAssertFalse(model.busy, "Discard must not start while recovery is loading")
        await model.retrySave()
        XCTAssertFalse(model.recoveryActionRunning, "Retry must not overlap startup recovery")
        for _ in 0..<200 {
            if !model.restoring { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(model.restoring)
        model.reviewingBurst = true
        XCTAssertFalse(model.canUseRecovery, "Burst review has its own Save and Discard actions")
        model.reviewingBurst = false
        model.setActive(false)
    }

    func testPanoramaDoesNotRecommendUnavailableNightMode() {
        XCTAssertNil(SceneAdvice.text(shutter: 0.1, iso: 1600, dual: false, night: false, panorama: true))
        XCTAssertNil(SceneAdvice.text(shutter: 0.1, iso: 1600, dual: true, night: false, panorama: true))
        XCTAssertNotNil(SceneAdvice.text(shutter: 0.1, iso: 1600, dual: false, night: false))
    }

    func testAbandonedStackCleanupLeavesUnrelatedFilesAndRecoveryIntact() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let abandoned = root.appendingPathComponent("camera-xt-stack-" + UUID().uuidString, isDirectory: true)
        let unrelated = root.appendingPathComponent("camera-xt-stack-not-a-session", isDirectory: true)
        let recovery = root.appendingPathComponent("CaptureRecovery", isDirectory: true)
        for directory in [abandoned, unrelated, recovery] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data([1, 2, 3]).write(to: directory.appendingPathComponent("frame.image"))
        }
        await PanoramaFileStore.cleanupAbandonedStacks(in: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: abandoned.path))
        XCTAssertEqual(try Data(contentsOf: unrelated.appendingPathComponent("frame.image")), Data([1, 2, 3]))
        XCTAssertEqual(try Data(contentsOf: recovery.appendingPathComponent("frame.image")), Data([1, 2, 3]))
    }

    func testPanoramaPreferencesRoundTripAndOlderSettingsDecode() throws {
        var setup = SavedCameraSetup(lensID: nil, video: false, dual: true, dualMode: "Fast",
            style: "Auto", controls: CameraControls(), bias: 0, dualBrightness: [0, 0], zooms: [],
            timer: 0, burst: false, videoWidth: 1920, videoFPS: 30,
            depth: false, eye: false, analysis: "Off", exposurePointOnly: false)
        setup.panorama = true; setup.panoramaMethod = "Stitch"; setup.panoramaDirection = "Left"
        setup.longExposureStyle = LongExposureStyle.trails.rawValue; setup.longExposureSeconds = 120
        setup.photoAspect = PhotoAspectRatio.wide.rawValue
        let data = try JSONEncoder().encode(setup)
        let restored = try JSONDecoder().decode(SavedCameraSetup.self, from: data)
        XCTAssertEqual(restored.restoredDualMode, .fast)
        var night = restored
        night.style = "Night"
        XCTAssertEqual(night.restoredDualMode, .detail)
        night.style = "Auto"; night.dualMode = "Older preset"
        XCTAssertEqual(night.restoredDualMode, .detail)
        XCTAssertEqual(restored.panorama, true)
        XCTAssertEqual(restored.panoramaMethod, "Stitch")
        XCTAssertEqual(restored.panoramaDirection, "Left")
        XCTAssertEqual(restored.longExposureStyle, LongExposureStyle.trails.rawValue)
        XCTAssertEqual(restored.longExposureSeconds, 120)
        XCTAssertEqual(restored.photoAspect, PhotoAspectRatio.wide.rawValue)
        XCTAssertEqual(restored, setup)
        var changed = restored; changed.longExposureSeconds = 300
        XCTAssertNotEqual(changed, setup, "Preference comparisons must notice duration edits")
        changed = restored; changed.controls.iso += 1
        XCTAssertNotEqual(changed, setup, "Preference comparisons must notice manual control edits")
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(old["stabilization"])
        XCTAssertNil(old["videoStabilization"])
        old["stabilization"] = false
        old["videoStabilization"] = "Smooth"
        let migrated = try JSONDecoder().decode(SavedCameraSetup.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertEqual(migrated, setup)
        for key in ["panorama", "panoramaMethod", "panoramaDirection", "longExposureStyle", "longExposureSeconds", "photoAspect", "videoStabilization"] { old.removeValue(forKey: key) }
        old["style"] = "Panorama"
        let legacy = try JSONDecoder().decode(SavedCameraSetup.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertNil(legacy.panorama)
        XCTAssertNil(legacy.longExposureStyle)
        XCTAssertNil(legacy.longExposureSeconds)
        XCTAssertNil(legacy.photoAspect)
        XCTAssertEqual(legacy.style, "Panorama")
    }

    func testPanoramaJournalRetainsAcceptedFilesAndCommitsUndo() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { PanoramaFileStore.remove(directory) }
        let first = try await PanoramaFileStore.write([Data([1, 2]), Data([3, 4])], directory: directory, frame: 0)
        let second = try await PanoramaFileStore.write([Data([5, 6]), Data([7, 8])], directory: directory, frame: 1)
        var journal = PanoramaFileStore.Journal(files: [[first[0].lastPathComponent, second[0].lastPathComponent],
            [first[1].lastPathComponent, second[1].lastPathComponent]], labels: ["Main", "Ultra Wide"], direction: "Right")
        try await PanoramaFileStore.checkpoint(journal, directory: directory)
        let restored = try await PanoramaFileStore.load(directory: directory)
        XCTAssertEqual(restored?.files, journal.files)
        journal.files = journal.files.map { Array($0.dropLast()) }
        try await PanoramaFileStore.checkpoint(journal, directory: directory)
        PanoramaFileStore.deleteFiles(second)
        let undone = try await PanoramaFileStore.load(directory: directory)
        XCTAssertEqual(undone?.files.first?.count, 1)
        XCTAssertEqual(try Data(contentsOf: first[0]), Data([1, 2]))
        journal.readyToSave = true
        try await PanoramaFileStore.checkpoint(journal, directory: directory)
        let ready = try await PanoramaFileStore.load(directory: directory)
        XCTAssertEqual(ready?.readyToSave, true)
        journal.saved = true
        try await PanoramaFileStore.checkpoint(journal, directory: directory)
        let saved = try await PanoramaFileStore.load(directory: directory)
        XCTAssertEqual(saved?.saved, true, "Keep the committed marker until both recovery stores are cleaned")
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))
        try await PanoramaFileStore.clear(directory: directory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testPanoramaJournalLoadsWhenOneLensFrameIsMissing() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { PanoramaFileStore.remove(directory) }
        let pair = try await PanoramaFileStore.write([Data([1]), Data([2])], directory: directory, frame: 0)
        let journal = PanoramaFileStore.Journal(files: [[pair[0].lastPathComponent], [pair[1].lastPathComponent]],
            labels: ["Main", "Ultra Wide"], direction: "Right")
        try await PanoramaFileStore.checkpoint(journal, directory: directory)
        try FileManager.default.removeItem(at: pair[0])
        let restored = try await PanoramaFileStore.load(directory: directory)
        XCTAssertEqual(restored?.files, journal.files, "Preserve lens ordering and allow recovery of the intact camera")
        XCTAssertEqual(try Data(contentsOf: pair[1]), Data([2]))
    }

    func testPanoramaRecoveryRejectsUnsafePaths() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { PanoramaFileStore.remove(directory) }
        let journal = PanoramaFileStore.Journal(files: [["../outside.image"]], labels: ["Main"], direction: "Right")
        try await PanoramaFileStore.checkpoint(journal, directory: directory)
        do {
            _ = try await PanoramaFileStore.load(directory: directory)
            XCTFail("Recovery must reject paths outside its own directory")
        } catch { XCTAssertTrue(error is PanoramaFailure) }
    }

    func testPanoramaPolicyRejectsReverseFastAndVerticalMovement() {
        let size = CGSize(width: 512, height: 384)
        XCTAssertTrue(PanoramaPolicy.accepts(CGAffineTransform(translationX: 80, y: 2), size: size, direction: .right))
        XCTAssertTrue(PanoramaPolicy.accepts(CGAffineTransform(translationX: -80, y: 2), size: size, direction: .left))
        XCTAssertFalse(PanoramaPolicy.accepts(CGAffineTransform(translationX: -80, y: 0), size: size, direction: .right))
        XCTAssertFalse(PanoramaPolicy.accepts(CGAffineTransform(translationX: 300, y: 0), size: size, direction: .right))
        XCTAssertFalse(PanoramaPolicy.accepts(CGAffineTransform(translationX: 80, y: 90), size: size, direction: .right))
        XCTAssertFalse(PanoramaPolicy.accepts(CGAffineTransform(translationX: .nan, y: 0), size: size, direction: .right))
    }

    func testPanoramaStitchesBothDirectionsAndSeparateLensOutputs() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let scene = UIGraphicsImageRenderer(size: CGSize(width: 800, height: 384), format: format).image { context in
            for y in stride(from: 0, to: 384, by: 8) {
                for x in stride(from: 0, to: 800, by: 8) {
                    let horizontal: Int = x * 73
                    let vertical: Int = y * 137
                    let mixed: Int = x * y * 11
                    let value: CGFloat = CGFloat((horizontal + vertical + mixed) % 251) / 251.0
                    UIColor(hue: value, saturation: 0.65, brightness: 0.3 + 0.7 * value, alpha: 1).setFill()
                    context.fill(CGRect(x: x, y: y, width: 8, height: 8))
                }
            }
        }
        let full = try XCTUnwrap(scene.cgImage)
        var files: [URL] = []
        for offset in [0, 80, 160, 240] {
            let crop = try XCTUnwrap(full.cropping(to: CGRect(x: offset, y: 0, width: 512, height: 384)))
            let data = try XCTUnwrap(UIImage(cgImage: crop).pngData())
            let file = directory.appendingPathComponent("\(offset).png"); try data.write(to: file); files.append(file)
        }
        let next = try Data(contentsOf: files[1])
        let same = try Data(contentsOf: files[0])
        let accepted = try await PanoramaStitcher.checkOverlap(previous: [files[0], files[0]], next: [next, next], direction: .right, cancellation: NightWorkCancellation())
        XCTAssertTrue(accepted)
        let oneStationary = try await PanoramaStitcher.checkOverlap(previous: [files[0], files[0]], next: [next, same], direction: .right, cancellation: NightWorkCancellation())
        XCTAssertFalse(oneStationary, "Both lenses must overlap and move before accepting the pair")
        let reversed = try await PanoramaStitcher.checkOverlap(previous: [files[0]], next: [next], direction: .left, cancellation: NightWorkCancellation())
        XCTAssertFalse(reversed)
        let staged = try await PanoramaFileStore.write([next, same], directory: directory.appendingPathComponent("staged"), frame: 1)
        XCTAssertEqual(try Data(contentsOf: staged[0]), next)
        XCTAssertEqual(try Data(contentsOf: staged[1]), same)
        let thumbnail = try await PanoramaFileStore.thumbnail(next)
        XCTAssertLessThanOrEqual(try XCTUnwrap(UIImage(data: thumbnail)).size.width, 240)
        for direction in PanoramaDirection.allCases {
            let ordered = direction == .right ? files : Array(files.reversed())
            let result = try await PanoramaStitcher.process(files: [ordered, ordered], labels: ["Main", "Ultra Wide"], direction: direction, cancellation: NightWorkCancellation())
            XCTAssertEqual(result.companions.count, 1)
            XCTAssertTrue(result.lensLabel?.contains("Main") == true)
            XCTAssertTrue(result.companions[0].lensLabel?.contains("Ultra Wide") == true)
            XCTAssertGreaterThan(result.dimensions.width, 700)
            XCTAssertLessThanOrEqual(result.dimensions.width, 760)
            XCTAssertGreaterThan(result.dimensions.height, 370)
            XCTAssertEqual(result.dimensions.width, result.companions[0].dimensions.width)
        }
        let partial = try await PanoramaStitcher.process(files: [files, [files[0]]], labels: ["Main", "Ultra Wide"], direction: .right, cancellation: NightWorkCancellation())
        XCTAssertGreaterThan(partial.dimensions.width, 700)
        XCTAssertEqual(partial.companions.count, 1)
        XCTAssertTrue(partial.companions[0].lensLabel?.contains("Reference") == true)
        XCTAssertEqual(partial.warning, "One panorama saved; the other camera kept as a photo.")
        let missing = directory.appendingPathComponent("missing.image")
        let corrupt = directory.appendingPathComponent("corrupt.image")
        try Data([0, 1, 2]).write(to: corrupt)
        let salvaged = try await PanoramaStitcher.process(files: [files + [missing, corrupt]], labels: ["Main"], direction: .right, cancellation: NightWorkCancellation())
        XCTAssertGreaterThan(salvaged.dimensions.width, 700)
        XCTAssertTrue(salvaged.warning?.contains("coverage may be incomplete") == true,
            "The saved message must retain missing/corrupt frame warnings")
        let missingLens = try await PanoramaStitcher.process(files: [[missing], files], labels: ["Main", "Ultra Wide"], direction: .right, cancellation: NightWorkCancellation())
        XCTAssertGreaterThan(missingLens.dimensions.width, 700)
        XCTAssertTrue(missingLens.lensLabel?.contains("Ultra Wide") == true)
        XCTAssertTrue(missingLens.warning?.contains("other camera could not be recovered") == true)
        let fallbackAfterMissing = try await PanoramaStitcher.process(files: [files, [missing, files[0]]], labels: ["Main", "Ultra Wide"], direction: .right, cancellation: NightWorkCancellation())
        XCTAssertEqual(fallbackAfterMissing.companions.count, 1,
            "Reference fallback must search beyond a missing first frame")
        XCTAssertTrue(fallbackAfterMissing.companions[0].lensLabel?.contains("Reference") == true)
        let reversedPartial = try await PanoramaStitcher.process(files: [[files[0]], files], labels: ["Main", "Ultra Wide"], direction: .right, cancellation: NightWorkCancellation())
        XCTAssertGreaterThan(reversedPartial.companions[0].dimensions.width, 700)
        do {
            _ = try await PanoramaStitcher.process(files: [[files[0]]], labels: ["Main"], direction: .right, cancellation: NightWorkCancellation())
            XCTFail("A single frame must not be labeled a panorama")
        } catch { XCTAssertTrue(error is PanoramaFailure) }
        let cancellation = NightWorkCancellation(); cancellation.cancel()
        do {
            _ = try await PanoramaStitcher.process(files: [files], labels: ["Main"], direction: .right, cancellation: cancellation)
            XCTFail("Cancelled panorama must not render")
        } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testEditorPreservesDimensionsAndOriginalBytes() async throws {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 60, height: 80), format: format).image { context in
            UIColor(white: 0.3, alpha: 1).setFill(); context.fill(CGRect(x: 0, y: 0, width: 60, height: 80))
        }
        let source = try XCTUnwrap(image.jpegData(compressionQuality: 1)), copy = source
        var edits = PhotoAdjustments(); edits.exposure = 1
        let data = try await PhotoEditRenderer.render(source, edits: edits, preview: false, cancellation: NightWorkCancellation())
        let result = try XCTUnwrap(UIImage(data: data)?.cgImage)
        XCTAssertEqual(result.width, 60); XCTAssertEqual(result.height, 80)
        XCTAssertEqual(source, copy)
        edits.crop = 1
        let cropped = try await PhotoEditRenderer.render(source, edits: edits, preview: false, cancellation: NightWorkCancellation())
        let square = try XCTUnwrap(UIImage(data: cropped)?.cgImage)
        XCTAssertEqual(square.width, square.height); XCTAssertEqual(square.width, 60)
        edits.crop = 0; edits.turns = 1
        let rotated = try await PhotoEditRenderer.render(source, edits: edits, preview: false, cancellation: NightWorkCancellation())
        let turned = try XCTUnwrap(UIImage(data: rotated)?.cgImage)
        XCTAssertEqual(turned.width, 80); XCTAssertEqual(turned.height, 60)
    }

    func testEditorRejectsInvalidInputAndCancellation() async {
        do {
            _ = try await PhotoEditRenderer.render(Data([0, 1]), edits: PhotoAdjustments(), preview: false, cancellation: NightWorkCancellation())
            XCTFail("Invalid input must not export")
        } catch {}
        let cancelled = NightWorkCancellation(); cancelled.cancel()
        do {
            _ = try await PhotoEditRenderer.render(Data(), edits: PhotoAdjustments(), preview: true, cancellation: cancelled)
            XCTFail("Cancelled work must not render")
        } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testLongExposureLimitsAndSequentialComposite() async throws {
        XCTAssertEqual(LongExposureLimits.duration(.nan), 30)
        XCTAssertEqual(LongExposureLimits.duration(-5), 15)
        XCTAssertEqual(LongExposureLimits.duration(1000), 300)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        var files: [URL] = []
        for value in [CGFloat(0.2), CGFloat(0.8)] {
            let image = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 60), format: format).image { context in
                UIColor(white: value, alpha: 1).setFill(); context.fill(CGRect(x: 0, y: 0, width: 80, height: 60))
            }
            let file = directory.appendingPathComponent("\(files.count).jpg")
            try XCTUnwrap(image.jpegData(compressionQuality: 1)).write(to: file); files.append(file)
        }
        for style in [LongExposureStyle.motion, .trails] {
            let output = try await LongExposureRenderer.process(files, style: style, cancellation: NightWorkCancellation())
            XCTAssertEqual(output.dimensions.width, 80); XCTAssertEqual(output.dimensions.height, 60)
            let image = try XCTUnwrap(UIImage(data: output.data)?.cgImage)
            var pixel = [UInt8](repeating: 0, count: 4)
            pixel.withUnsafeMutableBytes { buffer in
                let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            let brightness = Double(pixel[0]) / 255
            if style == .trails { XCTAssertEqual(brightness, 0.8, accuracy: 0.04) }
            else { XCTAssertGreaterThan(brightness, 0.4); XCTAssertLessThan(brightness, 0.7) }

            XCTAssertTrue(output.lensLabel?.contains("2 frames") == true)
            XCTAssertTrue(FileManager.default.fileExists(atPath: files[0].path))
        }
    }

    func testSceneAdviceRejectsInvalidReadingsAndDoesNotSuggestNightInBrightLight() {
        XCTAssertNil(SceneAdvice.text(shutter: .nan, iso: 100, dual: true, night: false))
        XCTAssertNil(SceneAdvice.text(shutter: 0, iso: 100, dual: false, night: false))
        XCTAssertNil(SceneAdvice.text(shutter: 1.0 / 500, iso: 100, dual: false, night: false))
        XCTAssertNotNil(SceneAdvice.text(shutter: 1.0 / 15, iso: 100, dual: true, night: false))
        XCTAssertNotNil(SceneAdvice.text(shutter: 1.0 / 125, iso: 1600, dual: false, night: false))
    }

    func testNightComparisonPrefersDifferentLensesBeforeReferenceOriginals() {
        XCTAssertEqual(RecentComparison.secondIndex(labels: ["Main · Night 3 frames", "Main · Reference", "Ultra Wide · Night 3 frames", "Ultra Wide · Reference"]), 2)
        XCTAssertEqual(RecentComparison.secondIndex(labels: ["Main · Night 3 frames", "Main · Reference"]), 1)
        XCTAssertEqual(RecentComparison.secondIndex(labels: []), 0)
    }

    func testRepeatedPairsLeaveOnlyLatestRecentAndNoPendingCapture() async throws {
        let store = CaptureStore(root: root)
        for value in UInt8(0)..<20 {
            var pair = photo("Main", bytes: [value])
            pair.companions = [photo("Ultra Wide", bytes: [value, 1])]
            try await store.stage(pair)
            _ = try await store.finish(thumbnail: nil)
            let pending = try await store.load("pending.plist")
            XCTAssertNil(pending)
        }
        let recent = try await CaptureStore(root: root).load("recent.plist")
        XCTAssertEqual(recent?.photos.map(\.data), [Data([19]), Data([19, 1])])
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertEqual(files.filter { $0.hasSuffix(".photo") }.count, 2)
        XCTAssertEqual(files.filter { !$0.hasSuffix(".photo") }, ["recent.plist"])
    }

    func testEyeFocusCoordinatesReturnToSensorSpaceForEveryOrientation() {
        // Same off-center sensor location viewed with each supported rotation.
        let samples: [(AVCaptureVideoOrientation, CGPoint)] = [
            (.landscapeRight, CGPoint(x: 0.2, y: 0.7)),
            (.landscapeLeft, CGPoint(x: 0.8, y: 0.3)),
            (.portrait, CGPoint(x: 0.7, y: 0.8)),
            (.portraitUpsideDown, CGPoint(x: 0.3, y: 0.2))
        ]
        for (orientation, eye) in samples {
            let point = CameraOrientation.sensorPoint(x: eye.x, y: eye.y, orientation: orientation)
            XCTAssertEqual(point.x, 0.2, accuracy: 0.0001)
            XCTAssertEqual(point.y, 0.3, accuracy: 0.0001)
        }
    }

    func testInterfaceOrientationKeepsLandscapeDirectionsAndUnknownUsesPortrait() {
        XCTAssertEqual(CameraOrientation.capture(.landscapeLeft), .landscapeLeft)
        XCTAssertEqual(CameraOrientation.capture(.landscapeRight), .landscapeRight)
        XCTAssertEqual(CameraOrientation.capture(.unknown), .portrait)
    }

    func testPhotoRescueStopsBeforeDecodingWhenCancelled() async {
        let work = NightWorkCancellation(); work.cancel()
        do {
            _ = try await PhotoRescueProcessor.process(Data([1]), strength: 0.5, cancellation: work)
            XCTFail("Cancelled processing must not continue")
        } catch is CancellationError { }
        catch { XCTFail("Expected cancellation, received \(error)") }
    }
    func testLaunchDefaultsResetCameraSettingsButPreservePolicyAndOtherData() throws {
        let name = "CameraXT.launch-tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(false, forKey: CameraLaunchPreferences.policyKey)
        defaults.set(true, forKey: "camera.showsGrid")
        defaults.set(Data([1, 2]), forKey: CameraLaunchPreferences.setupKey)
        defaults.set("keep", forKey: "unrelated")
        CameraLaunchPreferences.prepare(defaults)
        XCTAssertNil(defaults.object(forKey: "camera.showsGrid"))
        XCTAssertNil(defaults.data(forKey: CameraLaunchPreferences.setupKey))
        XCTAssertEqual(defaults.object(forKey: CameraLaunchPreferences.policyKey) as? Bool, false)
        XCTAssertEqual(defaults.string(forKey: "unrelated"), "keep")
    }
    func testRememberPolicyPreservesSettings() throws {
        let name = "CameraXT.remember-tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: CameraLaunchPreferences.policyKey)
        defaults.set("Night", forKey: "camera.testStyle")
        defaults.set(0.52, forKey: "camera.dualScale")
        defaults.set(0.17, forKey: "camera.dualPositionX")
        defaults.set(0.81, forKey: "camera.dualPositionY")
        CameraLaunchPreferences.prepare(defaults)
        XCTAssertEqual(defaults.double(forKey: "camera.dualScale"), 0.52)
        XCTAssertEqual(defaults.double(forKey: "camera.dualPositionX"), 0.17)
        XCTAssertEqual(defaults.double(forKey: "camera.dualPositionY"), 0.81)
        XCTAssertEqual(defaults.string(forKey: "camera.testStyle"), "Night")
    }
    func testManualControlsRoundTripIncludesFlash() throws {
        var controls = CameraControls()
        controls.automaticExposure = false; controls.iso = 640; controls.shutterSeconds = 0.02
        controls.automaticFocus = false; controls.lensPosition = 0.7
        controls.automaticWhiteBalance = false; controls.temperature = 4200
        controls.flash = .auto
        let decoded = try JSONDecoder().decode(CameraControls.self, from: JSONEncoder().encode(controls))
        XCTAssertEqual(decoded, controls)
        XCTAssertEqual(decoded.flash, .auto)
    }
    func testNightDimensionsRespectBothMemoryAndOutputLimits() {
        let small = CMVideoDimensions(width: 4032, height: 3024)
        let large = CMVideoDimensions(width: 8064, height: 6048)
        let choice = NightCapturePolicy.photoSize([large, small], maximum: large)
        XCTAssertEqual(choice?.width, small.width)
        XCTAssertNil(NightCapturePolicy.photoSize([large], maximum: large))
        XCTAssertNil(NightCapturePolicy.photoSize([small], maximum: CMVideoDimensions(width: 1920, height: 1080)))
    }
    func testNightRejectsMotionAndInvalidMeasurements() {
        XCTAssertTrue(NightCapturePolicy.acceptsMotion(meanDifference: 0.01, changedFraction: 0.01))
        XCTAssertFalse(NightCapturePolicy.acceptsMotion(meanDifference: 0.05, changedFraction: 0))
        XCTAssertFalse(NightCapturePolicy.acceptsMotion(meanDifference: 0.01, changedFraction: 0.10))
        XCTAssertFalse(NightCapturePolicy.acceptsMotion(meanDifference: .nan, changedFraction: 0))
        XCTAssertFalse(NightCapturePolicy.acceptsMotion(meanDifference: 0, changedFraction: -.infinity))
    }
    func testCancelledNightPreservesBothLensOriginals() async throws {
        let main = CapturedPhoto(data: Data([1]), dimensions: CMVideoDimensions(width: 1, height: 1), lensLabel: "Main")
        let wide = CapturedPhoto(data: Data([2]), dimensions: CMVideoDimensions(width: 1, height: 1), lensLabel: "Ultra Wide")
        let cancellation = NightWorkCancellation(); cancellation.cancel()
        let result = await NightPhotoProcessor.process([main, wide, main, wide], cancellation: cancellation)
        let photo = try XCTUnwrap(result)
        XCTAssertEqual(photo.data, main.data)
        XCTAssertEqual(photo.companions.count, 1)
        XCTAssertEqual(photo.companions.first?.data, wide.data)
        XCTAssertTrue(photo.warning?.contains("original") == true)
    }
    @MainActor func testNightMergesMatchingFramesAndRetainsReference() async throws {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let image: UIImage = UIGraphicsImageRenderer(size: CGSize(width: 256, height: 256), format: format).image { renderer in
            for y in 0..<32 {
                for x in 0..<32 {
                    let horizontal: Int = x * 73
                    let vertical: Int = y * 131
                    let mixed: Int = x * y * 17
                    let value: Int = (horizontal + vertical + mixed) % 200 + 20
                    let shade: CGFloat = CGFloat(value) / 255.0
                    UIColor(white: shade, alpha: 1).setFill()
                    renderer.fill(CGRect(x: x * 8, y: y * 8, width: 8, height: 8))
                }
            }
        }
        let data = try XCTUnwrap(image.jpegData(compressionQuality: 0.98))
        let frame = CapturedPhoto(data: data, dimensions: CMVideoDimensions(width: 256, height: 256), lensLabel: "Main")
        let result = await NightPhotoProcessor.process([frame, frame, frame], cancellation: NightWorkCancellation())
        let photo = try XCTUnwrap(result)
        XCTAssertEqual(photo.dimensions.width, 256)
        XCTAssertEqual(photo.companions.count, 1)
        XCTAssertEqual(photo.companions.first?.data, data)
        XCTAssertTrue(photo.lensLabel?.contains("3 frames") == true)
        XCTAssertNotNil(UIImage(data: photo.data))
    }

    func testNightDecodeFailureKeepsReference() async throws {
        let frame = CapturedPhoto(data: Data([9, 8, 7]), dimensions: CMVideoDimensions(width: 1, height: 1), lensLabel: "Main")
        let result = await NightPhotoProcessor.process([frame, frame], cancellation: NightWorkCancellation())
        XCTAssertEqual(result?.data, frame.data)
        XCTAssertEqual(result?.companions.count, 0)
    }

    func testRoutineStatusDismissalPreservesWarnings() {
        XCTAssertTrue(CameraViewModel.isBriefStatus("Saved"))
        XCTAssertTrue(CameraViewModel.isBriefStatus("Saved 2 photos"))
        XCTAssertTrue(CameraViewModel.isBriefStatus("Depth capture ready"))
        XCTAssertTrue(CameraViewModel.isBriefStatus("Panorama saved."))
        XCTAssertTrue(CameraViewModel.isBriefStatus("Both panoramas saved."))
        XCTAssertFalse(CameraViewModel.isBriefStatus("Both panoramas saved. Main: coverage may be incomplete."))
        XCTAssertFalse(CameraViewModel.isBriefStatus("One panorama saved; the other camera kept as a photo."))
        XCTAssertFalse(CameraViewModel.isBriefStatus("Saved to Photos, but local history could not be updated."))
        XCTAssertFalse(CameraViewModel.isBriefStatus("Only Main photo saved. The other camera did not capture a photo."))
        XCTAssertFalse(CameraViewModel.isBriefStatus("Not saved to Photos. A recovery copy is on this iPhone."))
        XCTAssertFalse(CameraViewModel.isBriefStatus("Saving to Photos…"))
    }

    func testZoomRestorationClampsToChangedFormatLimits() {
        XCTAssertEqual(ZoomLimits.clamp(8, minimum: 1, maximum: 4), 4)
        XCTAssertEqual(ZoomLimits.clamp(0.5, minimum: 1, maximum: 4), 1)
        XCTAssertEqual(ZoomLimits.clamp(2.3, minimum: 1, maximum: 4), 2.3)
    }
    func testZoomRejectsInvalidValuesAndRanges() {
        XCTAssertNil(ZoomLimits.clamp(.nan, minimum: 1, maximum: 4))
        XCTAssertNil(ZoomLimits.clamp(.infinity, minimum: 1, maximum: 4))
        XCTAssertNil(ZoomLimits.clamp(2, minimum: 4, maximum: 1))
        XCTAssertNil(ZoomLimits.clamp(2, minimum: 0, maximum: 4))
    }
    func testSelfieZoomUsesTheCurrentCameraRange() {
        let front = CameraLens(id: "front", name: "Front", isFront: true)
        var zoom = CameraZoom(deviceID: "front", value: 1, minimum: 1, maximum: 2)
        XCTAssertEqual(ZoomShortcuts.front(front, range: zoom).map(\.value), [1, 2])
        zoom.maximum = 1.8
        XCTAssertEqual(ZoomShortcuts.front(front, range: zoom).map(\.value), [1])
        zoom.deviceID = "rear"
        XCTAssertTrue(ZoomShortcuts.front(front, range: zoom).isEmpty)
    }

    func testVideoQualityShortcutKeepsFrameRate() {
        let quality = VideoQuality(width: 3840, fps: 120)
        XCTAssertEqual(quality.compactLabel, "4K 120")
        XCTAssertEqual(quality.label, "4K · 120 fps")
    }

    func testZoomShortcutsMatchCapabilitySets() {
        let ultra = CameraLens(id: "u", name: "Ultra Wide", isFront: false, zoomFactor: 0.5, maximumZoom: 16)
        let miniMain = CameraLens(id: "m", name: "Wide", isFront: false, zoomFactor: 1, maximumZoom: 16)
        XCTAssertEqual(ZoomShortcuts.make([ultra, miniMain]).map(\.value), [0.5, 1])
        let proMain = CameraLens(id: "m", name: "Wide", isFront: false, zoomFactor: 1, maximumZoom: 16, secondaryZooms: [2])
        let tele = CameraLens(id: "t", name: "Telephoto", isFront: false, zoomFactor: 5, maximumZoom: 16)
        XCTAssertEqual(ZoomShortcuts.make([tele, proMain, ultra]).map(\.value), [0.5, 1, 2, 5])
        let tele4 = CameraLens(id: "t", name: "Telephoto", isFront: false, zoomFactor: 4, maximumZoom: 16, secondaryZooms: [2])
        XCTAssertEqual(ZoomShortcuts.make([ultra, proMain, tele4]).map(\.value), [0.5, 1, 2, 4, 8])
        let tele3 = CameraLens(id: "t", name: "Telephoto", isFront: false, zoomFactor: 3, maximumZoom: 16)
        XCTAssertEqual(ZoomShortcuts.make([ultra, proMain, tele3]).map(\.value), [0.5, 1, 2, 3])
    }
    func testZoomShortcutsPreferPhysicalLensAndRejectInvalidStops() {
        let main = CameraLens(id: "m", name: "Wide", isFront: false, zoomFactor: 1, maximumZoom: 4, secondaryZooms: [2, 2, .nan, 8])
        let tele = CameraLens(id: "t", name: "Telephoto", isFront: false, zoomFactor: 2, maximumZoom: 4)
        let choices = ZoomShortcuts.make([main, tele])
        XCTAssertEqual(choices.map(\.value), [1, 2])
        XCTAssertEqual(choices.last?.lens.id, "t")
    }
    func testZoomOrderIsIndependentOfDiscoveryOrderAndOverflow() {
        let wide = CameraLens(id: "main", name: "Wide", isFront: false, zoomFactor: 1,
                              maximumZoom: 4, secondaryZooms: [1.995, 2.005, 3])
        let tele = CameraLens(id: "tele", name: "Telephoto", isFront: false, zoomFactor: 2,
                              maximumZoom: .greatestFiniteMagnitude, secondaryZooms: [.greatestFiniteMagnitude])
        for lenses in [[wide, tele], [tele, wide]] {
            let stops = ZoomShortcuts.make(lenses)
            XCTAssertEqual(stops.map(\.value), [1, 2, 3])
            XCTAssertEqual(stops.map(\.lens.id), ["main", "tele", "main"])
        }
    }

    @MainActor
    func testDualMeteringResetLeavesSingleCameraSettingsAlone() async throws {
        let model = CameraViewModel(store: CaptureStore(root: root))
        for _ in 0..<200 where model.restoring { try await Task.sleep(nanoseconds: 10_000_000) }
        var snapshot = CameraSnapshot()
        snapshot.dualEnabled = true
        snapshot.flashAvailable = true
        model.engine.onChange?(snapshot)
        for _ in 0..<200 where !model.camera.dualEnabled { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(model.camera.dualEnabled)
        XCTAssertFalse(model.canUseFlash)
        model.exposureBias = 1
        model.controls.automaticFocus = false
        model.setDualBrightness(-1, index: 0)
        model.setDualBrightness(0.5, index: 1)
        XCTAssertEqual(model.dualBrightness, [-1, 0.5])
        model.timerSeconds = 10
        model.setNightEnabled(true)
        model.setNightEnabled(false)
        XCTAssertEqual(model.timerSeconds, 10)
        XCTAssertEqual(model.dualBrightness, [-1, 0.5])
        model.resetFocusAndMetering()
        XCTAssertEqual(model.dualBrightness, [0, 0])
        XCTAssertEqual(model.exposureBias, 1)
        XCTAssertFalse(model.controls.automaticFocus)
    }

    @MainActor
    func testFlashShortcutTracksAvailabilityAndBurst() async throws {
        let model = CameraViewModel(store: CaptureStore(root: root))
        for _ in 0..<200 where model.restoring { try await Task.sleep(nanoseconds: 10_000_000) }
        var meter = CameraSnapshot()
        meter.flashAvailable = true
        model.engine.onMeter?(meter)
        for _ in 0..<200 where !model.canUseFlash { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(model.canUseFlash)
        model.burstEnabled = true
        XCTAssertFalse(model.canUseFlash)
        model.burstEnabled = false
        XCTAssertTrue(model.canUseFlash)
        meter.flashAvailable = false
        model.engine.onMeter?(meter)
        for _ in 0..<200 where model.canUseFlash { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(model.canUseFlash)
    }

    @MainActor
    func testFailedEditorImportKeepsPreviousEditsAndUndo() async throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        let editor = PhotoEditorModel()
        await editor.load([try XCTUnwrap(image.pngData())])
        editor.edits.exposure = 1
        await editor.load([Data([1, 2, 3])])
        XCTAssertTrue(editor.loaded)
        XCTAssertNotNil(editor.original)
        XCTAssertNotNil(editor.message)
        XCTAssertEqual(editor.edits.exposure, 1)
        editor.undo()
        XCTAssertEqual(editor.edits, PhotoAdjustments())
        editor.suspend()
    }

    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
        root = nil
    }
    private func photo(_ label: String = "Main", bytes: [UInt8] = [1, 2, 3]) -> CapturedPhoto {
        CapturedPhoto(data: Data(bytes), dimensions: CMVideoDimensions(width: 4032, height: 3024), lensLabel: label)
    }
    @MainActor
    func testDualSaveConfirmationOnlyAfterSuccessfulRetry() async throws {
        struct TestSaver: PhotoSaving {
            var fail: Bool
            func save(_ photo: CapturedPhoto) async throws {
                if fail { throw PhotoLibrarySaver.SaveError.denied }
            }
            func saveVideo(_ url: URL) async throws { throw PhotoLibrarySaver.SaveError.denied }
        }
        let store = CaptureStore(root: root)
        var pair = photo()
        pair.companions = [photo("Ultra Wide")]
        pair.isDualPair = true
        try await store.stage(pair)
        for fail in [true, false] {
            let model = CameraViewModel(saver: TestSaver(fail: fail), store: store)
            for _ in 0..<200 {
                if !model.restoring { break }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTAssertEqual(model.pendingPhoto?.isDualPair, true)
            XCTAssertNotEqual(model.message, PhotoSaveStatus.dualSuccess)
            await model.retrySave(confirmPossibleDuplicate: true)
            XCTAssertEqual(model.message == PhotoSaveStatus.dualSuccess, !fail)
            XCTAssertEqual(model.pendingPhoto != nil, fail)
        }
    }

    func testPairedCaptureSurvivesStoreRecreation() async throws {
        var first = photo()
        first.companions = [photo("Ultra Wide", bytes: [4, 5, 6])]
        first.warning = "Keep both frames"
        try await CaptureStore(root: root).stage(first)
        let restored = try await CaptureStore(root: root).load("pending.plist")
        XCTAssertEqual(restored?.photos.map(\.data), [Data([1, 2, 3]), Data([4, 5, 6])])
        XCTAssertEqual(restored?.photos.map(\.label), ["Main", "Ultra Wide"])
        XCTAssertEqual(restored?.captured?.companions.first?.dimensions.width, 4032)
        XCTAssertEqual(restored?.warning, first.warning)
        XCTAssertEqual(restored?.saved, false)
    }
    func testFinishMovesCaptureToRecentWithoutPendingRetry() async throws {
        let store = CaptureStore(root: root)
        try await store.stage(photo())
        let finished = try await store.finish(thumbnail: Data([7]))
        let pending = try await store.load("pending.plist")
        let recent = try await CaptureStore(root: root).load("recent.plist")
        XCTAssertNil(pending)
        XCTAssertEqual(finished?.saved, true)
        XCTAssertEqual(recent?.thumbnail, Data([7]))
        XCTAssertEqual(recent?.photos.first?.data, Data([1, 2, 3]))
    }
    func testRecentCacheFailureRetainsSavedMarker() async throws {
        let store = CaptureStore(root: root)
        try await store.stage(photo())
        try FileManager.default.createDirectory(at: root.appendingPathComponent("recent.plist"), withIntermediateDirectories: false)
        do { _ = try await store.finish(thumbnail: nil); XCTFail("Expected cache write failure") }
        catch { }
        let pending = try await CaptureStore(root: root).load("pending.plist")
        XCTAssertEqual(pending?.saved, true)
        XCTAssertEqual(pending?.photos.first?.data, Data([1, 2, 3]))
    }
    func testEmptyMediaCannotReplaceProtectedPhoto() async throws {
        let store = CaptureStore(root: root)
        try await store.stage(photo())
        var pair = photo("Pair")
        pair.companions = [photo("Missing", bytes: [])]
        for invalid in [pair, photo(bytes: [])] {
            do { try await store.stage(invalid); XCTFail("Accepted empty photo") } catch { }
        }
        let empty = root.appendingPathComponent("empty.mov")
        try Data().write(to: empty)
        for invalid in [empty, root!] {
            do { _ = try await store.stageVideo(invalid); XCTFail("Accepted empty or invalid movie") } catch { }
        }
        let pending = try await store.load("pending.plist")
        XCTAssertEqual(pending?.photos.first?.data, Data([1, 2, 3]))
    }

    func testShortenedCompanionCannotBeRestoredAsACompletePair() async throws {
        let store = CaptureStore(root: root)
        var pair = photo()
        pair.companions = [photo("Ultra Wide", bytes: [4, 5, 6])]
        try await store.stage(pair)
        let record = try await store.load("pending.plist", includingPhotos: false)
        let name = try XCTUnwrap(record?.photos.last?.fileName)
        let file = root.appendingPathComponent(name)
        try Data([4]).write(to: file)
        do { _ = try await store.load("pending.plist"); XCTFail("Accepted partial pair") } catch { }
        try Data([4, 5, 6]).write(to: file)
        let repaired = try await store.load("pending.plist")
        XCTAssertEqual(repaired?.captured?.companions.first?.data, Data([4, 5, 6]))
        XCTAssertEqual(repaired?.captureID, record?.captureID)
    }

    func testShortenedMovieCannotReplaceItsOwnExpectedSizeOnRetry() async throws {
        let store = CaptureStore(root: root)
        let source = root.appendingPathComponent("source.mov")
        try Data([1, 2, 3]).write(to: source)
        let movie = try await store.stageVideo(source)
        try Data([1]).write(to: movie)
        do { _ = try await store.videoURL(); XCTFail("Restored a partial movie") } catch { }
        do { _ = try await store.stageVideo(movie); XCTFail("Re-staged a partial movie") } catch { }
        let record = try await store.load("pending.plist", includingPhotos: false)
        XCTAssertEqual(record?.videoByteCount, 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: movie.path))
    }

    func testUnreadableJournalAndTruncatedPhotoRemainForRecovery() async throws {
        let store = CaptureStore(root: root)
        let journal = root.appendingPathComponent("pending.plist")
        let empty = CaptureStore.Record(photos: [])
        try PropertyListEncoder().encode(empty).write(to: journal)
        do { _ = try await store.load("pending.plist"); XCTFail("Accepted empty journal") } catch { }
        XCTAssertTrue(FileManager.default.fileExists(atPath: journal.path))
        try await store.stage(photo())
        let record = try await store.load("pending.plist", includingPhotos: false)
        let file = try XCTUnwrap(record?.photos.first?.fileName)
        try Data().write(to: root.appendingPathComponent(file))
        do { _ = try await store.load("pending.plist"); XCTFail("Accepted truncated photo") } catch { }
        XCTAssertTrue(FileManager.default.fileExists(atPath: journal.path))
    }

    @MainActor
    func testTruncatedMovieRequiresRecoveryBeforeDuplicateConfirmation() async throws {
        let store = CaptureStore(root: root)
        let source = root.appendingPathComponent("source.mov")
        try Data([1, 2]).write(to: source)
        let file = try await store.stageVideo(source)
        try await store.beginSave()
        try Data().write(to: file)
        let model = CameraViewModel(store: store)
        for _ in 0..<200 where model.restoring { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(model.canUseRecovery)
        XCTAssertFalse(model.saveNeedsConfirmation)
        XCTAssertNil(model.pendingVideo)
        try Data([3, 4]).write(to: file)
        await model.retrySave()
        XCTAssertEqual(model.pendingVideo, file)
        XCTAssertTrue(model.saveNeedsConfirmation)
    }

    func testCorruptRecoveryIsNotSilentlyDiscarded() async throws {
        let file = root.appendingPathComponent("pending.plist")
        let invalid = Data("invalid capture journal".utf8)
        try invalid.write(to: file)
        do { _ = try await CaptureStore(root: root).load("pending.plist"); XCTFail("Expected decoding failure") }
        catch { }
        XCTAssertEqual(try Data(contentsOf: file), invalid)
    }
    func testReleasePrivacyManifestAndPromptsArePackaged() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), options: [], format: nil)
        let manifest = try XCTUnwrap(plist as? [String: Any])
        let entries = try XCTUnwrap(manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        for (category, reason) in [("SystemBootTime", "35F9.1"), ("DiskSpace", "E174.1"), ("UserDefaults", "CA92.1")] {
            let entry = try XCTUnwrap(entries.first { $0["NSPrivacyAccessedAPIType"] as? String == "NSPrivacyAccessedAPICategory" + category })
            let reasons = try XCTUnwrap(entry["NSPrivacyAccessedAPITypeReasons"] as? [String])
            XCTAssertTrue(reasons.contains(reason))
        }
        for key in ["NSCameraUsageDescription", "NSPhotoLibraryAddUsageDescription"] {
            let description = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: key) as? String)
            XCTAssertTrue(description.localizedCaseInsensitiveContains("photo"))
            XCTAssertTrue(description.localizedCaseInsensitiveContains("video"))
        }
        XCTAssertNil(Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryUsageDescription"))
    }

    func testOfflinePolicyIncludesPublicContactAndLocalControls() throws {
        for address in [PixdaSupport.feedback, PixdaSupport.policy] {
            let url = try XCTUnwrap(URL(string: address))
            XCTAssertEqual(url.scheme, "https")
            XCTAssertEqual(url.host, "irvineapps.wordpress.com")
        }
        let policy = PixdaSupport.sections.map { $0.body }.joined(separator: " ")
        XCTAssertTrue(policy.contains(PixdaSupport.email))
        XCTAssertTrue(policy.contains("Clear recent capture"))
        XCTAssertTrue(policy.contains("unsaved"))
    }

    func testClearRecentProtectsPendingVideoAndReceiptAcrossRelaunch() async throws {
        let store = CaptureStore(root: root)
        var pair = photo()
        pair.companions = [photo("Ultra Wide", bytes: [4, 5])]
        try await store.stage(pair)
        _ = try await store.finish(thumbnail: Data([6]))
        let movie = root.appendingPathComponent("test.mov")
        let data = Data([7, 8, 9])
        try data.write(to: movie)
        _ = try await store.stageVideo(movie)
        try await store.beginSave()
        try await store.clearRecent()
        let relaunched = CaptureStore(root: root)
        let pending = try await relaunched.load("pending.plist")
        let recent = try await relaunched.load("recent.plist")
        let copy = try await relaunched.videoURL()
        XCTAssertTrue(pending?.saveAttempted == true)
        XCTAssertFalse(pending?.saved ?? true)
        XCTAssertEqual(try Data(contentsOf: copy), data)
        XCTAssertNil(recent)
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertFalse(files.contains { $0.hasSuffix(".photo") })
    }

    func testClearRecentRefusesToGuessWhenRecoveryIsUnreadable() async throws {
        let store = CaptureStore(root: root)
        try await store.stage(photo())
        _ = try await store.finish(thumbnail: Data([6]))
        let journal = root.appendingPathComponent("pending.plist")
        let damaged = Data("incomplete".utf8)
        try damaged.write(to: journal)
        do {
            try await store.clearRecent()
            XCTFail("A failed cleanup must not report success")
        } catch {
            XCTAssertEqual(try Data(contentsOf: journal), damaged)
            let recent = try await store.load("recent.plist")
            XCTAssertEqual(recent?.photos.first?.data, Data([1, 2, 3]))
        }
    }

    @MainActor func testBrowsingBlocksCaptureAndRecentRemovalUntilDismissed() async throws {
        let store = CaptureStore(root: root)
        try await store.stage(photo())
        _ = try await store.finish(thumbnail: nil)
        let model = CameraViewModel(store: store)
        for _ in 0..<200 {
            if !model.restoring { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(model.lastSavedPhotoCount, 1)
        model.setBrowsingPhotos(true)
        XCTAssertFalse(model.canConfigure)
        XCTAssertFalse(model.canShutter)
        let clearedDuringReview = await model.clearRecent()
        XCTAssertFalse(clearedDuringReview)
        XCTAssertNotNil(model.recent)
        model.setBrowsingPhotos(false)
        let cleared = await model.clearRecent()
        XCTAssertTrue(cleared)
        XCTAssertNil(model.recent)
        XCTAssertNil(model.lastSavedThumbnail)
        XCTAssertEqual(model.lastSavedPhotoCount, 0)
        let recent = try await store.load("recent.plist")
        XCTAssertNil(recent)
    }

    func testClearingRecentKeepsUnsavedCapture() async throws {
        let store = CaptureStore(root: root)
        try await store.stage(photo())
        _ = try await store.finish(thumbnail: nil)
        try await store.stage(photo("Next", bytes: [9]))
        try await store.clearRecent()
        let recent = try await store.load("recent.plist")
        let pending = try await store.load("pending.plist")
        XCTAssertNil(recent)
        XCTAssertEqual(pending?.photos.first?.data, Data([9]))
    }
    func testVideoCopySurvivesSourceRemovalAndCanBeRetried() async throws {
        let source = root.appendingPathComponent("original.mov")
        let data = Data([10, 20, 30])
        try data.write(to: source)
        let store = CaptureStore(root: root)
        let protected = try await store.stageVideo(source)
        try FileManager.default.removeItem(at: source)
        XCTAssertEqual(try Data(contentsOf: protected), data)
        try await store.beginSave()
        let originalRecord = try await store.load("pending.plist")
        let retried = try await store.stageVideo(protected)
        XCTAssertEqual(retried, protected)
        let restored = try await CaptureStore(root: root).load("pending.plist")
        XCTAssertEqual(restored?.isVideo, true)
        XCTAssertEqual(restored?.captureID, originalRecord?.captureID)
        XCTAssertEqual(restored?.saveAttempted, true)
        let movie = try await store.videoURL()
        XCTAssertEqual(movie, protected)
        _ = try await store.finish(thumbnail: Data([7]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: protected.path))
    }

    func testReplacingPendingMovieKeepsOnlyCurrentMovieAndLeavesUnrelatedVideos() async throws {
        let store = CaptureStore(root: root)
        let source = root.appendingPathComponent("source.mov")
        try Data([1]).write(to: source)
        let oldMovie = try await store.stageVideo(source)
        let replacement = root.appendingPathComponent("replacement.mov")
        try Data([2]).write(to: replacement)
        let newMovie = try await store.stageVideo(replacement)
        XCTAssertNotEqual(oldMovie, newMovie)
        XCTAssertEqual(try Data(contentsOf: newMovie), Data([2]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldMovie.path))
        try await store.discard()
        XCTAssertFalse(FileManager.default.fileExists(atPath: newMovie.path))
        XCTAssertEqual(try Data(contentsOf: source), Data([1]))
        XCTAssertEqual(try Data(contentsOf: replacement), Data([2]))
    }

    func testLegacyPendingMovieRemainsRecoverable() async throws {
        let url = root.appendingPathComponent("pending.mov")
        try Data([1, 2]).write(to: url)
        let record = CaptureStore.Record(photos: [], videoName: "pending.mov")
        try PropertyListEncoder().encode(record).write(to: root.appendingPathComponent("pending.plist"))
        let store = CaptureStore(root: root)
        let recovered = try await store.videoURL()
        XCTAssertEqual(recovered, url)
        try await store.discard()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testFineZoomKeepsNeighboringPresetAvailable() {
        let lens = CameraLens(id: "wide", name: "Wide", isFront: false, zoomFactor: 1)
        let preset = ZoomShortcut(lens: lens, multiplier: 2)
        XCTAssertTrue(preset.matches(1.9999))
        XCTAssertFalse(preset.matches(1.8))
        XCTAssertFalse(preset.matches(.nan))
    }
    func testMissingVideoDoesNotReplacePhotoRecovery() async throws {
        let store = CaptureStore(root: root)
        try await store.stage(photo())
        do { _ = try await store.stageVideo(root.appendingPathComponent("missing.mov")); XCTFail("Expected missing file") }
        catch { }
        let pending = try await store.load("pending.plist")
        XCTAssertEqual(pending?.photos.first?.data, Data([1, 2, 3]))
    }
    func testPreviewDecoderBoundsPixelsAndPreservesOrientation() async throws {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 800, height: 400), format: format).image { context in
            UIColor.red.setFill(); context.fill(CGRect(x: 0, y: 0, width: 800, height: 400))
        }
        let rotated = UIImage(cgImage: try XCTUnwrap(image.cgImage), scale: 1, orientation: .right)
        let data = try XCTUnwrap(rotated.jpegData(compressionQuality: 0.9))
        let decoded = await CapturePreviewDecoder.image(data, maxSize: 200)
        let preview = try XCTUnwrap(decoded)
        XCTAssertLessThanOrEqual(max(preview.size.width, preview.size.height), 200)
        XCTAssertGreaterThan(preview.size.height, preview.size.width)
        let invalid = await CapturePreviewDecoder.image(Data([0]), maxSize: 200)
        XCTAssertNil(invalid)
    }
    func testDualCaptureRejectsOversizedOnlyFormats() {
        let huge = CMVideoDimensions(width: 8064, height: 6048)
        XCTAssertNil(DualCaptureLimits.photoSize(in: [huge]))
        XCTAssertFalse(DualCaptureLimits.accepts(huge, supported: [huge]))
    }
    func testDualCaptureRequiresExactSupportedDimensions() {
        let small = CMVideoDimensions(width: 1920, height: 1080)
        let native = CMVideoDimensions(width: 4032, height: 3024)
        let huge = CMVideoDimensions(width: 8064, height: 6048)
        XCTAssertEqual(DualCaptureLimits.photoSize(in: [huge, small, native])?.width, 4032)
        XCTAssertTrue(DualCaptureLimits.accepts(native, supported: [small, native]))
        XCTAssertFalse(DualCaptureLimits.accepts(native, supported: [small]))
        XCTAssertNil(DualCaptureLimits.photoSize(in: [CMVideoDimensions(width: 0, height: 3024)]))
    }
    func testFocusMarkerStaysWithinLetterboxedPhoto() {
        let photo = CGRect(x: 0, y: 120, width: 390, height: 520)
        for point in [CGPoint(x: 1, y: 121), CGPoint(x: 389, y: 121),
                      CGPoint(x: 1, y: 639), CGPoint(x: 389, y: 639)] {
            guard let marker = PreviewGeometry.focusRect(at: point, in: photo) else {
                XCTFail("Visible photo corners must accept focus"); continue
            }
            XCTAssertTrue(photo.contains(marker))
            XCTAssertEqual(marker.width, 64)
        }
        XCTAssertNil(PreviewGeometry.focusRect(at: CGPoint(x: 100, y: 20), in: photo))
        XCTAssertNil(PreviewGeometry.focusRect(at: .zero, in: .zero))
        XCTAssertNil(PreviewGeometry.focusRect(at: CGPoint(x: CGFloat.nan, y: 200), in: photo))
        let inset = CGRect(x: 30, y: 40, width: 40, height: 50)
        XCTAssertEqual(PreviewGeometry.focusRect(at: CGPoint(x: 35, y: 45), in: inset), inset)
    }

    func testPreviewRejectsInvalidTransitionGeometry() {
        XCTAssertFalse(PreviewGeometry.isValid(.null))
        XCTAssertFalse(PreviewGeometry.isValid(.infinite))
        XCTAssertFalse(PreviewGeometry.isValid(.zero))
        XCTAssertFalse(PreviewGeometry.isValid(CGRect(x: CGFloat.nan, y: 0, width: 100, height: 100)))
        XCTAssertFalse(PreviewGeometry.isValid(CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 100)))
        XCTAssertTrue(PreviewGeometry.isValid(CGRect(x: 0, y: 20, width: 390, height: 520)))
    }

    func testDetailAllowsSupported48MPButRejectsLargerAndUnsupportedSizes() {
        let native = CMVideoDimensions(width: 8064, height: 6048)
        let tooLarge = CMVideoDimensions(width: 10000, height: 10000)
        XCTAssertTrue(DualCaptureLimits.accepts(native, supported: [native], mode: .detail))
        XCTAssertFalse(DualCaptureLimits.accepts(native, supported: [], mode: .detail))
        XCTAssertNil(DualCaptureLimits.photoSize(in: [tooLarge], mode: .detail))
        XCTAssertNil(DualCaptureLimits.photoSize(in: [native], mode: .fast))
    }
    func testDetailStartsOnlyMainAndSchedulesUltraAfterMainFinishes() {
        XCTAssertEqual(DualShotMode.detail.initialCaptureIndices, [0])
        XCTAssertEqual(DualShotMode.detail.nextCaptureIndex(after: 0), 1)
        XCTAssertNil(DualShotMode.detail.nextCaptureIndex(after: 1))
        XCTAssertEqual(DualShotMode.fast.initialCaptureIndices, [0, 1])
        XCTAssertNil(DualShotMode.fast.nextCaptureIndex(after: 0))
        XCTAssertNil(DualShotMode.fast.nextCaptureIndex(after: 1))
    }

    func testFocusWaitRestartsAfterLensMovesAgain() {
        var window = FocusSettlingWindow(startedAt: 0)
        XCTAssertEqual(window.update(adjusting: false, now: 0), .wait)
        XCTAssertEqual(window.update(adjusting: true, now: 0.08), .wait)
        XCTAssertEqual(window.update(adjusting: false, now: 0.12), .wait)
        XCTAssertEqual(window.update(adjusting: false, now: 0.18), .wait)
        XCTAssertEqual(window.update(adjusting: false, now: 0.23), .ready)
    }
    func testFocusHuntingHasBoundedWait() {
        var window = FocusSettlingWindow(startedAt: 5)
        XCTAssertEqual(window.update(adjusting: true, now: 5.9), .wait)
        XCTAssertEqual(window.update(adjusting: true, now: 6), .timedOut)
    }

    func testLocalPhotoDetailsSurviveRecoveryAndLegacyFilesStillDecode() async throws {
        var original = photo()
        original.details = CaptureDetails(iso: 125, exposureSeconds: 0.008, timestamp: 10.5)
        try await CaptureStore(root: root).stage(original)
        let restored = try await CaptureStore(root: root).load("pending.plist")
        XCTAssertEqual(restored?.captured?.details, original.details)
        let encoded = try PropertyListEncoder().encode(CaptureStore.Photo(original, index: 0))
        var legacy = try XCTUnwrap(PropertyListSerialization.propertyList(from: encoded, format: nil) as? [String: Any])
        legacy.removeValue(forKey: "details")
        let data = try PropertyListSerialization.data(fromPropertyList: legacy, format: .binary, options: 0)
        let decoded = try PropertyListDecoder().decode(CaptureStore.Photo.self, from: data)
        XCTAssertNil(decoded.details)
        XCTAssertEqual(decoded.data, original.data)
    }
    func testPairTimingUsesCaptureTimestampsAndHandlesMissingData() {
        let first = CaptureDetails(iso: nil, exposureSeconds: nil, timestamp: 10)
        let second = CaptureDetails(iso: nil, exposureSeconds: nil, timestamp: 10.25)
        XCTAssertEqual(CaptureDetails.gap(first, second), 0.25)
        XCTAssertEqual(CaptureDetails.gap(second, first), 0.25)
        XCTAssertNil(CaptureDetails.gap(first, nil))
    }

}
