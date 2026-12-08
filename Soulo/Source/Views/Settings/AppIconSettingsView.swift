import SwiftUI
import UIKit

/// Built-in bundled App Icons selectable directly in Settings → Personalization → App Icon.
/// Image import is intentionally removed so switching always uses verified bundled icons.
enum SouloAppIconStyle: String, Identifiable {
    case soulo
    case dark
    case portrait
    case reading
    case cat
    case coffee
    case bloom
    case music
    case beret
    case ink
    case aurora
    case ember

    static let selectableStyles: [Self] = [.soulo, .dark, .ink, .aurora, .ember, .portrait, .reading, .cat]
    // Existing installations can continue displaying a retired icon until
    // the user applies another one.
    private static let retiredStyles: [Self] = [.coffee, .bloom, .music, .beret]

    var id: String { rawValue }

    /// Alternate icon name registered in `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES`; nil restores default.
    var systemName: String? {
        switch self {
        case .soulo: nil
        case .dark: "SouloPaper"
        case .portrait: "SouloPortrait"
        case .reading: "SouloPortraitReading"
        case .cat: "SouloPortraitCat"
        case .coffee: "SouloPortraitCoffee"
        case .bloom: "SouloPortraitExplorer"
        case .music: "SouloPortraitMusic"
        case .beret: "SouloPortraitBeret"
        case .ink: "SouloInk"
        case .aurora: "SouloAurora"
        case .ember: "SouloEmber"
        }
    }

    var previewAssetName: String {
        switch self {
        case .soulo: "CustomizationAppIcon"
        case .dark: "AppIconPreview_SouloPaper"
        case .portrait: "AppIconPreview_SouloPortrait"
        case .reading: "AppIconPreview_SouloPortraitReading"
        case .cat: "AppIconPreview_SouloPortraitCat"
        case .coffee: "AppIconPreview_SouloPortraitCoffee"
        case .bloom: "AppIconPreview_SouloPortraitExplorer"
        case .music: "AppIconPreview_SouloPortraitMusic"
        case .beret: "AppIconPreview_SouloPortraitBeret"
        case .ink: "AppIconPreview_SouloInk"
        case .aurora: "AppIconPreview_SouloAurora"
        case .ember: "AppIconPreview_SouloEmber"
        }
    }

    var title: String {
        CustomizationText.text("icon_preset_" + rawValue)
    }

    static func current(for systemName: String?) -> Self {
        (selectableStyles + retiredStyles).first { $0.systemName == systemName } ?? .soulo
    }
}

