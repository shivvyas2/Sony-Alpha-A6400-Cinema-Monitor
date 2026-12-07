#if !os(macOS)
import SwiftUI
import Photos
import SonyCameraKit

/// Puts every captured JPEG into the Photos library, byte for byte, with add-only permission: the app never reads the library.
@MainActor
@Observable
public final class PhotoSaver {
    public enum Status: Equatable { case saving, saved, denied, failed(String) }
    public private(set) var status: [CapturedImage.ID: Status] = [:]
    /// Remembered across launches; on unless turned off in Settings.
    public var autoSave: Bool = UserDefaults.standard.object(forKey: "savePhotos") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoSave, forKey: "savePhotos") }
    }
    public init() {}

    /// Call whenever the session's shots change; each file is saved once.
    /// `skipping`: files from earlier sessions, which were dealt with when they were taken.
    public func sync(_ shots: [CapturedShot], skipping earlier: Set<CapturedImage.ID> = []) {
        guard autoSave else { return }
        for shot in shots {
            guard let image = shot.jpeg, !image.isPreview, status[image.id] == nil, !earlier.contains(image.id) else { continue }
            save(image, raw: shot.raw.flatMap { $0.url.pathExtension.lowercased() == "dng" ? $0.url : nil })
        }
    }

    /// `raw`: a DNG taken with the picture, kept in the same Photos item (shown there as RAW + JPEG).
    public func save(_ image: CapturedImage, raw: URL? = nil) {
        status[image.id] = .saving
        Task {
            let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard access == .authorized || access == .limited else { status[image.id] = .denied; return }
            do {
                try await Self.add(image, raw: raw)
                status[image.id] = .saved
            } catch {
                status[image.id] = .failed(error.localizedDescription)
            }
        }
    }

    /// Moves a finished clip into the Photos library and says, in words for the screen, where it went.
    /// A clip that cannot go there stays in the app's folder, which the Files app shows.
    public func save(clip: MovieClip) async -> String {
        let length = String(format: "%d:%02d", Int(clip.seconds) / 60, Int(clip.seconds) % 60)
        let kept = "Clip \(length) kept in Files, under CinemaHUD"
        guard autoSave else { return kept + "." }
        let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard access == .authorized || access == .limited else { return kept + ". Photos access is off." }
        do {
            try await Self.add(clip)
            return "Clip \(length) saved to Photos."
        } catch {
            return kept + ". Photos would not take it."
        }
    }

    private nonisolated static func add(_ clip: MovieClip) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = clip.url.lastPathComponent
            options.shouldMoveFile = true          // a clip is large: one copy, in the library
            let request = PHAssetCreationRequest.forAsset()
            request.creationDate = clip.takenAt
            request.addResource(with: .video, fileURL: clip.url, options: options)
        }
    }

    /// Photos runs the change block on its own queue, so it must not inherit the main actor.
    private nonisolated static func add(_ image: CapturedImage, raw: URL?) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = image.filename
            let request = PHAssetCreationRequest.forAsset()
            request.creationDate = image.takenAt
            request.addResource(with: .photo, fileURL: image.url, options: options)
            if let raw {
                let rawOptions = PHAssetResourceCreationOptions()
                rawOptions.originalFilename = raw.lastPathComponent
                request.addResource(with: .alternatePhoto, fileURL: raw, options: rawOptions)
            }
        }
    }
}

/// "In Photos" mark for the review header; tap to save or retry.
struct PhotoSaveMark: View {
    @Environment(PhotoSaver.self) private var saver
    @Environment(\.openURL) private var openURL
    let image: CapturedImage

    var body: some View {
        switch saver.status[image.id] {
        case .saving: ProgressView().controlSize(.mini)
        case .saved: label("IN PHOTOS", "checkmark", Theme.ok)
        case .denied:
            Button { if let u = URL(string: UIApplication.openSettingsURLString) { openURL(u) } } label: { label("ALLOW PHOTOS", "exclamationmark.triangle", Theme.warn) }.buttonStyle(.plain)
        case .failed:
            Button { saver.save(image) } label: { label("RETRY SAVE", "arrow.clockwise", Theme.warn) }.buttonStyle(.plain)
        case nil:
            Button { saver.save(image) } label: { label("SAVE", "square.and.arrow.down", Theme.text) }.buttonStyle(.plain)
        }
    }

    private func label(_ text: String, _ icon: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 10, weight: .bold))
            Text(text).font(.system(size: 10, weight: .bold)).tracking(0.6)
        }
        .foregroundStyle(color).frame(height: 32).contentShape(Rectangle())
    }
}
#endif
