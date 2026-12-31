import SwiftUI
import PhotosUI

enum PixdaSupport {
    static let email = "irvineapps@mail.com"
    static let feedback = "https://irvineapps.wordpress.com/feedback/"
    static let policy = "https://irvineapps.wordpress.com/privacy-policy/"

    // Keep the website copy in Release in sync when changing these sections.
    static let sections: [(title: String, body: String)] = [
        ("Your camera", "Pixda by Irvine Dynamics works without an account. Pixda processes photos and videos on your iPhone. It does not send your captures to us, track you across apps or use advertising or analytics services."),
        ("Permissions", "The camera provides the live view, photos and video. The microphone records video sound. Motion guides panorama sweeps and the optional horizon level. Pixda asks to add captures to Photos. When you browse, the system picker shares only your selected photo with Pixda. It is held temporarily for viewing. If the photo is in iCloud, Apple may download it to your phone."),
        ("Faces and depth", "Focus and Best Shot can use face and eye information on your device to adjust focus or suggest a frame. Pixda discards these measurements after processing. It does not identify people, store face templates or send these measurements to us. When you enable Depth, depth information may be embedded in a photo and travel with copies you share."),
        ("Your photos and videos", "Saved media stays in Photos until you remove it there. Your iCloud Photos settings may sync it to other devices. Pixda separately keeps the latest saved capture on your iPhone for review, including photo files and capture details or a video thumbnail. Deleting a photo in Photos does not delete this copy. A new successful capture normally replaces it. To remove it, open Pixda Settings, then Storage, then Clear recent capture."),
        ("Unfinished saves", "Pixda can keep unsaved media and panorama frames locally so you can retry after an interruption. Save or discard the pending capture to clear recovery data. Clearing the recent capture does not discard pending work. Deleting Pixda removes its local data, including unsaved work. We cannot recover that data remotely."),
        ("Diagnostics", "Pixda keeps up to 120 recent camera events on your device, including times, camera modes, performance, memory, temperature status and error codes. Reports include the app and iOS versions. They contain no photos, audio or location. Older events are replaced automatically. In Help & contact, you can clear the history or choose to share a report with a recipient. No report is sent automatically."),
        ("Your choices", "Change camera, microphone, motion and Photos access in iPhone Settings. Turning off access may limit the corresponding feature. Pixda stores your preferences locally. Turn off Remember controls in Pixda Settings to reset camera preferences on next launch."),
        ("Contact and deletion", "If you contact Irvine Dynamics, we and our email or website providers process the details you send to respond and investigate. Support correspondence is kept for up to 12 months after our last contact unless the law requires longer. Email \(email) with privacy questions or to request earlier deletion. Our website policy covers the external website.")
    ]
}

struct PixdaPrivacyView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(PixdaSupport.sections.indices, id: \.self) { index in
                    let section = PixdaSupport.sections[index]
                    VStack(alignment: .leading, spacing: 6) {
                        Text(section.title).font(.headline).accessibilityAddTraits(.isHeader)
                        Text(section.body).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                }
                SupportContact()
                if let url = URL(string: PixdaSupport.policy) {
                    Link("Irvine Apps privacy policy", destination: url).frame(minHeight: 44)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }
    }
}

private struct SupportContact: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let url = URL(string: "mailto:" + PixdaSupport.email + "?subject=Pixda") {
                Link(destination: url) {
                    Label("Email Irvine Apps", systemImage: "envelope").frame(minHeight: 44)
                }
            }
            Text(verbatim: PixdaSupport.email).textSelection(.enabled).font(.callout)
            if let url = URL(string: PixdaSupport.feedback) {
                Link("Visit Irvine Apps support", destination: url).frame(minHeight: 44)
            }
        }
    }
}

struct PixdaHelpSheet: View {
    @ObservedObject var model: CameraViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            PixdaSupportView(accessModel: model)
                .navigationTitle("Help & contact").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }.tint(CameraAppearance.selection).preferredColorScheme(.dark)
    }
}

