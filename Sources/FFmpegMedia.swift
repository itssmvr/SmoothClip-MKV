import AVFoundation
import ffmpegkit

enum FFmpegMedia {
    private struct AudioStream {
        let index: Int
        let codec: String
    }

    private static let copyableAudioCodecs: Set<String> = [
        "aac", "ac3", "eac3", "mp3", "alac"
    ]

    /// Creates a video-only MP4 for AVFoundation when the selected source is MKV.
    /// Audio stays in the untouched source file and is muxed back after interpolation.
    static func prepareVideoForConversion(_ source: URL) async throws -> URL {
        guard source.pathExtension.lowercased() == "mkv" else { return source }

        let remuxed = temporaryMP4()
        let remuxArguments = [
            "-hide_banner", "-y",
            "-i", source.path,
            "-map", "0:V:0",
            "-map", "0:a:0?",
            "-sn", "-dn",
            "-c:v", "copy",
            "-c:a", "aac",
            "-b:a", "192k",
            "-fps_mode", "passthrough",
            "-movflags", "+faststart",
            remuxed.path
        ]

        let remuxSession = await runFFmpeg(remuxArguments)
        if succeeded(remuxSession), await canDecodeFirstVideoFrame(remuxed) {
            return remuxed
        }
        try? FileManager.default.removeItem(at: remuxed)

        // Fallback only when the original video codec cannot be decoded by AVFoundation.
        let transcoded = temporaryMP4()
        let transcodeArguments = [
            "-hide_banner", "-y",
            "-i", source.path,
            "-map", "0:V:0",
            "-map", "0:a:0?",
            "-sn", "-dn",
            "-c:v", "h264_videotoolbox",
            "-b:v", "20M",
            "-pix_fmt", "yuv420p",
            "-c:a", "aac",
            "-b:a", "192k",
            "-fps_mode", "passthrough",
            "-movflags", "+faststart",
            transcoded.path
        ]

        let transcodeSession = await runFFmpeg(transcodeArguments)
        guard succeeded(transcodeSession), await canDecodeFirstVideoFrame(transcoded) else {
            let details = failureDetails(transcodeSession)
            try? FileManager.default.removeItem(at: transcoded)
            throw Failure(details.isEmpty
                ? "This MKV video codec could not be prepared for iPhone conversion."
                : details)
        }
        return transcoded
    }

