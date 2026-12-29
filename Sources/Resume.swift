import AVFoundation
import UIKit

// Video ko chhote tukdon me convert karta hai, taki call/minimize ke baad wahi se jaari rahe
@MainActor enum Resumable {
    static func run(_ url: URL, audioSource: URL, fps: Int, slow: Int, maxSide: Int, high: Bool, cool: Bool, trim: ClosedRange<Double>,
                    progress: @escaping (Double) -> Void, hot: @escaping (Bool) -> Void) async throws -> URL {
        var parts: [URL] = []
        defer { parts.forEach { try? FileManager.default.removeItem(at: $0) } }
        let total = trim.upperBound - trim.lowerBound
        var from = trim.lowerBound
        while from < trim.upperBound - 0.01 {
            var to = min(from + 5, trim.upperBound)
            if trim.upperBound - to < 0.5 { to = trim.upperBound }
            var tries = 0
            while true {
                while UIApplication.shared.applicationState == .background {
                    try await Task.sleep(for: .seconds(1))
                }
                do {
                    let done = from - trim.lowerBound, size = to - from
                    let part = try await Converter.run(url, fps: fps, slow: slow, maxSide: maxSide, high: high,
                        cool: cool, trim: from...to, progress: { progress((done + $0 * size) / total) }, hot: hot)
                    parts.append(part)
                    break
                } catch {
                    try Task.checkCancellation()
                    // Background me fail hona ginti me nahi aata
                    if UIApplication.shared.applicationState == .active { tries += 1 }
                    if tries >= 3 { throw error }
                    try await Task.sleep(for: .seconds(2))
                }
            }
            from = to
        }
        while UIApplication.shared.applicationState == .background { try await Task.sleep(for: .seconds(1)) }
        return try await join(parts, audioSource: audioSource, slow: slow, trim: trim)
    }

    static func join(_ parts: [URL], audioSource: URL, slow: Int, trim: ClosedRange<Double>) async throws -> URL {
        let mix = AVMutableComposition()
        guard let video = mix.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw Failure("Could not join video") }
        var cursor = CMTime.zero
        for part in parts {
            let asset = AVURLAsset(url: part)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Failure("Could not join video") }
            let (range, turn) = try await track.load(.timeRange, .preferredTransform)
            try video.insertTimeRange(range, of: track, at: cursor)
            video.preferredTransform = turn
            cursor = cursor + range.duration
        }

        let silent = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mp4")
        do {
            guard let export = AVAssetExportSession(asset: mix, presetName: AVAssetExportPresetPassthrough)
            else { throw Failure("Could not join video") }
            try await export.export(to: silent, as: .mp4)
            let final = try await FFmpegMedia.muxAudio(
                video: silent,
                source: audioSource,
                trimStart: trim.lowerBound,
                duration: cursor.seconds,
                includeAudio: slow == 1
            )
            try? FileManager.default.removeItem(at: silent)
            return final
        } catch {
            try? FileManager.default.removeItem(at: silent)
            throw error
        }
    }
}
