import SwiftUI

/// An app-themed canvas for the first document. Existing documents keep their
/// native preview until the next page is ready.
struct BrowserInitialLoadingView: View {
    let url: URL
    var showsCanvas = true
    var contentBottomInset: CGFloat = 0
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsIndicator = false

    var body: some View {
        ZStack {
            if showsCanvas {
                (colorScheme == .dark ? Color.black : Color.white)
                    .ignoresSafeArea()
            }
            if showsIndicator {
                VStack(spacing: 8) {
                    LoadingRing(reduceMotion: reduceMotion)
                    if reduceMotion {
                        Text(LanguageManager.shared.localizedString("loading"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 24)
                    }
                }
                .padding(.bottom, contentBottomInset)
                .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(LanguageManager.shared.localizedString("loading")) + Text(" ") + Text(url.host ?? url.absoluteString))
        .accessibilityIdentifier("browser.initial-loading")
        .accessibilityHidden(!showsIndicator)
        // The overlay disappears on first content, cancelling this wait. Redirects
        // within that first navigation should not restart the clock.
        .task {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard !Task.isCancelled else { return }
            showsIndicator = true
        }
        .onDisappear { showsIndicator = false }
    }
}

private struct LoadingRing: View {
    let reduceMotion: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var isVisible = false

    var body: some View {
        let spinning = isVisible && scenePhase == .active && !reduceMotion
        let dark = colorScheme == .dark
        let gold = Color(hex: dark ? "F2C77D" : "CF9D48")
        let tip = Color(hex: dark ? "FFF1C7" : "BD862E")
        let track = gold.opacity(dark ? 0.21 : 0.16)

        // One stroke keeps the highlight on the track even during keyboard and toolbar transitions.
        Circle().inset(by: 3)
            .stroke(AngularGradient(stops: [
                .init(color: track, location: 0),
                .init(color: gold.opacity(0.36), location: 0.3),
                .init(color: gold, location: 0.68),
                .init(color: tip, location: 0.8),
                .init(color: track, location: 0.815),
                .init(color: track, location: 1)
            ], center: .center), lineWidth: 2.6)
            .frame(width: 42, height: 42)
            .rotationEffect(.degrees(spinning ? 360 : 0))
            .animation(spinning ? .linear(duration: 0.76).repeatForever(autoreverses: false) : nil,
                       value: spinning)
            .opacity(isVisible || reduceMotion ? 1 : 0)
            .animation(isVisible && !reduceMotion ? .easeOut(duration: 0.15) : nil, value: isVisible)
            .onAppear { isVisible = true }
            .onDisappear { isVisible = false }
    }
}