    /// Muxes the interpolated video with every original audio track.
    /// AAC, AC-3, E-AC-3, MP3 and ALAC are stream-copied. Other codecs,
    /// including DTS and TrueHD, are encoded to AAC one track at a time.
    static func muxAudio(
        video: URL,
        source: URL,
        trimStart: Double,
        duration: Double,
        includeAudio: Bool
    ) async throws -> URL {
        let streams = includeAudio ? try await audioStreams(in: source) : []
        let output = temporaryMP4()

        var arguments = ["-hide_banner", "-y"]
        if !streams.isEmpty {
            if trimStart > 0.001 {
                arguments += ["-ss", seconds(trimStart)]
            }
            arguments += ["-i", source.path]
        }

        let videoInputIndex = streams.isEmpty ? 0 : 1
        arguments += [
            "-i", video.path,
            "-map", "\(videoInputIndex):v:0",
            "-c:v", "copy",
            "-tag:v", "hvc1"
        ]

        for (outputIndex, stream) in streams.enumerated() {
            arguments += ["-map", "0:\(stream.index)"]
            if copyableAudioCodecs.contains(stream.codec) {
                arguments += ["-c:a:\(outputIndex)", "copy"]
            } else {
                arguments += [
                    "-c:a:\(outputIndex)", "aac",
                    "-b:a:\(outputIndex)", "256k"
                ]
            }
        }

        let metadataInput = streams.isEmpty ? videoInputIndex : 0
        arguments += [
            "-map_metadata", "\(metadataInput)",
            "-map_chapters", streams.isEmpty ? "-1" : "0",
            "-max_muxing_queue_size", "2048",
            "-avoid_negative_ts", "make_zero",
            "-t", seconds(duration),
            "-movflags", "+faststart",
            output.path
        ]

        let session = await runFFmpeg(arguments)
        guard succeeded(session) else {
            let details = failureDetails(session)
            try? FileManager.default.removeItem(at: output)
            throw Failure(details.isEmpty ? "Could not create the final MP4 file." : details)
        }

        do {
            let finalStreams = try await audioStreams(in: output)
            guard finalStreams.count == streams.count else {
                throw Failure("Audio verification failed: one or more audio tracks are missing.")
            }
            for (index, original) in streams.enumerated() {
                let expected = copyableAudioCodecs.contains(original.codec) ? original.codec : "aac"
                guard finalStreams[index].codec == expected else {
                    throw Failure("Audio verification failed for track \(index + 1).")
                }
            }
            guard await canDecodeFirstVideoFrame(output) else {
                throw Failure("The exported MP4 video could not be decoded.")
            }
            return output
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    private static func audioStreams(in url: URL) async throws -> [AudioStream] {
        let arguments = [
            "-hide_banner", "-v", "error",
            "-show_streams", "-of", "json",
            url.path
        ]
        let session = await runFFprobe(arguments)
        guard session?.getReturnCode()?.isValueSuccess() == true,
              let raw = session?.getOutput(),
              let data = raw.data(using: .utf8),
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            let details = session?.getOutput() ?? ""
            throw Failure(details.isEmpty ? "Could not inspect the source audio tracks." : details)
        }

        let allStreams = root["streams"] as? [[String: Any]] ?? []
        return allStreams.compactMap { stream in
            guard stream["codec_type"] as? String == "audio",
                  let index = stream["index"] as? Int,
                  let codec = stream["codec_name"] as? String
            else { return nil }
            return AudioStream(index: index, codec: codec.lowercased())
        }
    }

    private static func runFFmpeg(_ arguments: [String]) async -> FFmpegSession? {
        let command = commandLine(arguments)
        return await withCheckedContinuation { continuation in
            FFmpegKit.executeAsync(command, withCompleteCallback: { session in
                continuation.resume(returning: session)
            })
        }
    }

    private static func runFFprobe(_ arguments: [String]) async -> FFprobeSession? {
        let command = commandLine(arguments)
        return await withCheckedContinuation { continuation in
            FFprobeKit.executeAsync(command, withCompleteCallback: { session in
                continuation.resume(returning: session)
            })
        }
    }

    private static func commandLine(_ arguments: [String]) -> String {
        arguments.map { argument in
            "\"" + argument
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }.joined(separator: " ")
    }

    private static func succeeded(_ session: FFmpegSession?) -> Bool {
        session?.getReturnCode()?.isValueSuccess() == true
    }

    private static func failureDetails(_ session: FFmpegSession?) -> String {
        [
            session?.getFailStackTrace(),
            session?.getOutput()
        ]
        .compactMap { $0 }
        .filter { !$0.isEmpty }
        .joined(separator: "\n")
    }

    private static func canDecodeFirstVideoFrame(_ url: URL) async -> Bool {
        do {
            let asset = AVURLAsset(url: url)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                return false
            }
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(
                track: track,
                outputSettings: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                ]
            )
            guard reader.canAdd(output) else { return false }
            reader.add(output)
            guard reader.startReading() else { return false }
            let sample = output.copyNextSampleBuffer()
            let readable = sample != nil && reader.status != .failed
            reader.cancelReading()
            return readable
        } catch {
            return false
        }
    }

    private static func temporaryMP4() -> URL {
        URL.temporaryDirectory
            .appending(path: UUID().uuidString)
            .appendingPathExtension("mp4")
    }

    private static func seconds(_ value: Double) -> String {
        String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), max(0, value))
    }
}
