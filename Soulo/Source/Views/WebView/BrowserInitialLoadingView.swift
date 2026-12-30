import SwiftUI

/// An app-themed canvas for the first document. Existing documents keep their
/// native preview until the next page is ready.
struct BrowserInitialLoadingView: View {
    let url: URL
    var progress: Double = 0
    var showsCanvas = true
    var contentBottomInset: CGFloat = 0
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsIndicator = false
    @State private var nearingCompletion = false

    var body: some View {
        ZStack {
            if showsCanvas {
                (colorScheme == .dark ? Color.black : Color.white)
                    .ignoresSafeArea()
            }
            if showsIndicator {
                VStack(spacing: 12) {
                    LoadingRing(progress: progress, reduceMotion: reduceMotion)
                        .frame(width: 46, height: 46)
                    Text(verbatim: url.host ?? LanguageManager.shared.localizedString("loading"))
                        .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).padding(.horizontal, 28)
                }
                .transition(.opacity)
                .padding(.bottom, contentBottomInset)
                .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(LanguageManager.shared.localizedString("loading")) + Text(" ") + Text(url.host ?? url.absoluteString))
        .accessibilityIdentifier("browser.initial-loading")
        .accessibilityHidden(!showsIndicator)
        // First paint removes the overlay and cancels the timer. Sample the
        // current progress at the deadline without restarting on redirects.
        .onCompatibleChange(of: progress >= 0.85) { _, finishing in nearingCompletion = finishing }
        .task {
            nearingCompletion = progress >= 0.85
            do {
                try await Task.sleep(for: .milliseconds(400))
                // Avoid flashing the ring on a nearly finished load, but still
                // give feedback if a late resource blocks the first paint.
                if nearingCompletion { try await Task.sleep(for: .milliseconds(600)) }
            } catch { return }
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.10)) { showsIndicator = true }
        }
        .onDisappear { showsIndicator = false }
    }
}

private struct LoadingRing: View {
    let progress: Double
    let reduceMotion: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var isVisible = false

    var body: some View {
        let spinning = isVisible && scenePhase == .active && !reduceMotion
        let dark = colorScheme == .dark
        let measured = progress.isFinite && progress > 0 && progress < 1
        let tint = measured ? Color.themePrimary : Color(hex: dark ? "F2C77D" : "CF9D48")
        let tip = measured ? tint.opacity(0.52) : Color(hex: dark ? "FFF1C7" : "BD862E")
        let track = measured ? Color.secondary.opacity(0.13) : tint.opacity(dark ? 0.21 : 0.16)

        ZStack {
            // WebKit may hold the first progress value until the server replies.
            // Move only the track highlight, keeping the measured arc anchored.
            if measured && reduceMotion {
                Circle().stroke(track, lineWidth: 3)
            } else {
                Circle()
                    .stroke(AngularGradient(stops: [
                        .init(color: track, location: 0),
                        .init(color: track, location: measured ? 0.48 : 0.15),
                        .init(color: tip, location: 0.8),
                        .init(color: track, location: measured ? 0.86 : 0.815),
                        .init(color: track, location: 1)
                    ], center: .center), lineWidth: 3)
                    .rotationEffect(.degrees(spinning ? 360 : 0))
                    .animation(spinning ? .linear(duration: 0.60).repeatForever(autoreverses: false) : nil,
                               value: spinning)
            }
            if measured {
                Circle().trim(from: 0, to: progress)
                    .stroke(tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: progress)
                Image(systemName: "globe").foregroundStyle(.secondary)
            }
        }
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
    }
}