struct AppIconSettingsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var previewIndex = 0
    @State private var activeIconName = UIApplication.shared.alternateIconName
    @State private var applyingStyle: SouloAppIconStyle?
    @State private var appliedBannerStyle: SouloAppIconStyle?
    @State private var bannerTask: Task<Void, Never>?
    @State private var error: String?

    private var activeStyle: SouloAppIconStyle {
        SouloAppIconStyle.current(for: activeIconName)
    }

    private let styles = SouloAppIconStyle.selectableStyles
    private var previewStyle: SouloAppIconStyle { styles[previewIndex] }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Text(CustomizationText.text("icon_settings_desc"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)

                iconGallery
                    .frame(height: 220)

                Text(previewStyle.title)
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("app-icon.preview-title")

                HStack(spacing: 20) {
                    galleryArrow(-1, systemImage: "chevron.backward")
                    Text("\(previewIndex + 1) / \(styles.count)")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("app-icon.position")
                    galleryArrow(1, systemImage: "chevron.forward")
                }
            }
            .padding(.vertical, 24)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            iconActions
        }
        .background(Color.themeGroupedBg.ignoresSafeArea())
        .overlay(alignment: .bottom) {
            if let style = appliedBannerStyle {
                HStack(spacing: 10) {
                    Image(style.previewAssetName)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: 28, height: 28)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .accessibilityHidden(true)
                    Text(style == .soulo
                         ? CustomizationText.text("restored")
                         : CustomizationText.format("icon_changed_to", style.title))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.subheadline)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                }
                .shadow(color: .black.opacity(0.10), radius: 12, y: 4)
                .padding(.bottom, 88)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .allowsHitTesting(false)
                .accessibilityIdentifier("app-icon.notice")
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.85), value: appliedBannerStyle)
        .navigationTitle(CustomizationText.text("icon"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            activeIconName = UIApplication.shared.alternateIconName
            previewIndex = styles.firstIndex(of: activeStyle) ?? 0
        }
        .onCompatibleChange(of: previewIndex) { _, _ in HapticsManager.selection() }
        .onDisappear { bannerTask?.cancel() }
        .alert(AppLocalization.string("error"), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button(AppLocalization.string("done"), role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
    }

    private var iconGallery: some View {
        AppIconCarousel(styles: styles, activeStyle: activeStyle, index: $previewIndex, reduceMotion: reduceMotion)
    }

    private func galleryArrow(_ direction: Int, systemImage: String) -> some View {
        Button { selectPreview(previewIndex + direction) } label: {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .disabled(!styles.indices.contains(previewIndex + direction))
        .accessibilityLabel(CustomizationText.text(direction < 0 ? "icon_previous" : "icon_next"))
        .accessibilityIdentifier(direction < 0 ? "app-icon.previous" : "app-icon.next")
    }

    private var iconActions: some View {
        let alreadyActive = previewStyle == activeStyle
        return VStack(spacing: 8) {
            Button { apply(previewStyle) } label: {
                HStack(spacing: 8) {
                    if applyingStyle != nil { ProgressView().tint(.white) }
                    else if alreadyActive { Image(systemName: "checkmark") }
                    Text(CustomizationText.text(alreadyActive ? "icon_in_use" : "icon_apply_preview"))
                        .fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity, minHeight: 46)
                .padding(.horizontal, 16)
                .foregroundStyle(alreadyActive ? Color.secondary : Color.white)
                .background(alreadyActive ? Color.primary.opacity(0.08) : Color.themePrimary, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(alreadyActive || applyingStyle != nil)
            .accessibilityIdentifier("app-icon.apply")

            if activeStyle != .soulo {
                Button {
                    selectPreview(0)
                    apply(.soulo)
                } label: {
                    Text(CustomizationText.text("icon_restore_default"))
                        .font(.footnote.weight(.semibold))
                        .frame(minHeight: 44)
                        .padding(.horizontal, 16)
                        .contentShape(Rectangle())
                }
                .disabled(applyingStyle != nil)
                .accessibilityIdentifier("app-icon.restore-default")
            }
        }
        .frame(maxWidth: 420)
        .padding(.horizontal, 24)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(Color.themeGroupedBg)
    }

    private func selectPreview(_ index: Int) {
        guard styles.indices.contains(index), index != previewIndex else { return }
        withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.86)) {
            previewIndex = index
        }
    }

    private func apply(_ style: SouloAppIconStyle) {
        guard applyingStyle == nil else { return }
        guard style.systemName != activeIconName else { return }
        let application = UIApplication.shared
        guard application.supportsAlternateIcons else {
            error = CustomizationText.text("icon_change_unavailable")
            return
        }
        bannerTask?.cancel()
        appliedBannerStyle = nil
        applyingStyle = style
        Task { @MainActor in
            defer {
                activeIconName = application.alternateIconName
                applyingStyle = nil
            }
            var changeError: Error?
            do {
                try await application.setAlternateIconName(style.systemName)
            } catch {
                changeError = error
            }
            guard application.alternateIconName == style.systemName else {
                error = changeError?.localizedDescription ?? CustomizationText.text("icon_change_unavailable")
                return
            }
            appliedBannerStyle = style
            HapticsManager.success()
            bannerTask = Task {
                try? await Task.sleep(for: .seconds(2.6))
                guard !Task.isCancelled else { return }
                appliedBannerStyle = nil
            }
        }
    }
}

private struct AppIconCarousel: UIViewRepresentable {
    let styles: [SouloAppIconStyle]
    let activeStyle: SouloAppIconStyle
    @Binding var index: Int
    let reduceMotion: Bool

    func makeUIView(context: Context) -> Gallery {
        let gallery = Gallery(styles: styles)
        gallery.onIndexChange = { [weak coordinator = context.coordinator] in
            coordinator?.index.wrappedValue = $0
        }
        return gallery
    }

    func updateUIView(_ gallery: Gallery, context: Context) {
        context.coordinator.index = $index
        gallery.update(index: index, activeStyle: activeStyle, reduceMotion: reduceMotion)
    }

    func makeCoordinator() -> Coordinator { Coordinator(index: $index) }

    final class Coordinator {
        var index: Binding<Int>
        init(index: Binding<Int>) { self.index = index }
    }

    final class Gallery: UIScrollView, UIScrollViewDelegate {
        private let cards: [UIImageView]
        private var selectedIndex = 0
        private var step: CGFloat = 0
        private var layoutSize: CGSize = .zero
        private var reducesMotion = false
        var onIndexChange: ((Int) -> Void)?

        init(styles: [SouloAppIconStyle]) {
            cards = styles.map { style in
                let card = UIImageView(image: UIImage(named: style.previewAssetName))
                card.contentMode = .scaleAspectFill
                card.layer.masksToBounds = true
                card.layer.cornerCurve = .continuous
                card.layer.borderWidth = 0.5
                card.layer.borderColor = UIColor(white: 0.5, alpha: 0.24).cgColor
                card.accessibilityIdentifier = "app-icon.style." + style.rawValue
                card.accessibilityLabel = style.title
                card.isAccessibilityElement = true
                return card
            }
            super.init(frame: .zero)
            delegate = self
            decelerationRate = .fast
            contentInsetAdjustmentBehavior = .never
            showsHorizontalScrollIndicator = false
            alwaysBounceHorizontal = true
            accessibilityIdentifier = "app-icon.carousel"
            for (index, card) in cards.enumerated() {
                let holder = UIView()
                holder.tag = index
                holder.layer.shadowColor = UIColor.black.cgColor
                holder.layer.shadowOffset = CGSize(width: 0, height: 5)
                holder.layer.shadowRadius = 10
                holder.layer.shadowOpacity = 0.18
                holder.addSubview(card)
                holder.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(selectCard(_:))))
                addSubview(holder)
            }
        }

        required init?(coder: NSCoder) { nil }

        func update(index: Int, activeStyle: SouloAppIconStyle, reduceMotion: Bool) {
            reducesMotion = reduceMotion
            for card in cards {
                card.accessibilityTraits = card.accessibilityIdentifier == "app-icon.style." + activeStyle.rawValue
                    ? [.image, .selected] : .image
            }
            guard selectedIndex != index else { return }
            selectedIndex = index
            guard step > 0 else { return }
            setContentOffset(CGPoint(x: CGFloat(index) * step, y: 0), animated: !reducesMotion && window != nil)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if layoutSize != bounds.size, bounds.width > 0, bounds.height > 0 {
                layoutSize = bounds.size
                let side = min(174, layoutSize.width * 0.48)
                step = side * 0.68
                contentSize = CGSize(width: layoutSize.width + CGFloat(max(0, cards.count - 1)) * step, height: layoutSize.height)
                for (index, card) in cards.enumerated() {
                    guard let holder = card.superview else { continue }
                    holder.bounds = CGRect(x: 0, y: 0, width: side, height: side)
                    holder.center = CGPoint(x: layoutSize.width / 2 + CGFloat(index) * step, y: layoutSize.height / 2)
                    card.frame = holder.bounds
                    card.layer.cornerRadius = side * 0.224
                    holder.layer.shadowPath = UIBezierPath(roundedRect: holder.bounds, cornerRadius: side * 0.224).cgPath
                }
                setContentOffset(CGPoint(x: CGFloat(selectedIndex) * step, y: 0), animated: false)
            }
            positionCards()
        }

        private func positionCards() {
            guard step > 0 else { return }
            let position = contentOffset.x / step
            for (index, card) in cards.enumerated() {
                guard let holder = card.superview else { continue }
                let offset = CGFloat(index) - position
                let distance = min(abs(offset), 2.6)
                let scale = reducesMotion ? 1 : 1 - distance * 0.15
                var transform = CATransform3DIdentity
                if !reducesMotion {
                    transform.m34 = -1 / 640
                    let angle = min(1.04, max(-1.04, -offset * 0.70))
                    transform = CATransform3DRotate(transform, angle, 0, 1, 0)
                    transform = CATransform3DScale(transform, scale, scale, 1)
                }
                holder.layer.transform = transform
                holder.layer.zPosition = -distance
                holder.alpha = max(0.22, 1 - distance * 0.19)
                card.accessibilityElementsHidden = abs(index - selectedIndex) > 1
            }
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            if step > 0, isDragging || isDecelerating {
                reportIndex(Int((contentOffset.x / step).rounded()))
            }
            positionCards()
        }

        func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                       targetContentOffset: UnsafeMutablePointer<CGPoint>) {
            guard step > 0 else { return }
            let target = clamp(Int((targetContentOffset.pointee.x / step).rounded()))
            targetContentOffset.pointee.x = CGFloat(target) * step
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { finishScroll() }
        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { finishScroll() }
        }

        private func finishScroll() {
            guard step > 0 else { return }
            reportIndex(Int((contentOffset.x / step).rounded()))
        }

        private func reportIndex(_ index: Int) {
            let index = clamp(index)
            guard index != selectedIndex else { return }
            selectedIndex = index
            onIndexChange?(index)
        }

        private func clamp(_ index: Int) -> Int { min(max(0, index), cards.count - 1) }

        @objc private func selectCard(_ tap: UITapGestureRecognizer) {
            guard let index = tap.view?.tag else { return }
            reportIndex(index)
            setContentOffset(CGPoint(x: CGFloat(index) * step, y: 0), animated: !reducesMotion)
        }
    }
}
