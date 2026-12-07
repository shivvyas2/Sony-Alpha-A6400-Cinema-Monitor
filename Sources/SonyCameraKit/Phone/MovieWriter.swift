import Foundation
import AVFoundation
import CoreVideo

/// One finished clip from this device's camera.
public struct MovieClip: Sendable, Equatable, Identifiable {
    public let url: URL
    public let seconds: Double
    public let takenAt: Date
    public var id: URL { url }
    public init(url: URL, seconds: Double, takenAt: Date) { self.url = url; self.seconds = seconds; self.takenAt = takenAt }
}

/// A resolution and frame rate this device's camera can record at, as the controls name it.
public struct PhoneMovieQuality: Sendable, Equatable, Hashable {
    /// Lines on the short side: 1080 or 2160.
    public let lines: Int
    public let fps: Int
    public init(lines: Int, fps: Int) { self.lines = lines; self.fps = fps }

    public var label: String { (lines >= 2160 ? "4K" : "\(lines)p") + " · \(fps)" }
    public static let standard = PhoneMovieQuality(lines: 1080, fps: 30)
    /// Best first.
    public static let all = [PhoneMovieQuality(lines: 2160, fps: 30), PhoneMovieQuality(lines: 2160, fps: 24),
                             PhoneMovieQuality(lines: 1080, fps: 30), PhoneMovieQuality(lines: 1080, fps: 24)]
    public init?(label: String) {
        guard let q = Self.all.first(where: { $0.label == label }) else { return nil }
        self = q
    }
}

public struct MovieWriterError: Error, LocalizedError, Sendable {
    public let message: String
    public var errorDescription: String? { message }
}

/// Writes camera frames and microphone sound into one .mov as they arrive.
/// Not thread-safe: every call must come from the same queue.
final class MovieWriter {
    let url: URL
    private let writer: AVAssetWriter
    private var video: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var audio: AVAssetWriterInput?
    private let compression: [String: Any]?
    private let audioSettings: [String: Any]?
    private let started = Date()
    private var first: CMTime?
    private var last: CMTime?
    /// Frames the encoder had no room for.
    private(set) var dropped = 0

    /// `compression`: the encoder's own properties for this camera, when it suggests any.
    /// `audioSettings`: nil records a silent clip.
    init(url: URL, compression: [String: Any]? = nil, audioSettings: [String: Any]? = nil) throws {
        self.url = url
        self.compression = compression
        self.audioSettings = audioSettings
        try? FileManager.default.removeItem(at: url)
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.shouldOptimizeForNetworkUse = false
    }

    var seconds: Double {
        guard let first, let last else { return 0 }
        return max(0, (last - first).seconds)
    }

    /// The clip takes its size from the first frame, so it is whatever shape the camera is giving.
    private func begin(_ buffer: CVPixelBuffer, at time: CMTime) -> Bool {
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        var props = compression ?? [AVVideoAverageBitRateKey: Int(Double(w * h) * 3.5)]
        props[AVVideoExpectedSourceFrameRateKey] = props[AVVideoExpectedSourceFrameRateKey] ?? 30
        func settings(_ codec: AVVideoCodecType, _ p: [String: Any]) -> [String: Any] {
            [AVVideoCodecKey: codec, AVVideoWidthKey: w, AVVideoHeightKey: h, AVVideoCompressionPropertiesKey: p,
             AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                         AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                         AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]]
        }
        var chosen = settings(.hevc, props)
        if !writer.canApply(outputSettings: chosen, forMediaType: .video) {
            chosen = settings(.h264, [AVVideoAverageBitRateKey: Int(Double(w * h) * 5)])
        }
        guard writer.canApply(outputSettings: chosen, forMediaType: .video) else { return false }
        let v = AVAssetWriterInput(mediaType: .video, outputSettings: chosen)
        v.expectsMediaDataInRealTime = true
        guard writer.canAdd(v) else { return false }
        writer.add(v)
        video = v
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: v, sourcePixelBufferAttributes: nil)
        if let audioSettings, writer.canApply(outputSettings: audioSettings, forMediaType: .audio) {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            a.expectsMediaDataInRealTime = true
            if writer.canAdd(a) { writer.add(a); audio = a }
        }
        guard writer.startWriting() else { return false }
        writer.startSession(atSourceTime: time)
        first = time
        return true
    }

    func append(video buffer: CVPixelBuffer, at time: CMTime) {
        guard time.isValid else { return }
        if first == nil, writer.status == .unknown { guard begin(buffer, at: time) else { return } }
        guard writer.status == .writing, let video, let adaptor else { return }
        if let last, time <= last { return }
        guard video.isReadyForMoreMediaData else { dropped += 1; return }
        if adaptor.append(buffer, withPresentationTime: time) { last = time }
    }

    /// Sound that arrives before the first picture is left out, so the clip starts on a frame.
    func append(audio sample: CMSampleBuffer) {
        guard let first, writer.status == .writing, let audio, audio.isReadyForMoreMediaData else { return }
        guard CMSampleBufferGetPresentationTimeStamp(sample) >= first else { return }
        audio.append(sample)
    }

    /// Closes the file. A recording that never got a frame leaves nothing behind.
    func finish(_ done: @escaping @Sendable (Result<MovieClip, Error>) -> Void) {
        let url = url, started = started
        guard first != nil, last != nil, writer.status == .writing else {
            let reason = writer.error?.localizedDescription ?? "No picture reached the recorder."
            if writer.status == .writing { writer.cancelWriting() }
            try? FileManager.default.removeItem(at: url)
            done(.failure(MovieWriterError(message: reason)))
            return
        }
        let length = seconds
        video?.markAsFinished()
        audio?.markAsFinished()
        let writer = UncheckedWriter(writer)
        writer.value.finishWriting {
            if writer.value.status == .completed { done(.success(MovieClip(url: url, seconds: length, takenAt: started))) }
            else {
                try? FileManager.default.removeItem(at: url)
                done(.failure(MovieWriterError(message: writer.value.error?.localizedDescription ?? "The clip could not be closed.")))
            }
        }
    }

    private struct UncheckedWriter: @unchecked Sendable { let value: AVAssetWriter; init(_ v: AVAssetWriter) { value = v } }
}
