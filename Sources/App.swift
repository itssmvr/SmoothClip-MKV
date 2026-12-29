import SwiftUI
import PhotosUI
import AVKit
import Photos
import UniformTypeIdentifiers

@main struct SmoothClipApp: App {
    var body: some Scene {
        WindowGroup {
            TabView {
                ContentView().tabItem { Label("Home", systemImage: "house.fill") }
                LiveView().tabItem { Label("Player", systemImage: "play.rectangle.fill") }
                SettingsView().tabItem { Label("Settings", systemImage: "gearshape.fill") }
            }.tint(.indigo)
        }
    }
}

struct SettingsView: View {
    @AppStorage("cool") private var cool = true
    var body: some View {
        NavigationStack {
            Form {
                Section(footer: Text("Adds short breaks to reduce heat. Conversion takes longer.")) {
                    Toggle("Cool mode", isOn: $cool)
                }
            }.navigationTitle("Settings")
        }
    }
}

struct Movie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { SentTransferredFile($0.url) } importing: { file in
            let copy = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mov")
            try FileManager.default.copyItem(at: file.file, to: copy)
            return Movie(url: copy)
        }
    }
}

struct ContentView: View {
    @State private var item: PhotosPickerItem?
    @State private var input: URL?
    @State private var audioSource: URL?
    @State private var output: URL?
    @State private var player = AVPlayer()
    @State private var fps = 60
    @State private var slow = 1
    @State private var length = 0.0
    @State private var from = 0.0
    @State private var to = 0.0
    @State private var usedFrom = 0.0
    @State private var usedSlow = 1
    @State private var smooth = false
    @State private var progress = 0.0
    @State private var began = Date()
    @State private var task: Task<Void, Never>?
    @State private var hot = false
    @State private var message = ""
    @State private var maxSide = 1080
    @State private var high = false
    @State private var sourceFPS = 0.0
    @State private var size = CGSize.zero
    @State private var files = false
    @AppStorage("cool") private var cool = true
    var busy: Bool { task != nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("SmoothClip").font(.largeTitle.bold())
                Text("Turn choppy clips into fluid motion").foregroundStyle(.secondary)
                if input != nil {
                    VideoPlayer(player: player).frame(height: 380)
                        .clipShape(RoundedRectangle(cornerRadius: 24))
                    if output != nil {
                        Picker("Compare", selection: $smooth) {
                            Text("Before").tag(false); Text("After").tag(true)
                        }.pickerStyle(.segmented)
                    }
                } else {
                    Image(systemName: "video").font(.system(size: 48)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 320)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 24))
                }
                PhotosPicker(selection: $item, matching: .videos) {
                    Text(input == nil ? "Choose a video" : "Change video").bold().frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).disabled(busy)
                Button("Choose from Files") { files = true }.frame(maxWidth: .infinity).disabled(busy)
                if input != nil { editor }
                Text(message).foregroundStyle(.secondary)
            }.padding()
        }
        .controlSize(.large)
        .onChange(of: item) { load() }
        .onChange(of: smooth) { compare() }
        .fileImporter(isPresented: $files, allowedContentTypes: [.movie]) { result in
            guard case .success(let url) = result else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let copy = URL.temporaryDirectory.appending(path: UUID().uuidString + "." + url.pathExtension)
            do { try FileManager.default.copyItem(at: url, to: copy); open(copy) }
            catch { message = error.localizedDescription }
        }
    }

    @ViewBuilder var editor: some View {
        let seconds = max(0, to - from)
        let outSeconds = seconds * Double(slow)
        let short = min(size.width, size.height)
        let scale = short > 0 ? min(1, Double(maxSide) / short) : 1
        card {
            row("", "Before", "After")
            row("Frame rate", "\(Int(sourceFPS.rounded())) fps", "\(fps) fps")
            row("Duration", String(format: "%.1fs", length), String(format: "%.1fs", outSeconds))
            row("Frames", "\(Int(length * sourceFPS))", "\(Int(outSeconds * Double(fps)))")
            row("Resolution", "\(Int(size.width))×\(Int(size.height))", "\(Int(size.width * scale))×\(Int(size.height * scale))")
        }
        card {
            chips("Mode", [("Smooth", 1), ("Slow 2x", 2), ("Slow 4x", 4)], $slow)
            chips("Frame rate", [("60 fps", 60), ("120 fps", 120)], $fps)
            chips("Max resolution", [("480p", 480), ("720p", 720), ("1080p", 1080), ("4K", 2160)], $maxSide)
            chips("Quality", [("Standard", false), ("High", true)], $high)
            Text(String(format: "Trim: %.1fs to %.1fs", from, to))
            Slider(value: $from, in: 0...max(length, 0.1))
            Slider(value: $to, in: 0...max(length, 0.1))
        }.disabled(busy)
        if busy {
            card {
                ProgressView(value: progress)
                Text(status).monospacedDigit()
                Button("Cancel", role: .destructive) { task?.cancel() }
            }
        } else {
            Button { convert() } label: {
                Text(slow == 1 ? "Make it smooth" : "Make slow motion").bold().frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).disabled(to - from < 0.2)
            if output != nil {
                Button("Save to Photos") { save() }.frame(maxWidth: .infinity).buttonStyle(.bordered)
            }
        }
    }

    func row(_ name: String, _ before: String, _ after: String) -> some View {
        HStack {
            Text(name).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            Text(before).frame(maxWidth: .infinity)
            Text(after).foregroundStyle(.indigo).bold().frame(maxWidth: .infinity)
        }.font(.subheadline)
    }

    func chips<T: Hashable>(_ title: String, _ options: [(String, T)], _ selection: Binding<T>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            HStack {
                ForEach(options, id: \.1) { option in
                    let on = selection.wrappedValue == option.1
                    Button { selection.wrappedValue = option.1 } label: {
                        Text(option.0).font(.subheadline.bold()).frame(maxWidth: .infinity, minHeight: 44)
                            .foregroundStyle(on ? Color.white : Color.primary)
                            .background(on ? Color.indigo : Color(.systemBackground), in: RoundedRectangle(cornerRadius: 14))
                    }.buttonStyle(.plain)
                }
            }
        }
    }

    func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(spacing: 14, content: content).padding()
            .frame(maxWidth: .infinity)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 24))
    }

    var status: String {
        if hot { return "Phone is hot, waiting to cool down..." }
        let percent = "\(Int(progress * 100))%"
        guard progress > 0.03 else { return percent }
        let left = Int(Date().timeIntervalSince(began) / progress * (1 - progress))
        return "\(percent), about \(left / 60)m \(left % 60)s left"
    }

    func clean(_ url: URL?) { if let url { try? FileManager.default.removeItem(at: url) } }

    func show(_ url: URL) { player.replaceCurrentItem(with: AVPlayerItem(url: url)) }

    // Before aur After me same scene par rahein
    func compare() {
        guard let input, let output else { return }
        let now = player.currentTime().seconds
        let target = smooth ? (now - usedFrom) * Double(usedSlow) : now / Double(usedSlow) + usedFrom
        show(smooth ? output : input)
        player.seek(to: CMTime(seconds: max(0, target), preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func load() {
        guard item != nil else { return }
        Task {
            do {
                if let url = try await item?.loadTransferable(type: Movie.self)?.url { open(url) }
            } catch { message = error.localizedDescription }
        }
    }

    func open(_ url: URL) {
        Task {
            clean(input); clean(audioSource); clean(output)
            input = nil; audioSource = nil; output = nil; smooth = false; message = ""
            var preparedURL: URL?
            do {
                if url.pathExtension.lowercased() == "mkv" {
                    message = "Preparing MKV for 60 fps conversion..."
                }
                let prepared = try await FFmpegMedia.prepareVideoForConversion(url)
                preparedURL = prepared
                let asset = AVURLAsset(url: prepared)
                guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                    throw Failure("No video track found in this file.")
                }
                let (natural, turn, rate) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
                let shown = natural.applying(turn)
                size = CGSize(width: abs(shown.width), height: abs(shown.height))
                sourceFPS = Double(rate)
                length = try await asset.load(.duration).seconds
                from = 0; to = length; input = prepared; audioSource = url
                show(prepared); message = ""
            } catch {
                if let preparedURL, preparedURL != url { clean(preparedURL) }
                clean(url)
                message = error.localizedDescription
            }
        }
    }

    func convert() {
        guard let input else { return }
        player.pause(); smooth = false; show(input)
        clean(output); output = nil
        progress = 0; hot = false; message = ""; began = Date()
        UIApplication.shared.isIdleTimerDisabled = true
        let start = from, end = to, speed = slow, rate = fps
        let side = maxSide, best = high, breaks = cool
        let originalAudio = audioSource ?? input
        task = Task {
            do {
                let result = try await Resumable.run(input, audioSource: originalAudio, fps: rate, slow: speed, maxSide: side, high: best, cool: breaks, trim: start...end,
                    progress: { value in Task { @MainActor in progress = value } },
                    hot: { value in Task { @MainActor in hot = value } })
                usedFrom = start; usedSlow = speed
                output = result; smooth = true; message = "Done!"
            } catch {
                message = Task.isCancelled ? "Cancelled" : "Error: \(error.localizedDescription)"
            }
            task = nil
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    func save() {
        guard let output else { return }
        PHPhotoLibrary.shared().performChanges {
            _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: output)
        } completionHandler: { ok, error in
            Task { @MainActor in message = ok ? "Saved" : (error?.localizedDescription ?? "Could not save") }
        }
    }
}
