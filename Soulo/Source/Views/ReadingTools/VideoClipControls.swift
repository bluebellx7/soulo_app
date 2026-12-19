import SwiftUI
import PhotosUI
import ImageIO

struct VideoClipMenu: View {
    @ObservedObject var visibility: VideoControlsVisibility
    let select: (VideoClip.Recording) -> Void
    @State private var shown = false

    var body: some View {
        Button { shown.toggle() } label: {
            Image(systemName: "record.circle").font(.system(size: 20))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("GIF / " + VideoClip.Format.livePhoto.name)
        .accessibilityIdentifier("media.fullscreen.record")
        .videoMenuPopover(isPresented: $shown) {
            VideoClipChoices { recording in
                shown = false
                select(recording)
            }
        }
        .onCompatibleChange(of: shown) { _, value in visibility.interaction(value) }
    }
}

private struct VideoClipChoices: View {
    @AppStorage("video.gifDurationSeconds") private var gifSeconds = VideoClip.Recording.defaultGIFSeconds
    let select: (VideoClip.Recording) -> Void

    var body: some View {
        let gif = VideoClip.Recording.gif(seconds: gifSeconds)
        VStack(spacing: 4) {
            HStack(spacing: 12) {
                recordButton(gif)
                Stepper("GIF", value: Binding(get: { gif.seconds }, set: { gifSeconds = $0 }),
                        in: VideoClip.Recording.gifSecondsRange)
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityValue(durationText(gif))
                    .accessibilityIdentifier("media.record.gif.duration")
            }
            Divider()
            recordButton(.livePhoto)
        }
        .padding(.horizontal, 16).padding(.vertical, 8).buttonStyle(.plain).frame(width: 270)
    }

    private func durationText(_ recording: VideoClip.Recording) -> String {
        Duration.seconds(recording.seconds).formatted(.units(allowed: [.seconds], width: .abbreviated)
            .locale(LanguageManager.shared.locale))
    }

    private func recordButton(_ recording: VideoClip.Recording) -> some View {
        let gif = recording.format == .gif
        return Button { select(recording) } label: {
            HStack {
                FullscreenVideoMenuLabel(title: recording.format.name, symbol: gif ? "photo.stack" : "livephoto")
                Text(durationText(recording)).monospacedDigit().foregroundStyle(.secondary).fixedSize()
            }
            .contentShape(Rectangle())
        }
        .accessibilityLabel(recording.format.name)
        .accessibilityValue(durationText(recording))
        .accessibilityIdentifier(gif ? "media.record.gif" : "media.record.live")
    }
}

struct VideoRecordingIndicator: View {
    let recording: VideoClip.Recording
    let start: Date?
    let cancel: () -> Void

    var body: some View {
        Button(action: cancel) {
            HStack(spacing: 10) {
                TimelineView(.periodic(from: .now, by: 0.1)) { tick in
                    let elapsed = start.map { tick.date.timeIntervalSince($0) } ?? 0
                    let progress = min(1, max(0, elapsed / Double(recording.seconds)))
                    ZStack {
                        Circle().stroke(.white.opacity(0.25), lineWidth: 2)
                        Circle().trim(from: 0, to: progress).stroke(.red, lineWidth: 2).rotationEffect(.degrees(-90))
                        Circle().fill(.red).padding(5)
                    }.frame(width: 22, height: 22)
                    Text(recording.format.name + "  " + String(format: "%.1f", (1 - progress) * Double(recording.seconds)))
                        .font(.subheadline.monospacedDigit())
                }
                Image(systemName: "xmark")
            }
            .padding(.horizontal, 16).frame(minHeight: 44)
            .background(.black.opacity(0.72), in: Capsule())
        }
        .foregroundStyle(.white).accessibilityLabel(ToolText.text("cancel"))
        .accessibilityIdentifier("media.record.cancel")
    }
}

enum VideoCapturePreview {
    case frame(UIImage)
    case clip(VideoClip)

