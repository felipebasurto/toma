import AVFoundation
import Testing
@testable import Toma

struct LiveFileTests {
    @Test func stillTailLastsUntilStop() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: path) }
        let writer = try LiveFile(url: path, codec: .h264, quality: 0.65, width: 320, height: 180, audio: [])
        var buffer: CVPixelBuffer?
        try #require(CVPixelBufferCreate(nil, 320, 180, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess)
        let pixels = try #require(buffer)
        let description = try CMVideoFormatDescription(imageBuffer: pixels)
        let start = CMTime(value: 57000, timescale: 60)
        writer.startSession(at: start)
        for i in 0..<3 {
            let time = start + CMTime(value: Int64(i), timescale: 60)
            let timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
            let sample = try CMSampleBuffer(imageBuffer: pixels, formatDescription: description, sampleTiming: timing)
            try #require(writer.appendVideo(sample))
        }
        await withCheckedContinuation { done in
            writer.finish(at: start + CMTime(value: 4, timescale: 1)) { done.resume() }
        }
        try #require(writer.succeeded)
        let asset = AVURLAsset(url: path)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try #require(tracks.first)
        let duration = try await asset.load(.duration)
        #expect(abs(duration.seconds - 4) < 0.02)
        // A container can report four seconds even when the last frame ends much earlier.
        let reader = try AVAssetReader(asset: asset)
        let samples = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(samples)
        try #require(reader.startReading())
        var lastPTS = 0.0
        while let sample = samples.copyNextSampleBuffer() { lastPTS = max(lastPTS, sample.presentationTimeStamp.seconds) }
        #expect(lastPTS > 3.95)
    }
}
