import XCTest
import AVFoundation
import CoreImage
@testable import SonyCameraKit

final class PhoneVideoTests: XCTestCase {
    // MARK: Model

    func testAPhoneCameraOffersVideoAndOnlyRecordsInIt() {
        var m = PhoneCameraModel(limits: .demo)
        var s = m.cameraState(battery: nil)
        XCTAssertEqual(s.shootModeCandidates, ["still", "movie"])
        XCTAssertTrue(s.supports("setShootMode"))
        XCTAssertFalse(s.supports("startMovieRec"), "the record button stays off in photo")
        m.setShootMode("movie")
        s = m.cameraState(battery: nil)
        XCTAssertEqual(s.shootMode, "movie")
        XCTAssertTrue(s.supports("startMovieRec") && s.supports("stopMovieRec") && s.supports("setMovieQuality"))
        XCTAssertFalse(s.isRecording)
    }

    func testRecordingShowsAsRecordingWithItsTime() {
        var m = PhoneCameraModel(limits: .demo)
        m.setShootMode("movie"); m.recording = true; m.recordingSeconds = 7
        let s = m.cameraState(battery: nil)
        XCTAssertTrue(s.isRecording)
        XCTAssertEqual(s.recordingTimeSeconds, 7)
        m.recording = false
        XCTAssertEqual(m.cameraState(battery: nil).recordingTimeSeconds, 0)
    }

    func testNothingAboutTheClipChangesMidTake() {
        var m = PhoneCameraModel(limits: .demo)
        m.setShootMode("movie"); m.setMovieQuality("4K · 24"); m.recording = true
        m.setShootMode("still"); m.setMovieQuality("1080p · 30"); m.offer(movieQualities: [.standard])
        XCTAssertEqual(m.shootMode, "movie")
        XCTAssertEqual(m.movieQuality, "4K · 24")
        XCTAssertEqual(m.movieQualityCandidates.count, 4)
    }

    func testALensWithout4KFallsToTheSameFrameRateAt1080() {
        var m = PhoneCameraModel(limits: .demo)
        m.setMovieQuality("4K · 24")
        m.offer(movieQualities: PhoneMovieQuality.all.filter { $0.lines < 2160 })
        XCTAssertEqual(m.movieQuality, "1080p · 24")
        XCTAssertEqual(m.movieQualityCandidates, ["1080p · 30", "1080p · 24"])
        m.setMovieQuality("4K · 30")
        XCTAssertEqual(m.movieQuality, "1080p · 24", "a quality the lens does not offer is refused")
    }

    func testQualityLabelsReadBothWays() {
        for q in PhoneMovieQuality.all { XCTAssertEqual(PhoneMovieQuality(label: q.label), q) }
        XCTAssertNil(PhoneMovieQuality(label: "8K · 120"))
        XCTAssertEqual(PhoneMovieQuality.standard.label, "1080p · 30")
    }

    // MARK: Writer

    private func frame(_ w: Int, _ h: Int, shade: CGFloat) -> CVPixelBuffer {
        var b: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &b)
        CIContext().render(CIImage(color: CIColor(red: shade, green: 0.3, blue: 1 - shade)).cropped(to: CGRect(x: 0, y: 0, width: w, height: h)), to: b!)
        return b!
    }

    private func tempURL() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("chud-test-\(UUID().uuidString).mov") }

    func testFramesBecomeAPlayableClipOfTheSameShape() async throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let w = try MovieWriter(url: url)
        // Camera clocks do not start at zero.
        for i in 0 ..< 30 { w.append(video: frame(640, 360, shade: CGFloat(i) / 30), at: CMTime(value: CMTimeValue(90_000 + i * 20), timescale: 600)) }
        let clip = try await withCheckedThrowingContinuation { (c: CheckedContinuation<MovieClip, Error>) in w.finish { c.resume(with: $0) } }
        XCTAssertEqual(clip.url, url)
        XCTAssertEqual(clip.seconds, 29.0 / 30, accuracy: 0.01)
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(tracks.count, 1)
        let size = try await tracks[0].load(.naturalSize)
        XCTAssertEqual(size, CGSize(width: 640, height: 360))
        let length = try await asset.load(.duration).seconds
        XCTAssertEqual(length, 1.0, accuracy: 0.1)
        let sound = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertTrue(sound.isEmpty)
    }

    func testAVerticalClipStaysVertical() async throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let w = try MovieWriter(url: url)
        for i in 0 ..< 10 { w.append(video: frame(360, 640, shade: 0.5), at: CMTime(value: CMTimeValue(i * 20), timescale: 600)) }
        _ = try await withCheckedThrowingContinuation { (c: CheckedContinuation<MovieClip, Error>) in w.finish { c.resume(with: $0) } }
        let size = try await AVURLAsset(url: url).loadTracks(withMediaType: .video)[0].load(.naturalSize)
        XCTAssertEqual(size, CGSize(width: 360, height: 640))
    }

    func testFramesOutOfOrderAreLeftOut() async throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let w = try MovieWriter(url: url)
        w.append(video: frame(320, 240, shade: 0.2), at: CMTime(value: 100, timescale: 600))
        w.append(video: frame(320, 240, shade: 0.4), at: CMTime(value: 60, timescale: 600))
        w.append(video: frame(320, 240, shade: 0.6), at: CMTime(value: 400, timescale: 600))
        XCTAssertEqual(w.seconds, 0.5, accuracy: 0.001)
        _ = try await withCheckedThrowingContinuation { (c: CheckedContinuation<MovieClip, Error>) in w.finish { c.resume(with: $0) } }
    }

    func testARecordingWithNoPictureLeavesNoFile() async {
        let url = tempURL()
        let w = try! MovieWriter(url: url)
        let result: Result<MovieClip, Error> = await withCheckedContinuation { c in w.finish { c.resume(returning: $0) } }
        if case .success = result { XCTFail("an empty recording is not a clip") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    // MARK: The stand-in camera, end to end

    @MainActor func testRecordingWithTheStandInCameraHandsOverOneClip() async throws {
        let session = CameraSession()
        session.restoresEarlierPhotos = false
        await session.connectDemoPhone(name: "Test phone")
        await session.toggleRecording()
        XCTAssertFalse(session.state.isRecording, "recording needs video mode")
        XCTAssertNotNil(session.lastError)
        await session.setShootMode("movie")
        try await waitFor { session.state.shootMode == "movie" }
        await session.toggleRecording()
        try await waitFor { session.state.isRecording }
        await session.setShootMode("still")
        XCTAssertEqual(session.lastError?.contains("Stop recording first"), true)
        try await Task.sleep(for: .milliseconds(700))
        await session.toggleRecording()
        try await waitFor { !session.state.isRecording && session.clips.count == 1 }
        let clip = try XCTUnwrap(session.clips.first)
        defer { try? FileManager.default.removeItem(at: clip.url) }
        XCTAssertEqual(clip.url.pathExtension, "mov")
        XCTAssertGreaterThan(clip.seconds, 0.3)
        let size = try await AVURLAsset(url: clip.url).loadTracks(withMediaType: .video)[0].load(.naturalSize)
        XCTAssertEqual(size, DemoPhoneBackend.movieFrameSize)
        XCTAssertTrue(session.captures.isEmpty, "a clip is not a photo: it never enters the photo list")
        session.disconnect()
    }

    @MainActor private func waitFor(_ what: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0 ..< 200 { if what() { return }; try await Task.sleep(for: .milliseconds(25)) }
        XCTFail("timed out", file: file, line: line)
    }
}