struct PixdaSupportView: View {
    var accessModel: CameraViewModel? = nil
    @State private var report: String?
    @State private var confirmClear = false
    @State private var clearing = false
    @State private var status: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let accessModel {
                    NavigationLink {
                        PixdaPrivacyView().navigationTitle("Privacy policy").navigationBarTitleDisplayMode(.inline)
                    } label: {
                        Label("Privacy policy", systemImage: "hand.raised").frame(minHeight: 44)
                    }
                    RecentCaptureSettings(model: accessModel)
                    Divider()
                }
                heading("Get help")
                Text("Include your iPhone model, iOS version and what happened. Leave out private photos and sensitive information.")
                SupportContact()
                Divider()
                heading("Two views with one tap")
                Text("In rear Photo mode, tap the overlapping frames beside Video to switch to Dual. Tap the single frame to go back. One press saves a Main and an Ultra Wide view. Fast takes them close together. Detail takes them in sequence. Dual appears only on iPhones that can use both cameras together.")
                Text("In Floating layout, drag the small view to move it or drop it near a corner to snap into place. Pinch or drag the resize handle to change its size. Double-tap the preview or use the swap arrows to switch views. Remember controls keeps your layout for next time.")
                heading("Framing and video")
                Text("Tap Zoom or the selected zoom number to open the dial. Drag left to zoom in or right to zoom out. In Dual, the dial adjusts the selected camera.")
                Text("In Quick controls, turn on Level to show a guide that turns green when level. It hides when you aim straight up or down. Dim idle controls softens the buttons after five seconds. Tap to bring them back to full brightness.")
                Text("In Video, flip cameras before recording. The time estimate shows how much footage fits at the selected quality, allowing space for other files. Actual recording time varies with the scene and available storage.")
                heading("Saving to Photos")
                Text("If a save fails, allow Pixda to add to Photos in iPhone Settings, check free storage and tap Retry save. If you’re unsure whether it saved, check Photos before retrying. Keep Pixda installed until you’ve saved your work.")
                Divider()
                heading("Diagnostic history")
                Text("Recent camera events stay on this iPhone. Share a report only if you choose. It includes device performance and error codes, without images or sound.")
                if let report {
                    ShareLink(item: report) {
                        Label("Share diagnostic report", systemImage: "square.and.arrow.up").frame(minHeight: 44)
                    }
                }
                Button("Clear diagnostic history", role: .destructive) { confirmClear = true }
                    .frame(minHeight: 44).disabled(clearing)
                if let status { Text(status).font(.footnote).accessibilityAddTraits(.updatesFrequently) }
            }
            .font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }
        .task {
            let initial = await CameraDiagnostics.shared.report()
            if !clearing && status == nil { report = initial }
        }
        .confirmationDialog("Clear diagnostic history?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear history", role: .destructive) {
                clearing = true
                report = nil
                Task {
                    let cleared = await CameraDiagnostics.shared.clear()
                    report = await CameraDiagnostics.shared.report()
                    status = cleared ? "History cleared. New events will appear as you use the camera." : "Couldn’t clear history. Please try again."
                    clearing = false
                }
            }
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.headline).accessibilityAddTraits(.isHeader)
    }
}

struct RecentCaptureSettings: View {
    @ObservedObject var model: CameraViewModel
    @State private var confirmClear = false
    @State private var result: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button("Clear recent capture", role: .destructive) { confirmClear = true }
                .frame(minHeight: 48).disabled(!model.canConfigure)
            Text("Pixda keeps the latest photo files or video thumbnail for review, even if you delete the original in Photos. Clearing removes only Pixda’s review copy.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let result {
                Text(result ? "Recent capture cleared." : "Couldn’t remove all local files. Please try again.")
                    .font(.footnote).accessibilityAddTraits(.updatesFrequently)
            }
        }.padding(.bottom, 12)
        .confirmationDialog("Clear recent capture from Pixda?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear recent capture", role: .destructive) {
                result = nil
                Task { result = await model.clearRecent() }
            }
        } message: {
            Text("Your Photos library and unsaved captures will stay intact.")
        }
    }
}

struct DualCameraTip: View {
    @Binding var dismissed: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "rectangle.on.rectangle")
                .foregroundStyle(CameraAppearance.selection).accessibilityHidden(true)
            Text("Tap the overlapping frames for Dual. One press saves both views.")
                .accessibilityLabel("Choose Dual camera. One press saves two views.")
                .font(.footnote.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            Button { dismissed = true } label: {
                Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("Dismiss Dual tip")
        }
        .buttonStyle(.plain)
        .padding(.leading, 14).padding(.vertical, 4)
        .background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: 18))
        .frame(maxWidth: 340).padding(.horizontal, 12)
    }
}

/// The system picker grants access only to the selected picture. It is never added to the recent cache.
struct LibraryReview: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selection: PhotosPickerItem?
    @State private var photo: Data?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Group {
                if let photo {
                    ZoomableCapture(data: photo, label: "Selected photo")
                } else if failed {
                    ContentUnavailableView("Couldn’t load photo", systemImage: "photo",
                        description: Text("Check your connection if the photo is stored in iCloud, or choose another photo."))
                } else if selection != nil {
                    ProgressView("Loading photo…")
                } else {
                    PhotosPicker("Choose a photo", selection: $selection, matching: .images)
                        .photosPickerStyle(.inline)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Photos").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if selection != nil || failed {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Browse") { selection = nil; photo = nil; failed = false }
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .task(id: selection) {
            guard let item = selection else { return }
            do {
                let data = try await item.loadTransferable(type: Data.self)
                guard !Task.isCancelled, item == selection else { return }
                if let data, !data.isEmpty { photo = data } else { failed = true }
            } catch {
                if !Task.isCancelled && item == selection { failed = true }
            }
        }
        .preferredColorScheme(.dark).tint(CameraAppearance.selection)
    }
}