    var isClip: Bool {
        if case .clip = self { return true }
        return false
    }

    func save() async throws {
        switch self {
        case .frame(let image): try await WebPageCaptureService.saveToPhotoLibrary(image)
        case .clip(let clip): try await clip.save()
        }
    }
}

/// Decode only the next frame at the size saved to Photos, even for long clips.
actor VideoGIFPreview {
    private let source: CGImageSource
    let count: Int

    init(url: URL) async throws {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              CGImageSourceGetCount(source) > 0 else { throw ReadingToolError.unsupported }
        self.source = source
        count = CGImageSourceGetCount(source)
    }

    func frame(at index: Int) throws -> (image: CGImage, delay: Double) {
        try Task.checkCancellation()
        return try autoreleasepool {
            let options = [kCGImageSourceShouldCache: false, kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            guard let image = CGImageSourceCreateImageAtIndex(source, index, options) else {
                throw ReadingToolError.unsupported
            }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let delay = gif?[kCGImagePropertyGIFUnclampedDelayTime] ?? gif?[kCGImagePropertyGIFDelayTime]
            return (image, max(0.02, delay as? Double ?? 0.1))
        }
    }
}

struct VideoClipPreview: View {
    let clip: VideoClip
    @Binding var ready: Bool
    @State private var gifFrame: CGImage?
    @State private var livePhoto: PHLivePhoto?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let livePhoto { LiveView(photo: livePhoto) }
            else if let gifFrame { Image(decorative: gifFrame, scale: 1).resizable().scaledToFit() }
            else if failed { Text(AppLocalization.string("web_capture_failed")) }
            else { ProgressView().tint(.white) }
        }
        .accessibilityIdentifier("media.record.preview")
        .task(id: clip.photo) {
            if let movie = clip.movie {
                let photo = await Self.loadLivePhoto(photo: clip.photo, movie: movie)
                guard !Task.isCancelled else { return }
                livePhoto = photo
                failed = photo == nil
                ready = photo != nil
            } else {
                do {
                    let preview = try await VideoGIFPreview(url: clip.photo)
                    let clock = ContinuousClock()
                    var deadline = clock.now
                    var index = 0
                    while !Task.isCancelled {
                        let frame = try await preview.frame(at: index)
                        try await clock.sleep(until: deadline)
                        try Task.checkCancellation()
                        gifFrame = frame.image
                        if !ready { ready = true }
                        guard preview.count > 1 else { return }
                        index = (index + 1) % preview.count
                        deadline = max(deadline.advanced(by: .seconds(frame.delay)), clock.now)
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    gifFrame = nil
                    failed = true
                    ready = false
                }
            }
        }
    }

    static func loadLivePhoto(photo: URL, movie: URL) async -> PHLivePhoto? {
        await withCheckedContinuation { continuation in
            PHLivePhoto.request(withResourceFileURLs: [photo, movie], placeholderImage: nil,
                                targetSize: .zero, contentMode: .aspectFit) { value, info in
                guard (info[PHLivePhotoInfoIsDegradedKey] as? Bool) != true else { return }
                continuation.resume(returning: value)
            }
        }
    }

    private struct LiveView: UIViewRepresentable {
        let photo: PHLivePhoto
        func makeUIView(context: Context) -> PHLivePhotoView {
            let view = PHLivePhotoView()
            view.contentMode = .scaleAspectFit
            view.clipsToBounds = true
            view.livePhoto = photo
            view.startPlayback(with: .full)
            return view
        }
        func updateUIView(_ view: PHLivePhotoView, context: Context) {}

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: PHLivePhotoView, context: Context) -> CGSize? {
            guard let width = proposal.width, let height = proposal.height,
                  width.isFinite, height.isFinite else { return nil }
            return CGSize(width: width, height: height)
        }

        static func dismantleUIView(_ view: PHLivePhotoView, coordinator: ()) {
            view.stopPlayback()
            view.livePhoto = nil
        }
    }
}
