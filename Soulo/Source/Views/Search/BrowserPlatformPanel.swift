import SwiftUI

struct BrowserPlatformPickerContext {
    let scope: SearchGroupScope
    let selectedPlatformID: UUID?
    let onSelect: (SearchGroupScope, SearchPlatform) -> Void
    var onManage: (() -> Void)? = nil
    var onScopeChange: ((SearchGroupScope) -> Void)? = nil
}

/// The browser previews groups locally until a platform is chosen. Home can
/// adopt the scope immediately for its search field.
struct BrowserPlatformPanel: View {
    // The inline picker shares its material and footer with Home's suggestions.
    struct InlineLayout {
        static let headerHeight: CGFloat = 52  // 40pt controls, 4pt gap and 4pt insets
        static let rowSpacing: CGFloat = 4
        let width: CGFloat
        let gridHeight: CGFloat
        let rowHeight: CGFloat
        let onSwipe: ((ScrollEdgeSwipeDirection) -> Void)?
    }
    let context: BrowserPlatformPickerContext
    let onSelect: (SearchGroupScope, SearchPlatform) -> Void
    let onManage: () -> Void
    let onClose: () -> Void
    private let inline: InlineLayout?
    @ObservedObject private var store = PlatformDataStore.shared
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var scope: SearchGroupScope
    @ScaledMetric(relativeTo: .caption) private var rowHeight: CGFloat = 78

    init(context: BrowserPlatformPickerContext,
         inline: InlineLayout? = nil,
         onSelect: @escaping (SearchGroupScope, SearchPlatform) -> Void,
         onManage: @escaping () -> Void,
         onClose: @escaping () -> Void) {
        self.context = context; self.onSelect = onSelect; self.onManage = onManage; self.onClose = onClose
        self.inline = inline
        _scope = State(initialValue: context.scope)
    }

    private var currentScope: SearchGroupScope {
        if case .custom(let id) = scope, !store.customGroups.contains(where: { $0.id == id }) {
            return .region(.international)
        }
        return scope
    }
    private var scopes: [SearchGroupScope] {
        PlatformRegion.allCases.map(SearchGroupScope.region) + store.customGroups.map { .custom($0.id) }
    }
    private func platforms(in scope: SearchGroupScope) -> [SearchPlatform] {
        switch scope {
        case .region(let region): store.platforms(for: region)
        case .custom(let id): store.customGroups.first { $0.id == id }.map(store.platformsForGroup) ?? []
        }
    }
    private func title(_ scope: SearchGroupScope) -> String {
        switch scope {
        case .region(let region): store.regionDisplayName(for: region)
        case .custom(let id): store.customGroups.first { $0.id == id }?.name ?? ""
        }
    }

    var body: some View {
        let items = platforms(in: currentScope)
        let inlineWidth = inline?.width
        let columns = dynamicTypeSize.isAccessibilitySize ? 2 : inlineWidth.map { min(7, max(2, Int(($0 - 20) / 72))) } ?? 4
        let rows = (items.count + columns - 1) / columns
        let rowSpacing: CGFloat = inline == nil ? 6 : InlineLayout.rowSpacing
        let contentHeight = CGFloat(rows) * ((inline?.rowHeight ?? rowHeight) + rowSpacing) + (inline == nil ? rowSpacing : 0)
        let heightLimit = inline?.gridHeight ?? (verticalSizeClass == .compact ? 150 : 320)
        VStack(spacing: inline == nil ? 12 : 4) {
            HStack {
                Menu {
                    ForEach(scopes) { group in
                        Button {
                            scope = group
                            context.onScopeChange?(group)
                            HapticsManager.selection()
                        } label: {
                            if currentScope == group { Label(title(group), systemImage: "checkmark") }
                            else { Text(title(group)) }
                        }
                        .accessibilityIdentifier("browser.platformGroup." + group.id)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(title(currentScope)).font(.headline).lineLimit(1)
                        Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }.frame(minHeight: 40).contentShape(Rectangle())
                }
                .accessibilityIdentifier("browser.platformGroupPicker")
                .accessibilityLabel(title(currentScope))
                Spacer(minLength: 4)
                Button(action: onManage) {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 17))
                        .frame(width: 40, height: 40).contentShape(Circle())
                }
                .accessibilityLabel(LanguageManager.shared.localizedString("platform_management"))
                .accessibilityIdentifier("browser.platforms.settings")
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary).frame(width: 40, height: 40).contentShape(Circle())
                }
                .accessibilityLabel(LanguageManager.shared.localizedString("done"))
                .accessibilityIdentifier("browser.platforms.close")
            }.padding(.horizontal, 12)

            if items.isEmpty {
                Text(LanguageManager.shared.localizedString("no_platforms_in_group"))
                    .font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: min(88, heightLimit))
            } else {
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: columns), spacing: rowSpacing) {
                        ForEach(items) { platform in
                            platformButton(platform)
                        }
                    }.padding(.horizontal, 10).padding(.bottom, rowSpacing)
                    .background {
                        if let onSwipe = inline?.onSwipe {
                            ScrollEdgeSwipeObserver(minimumDistance: 16, tracksDirection: true) { direction, _ in
                                onSwipe(direction)
                            }
                            .frame(width: 0, height: 0)
                        }
                    }
                }
                .frame(height: min(contentHeight, heightLimit))
            }
        }
        .buttonStyle(.plain).padding(.vertical, inline == nil ? 6 : 4)
        .frame(minWidth: inlineWidth ?? 240, idealWidth: inlineWidth ?? 320, maxWidth: inlineWidth ?? 320)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .onCompatibleChange(of: context.scope) { _, initialScope in scope = initialScope }
    }

    private func platformButton(_ platform: SearchPlatform) -> some View {
        let selected = context.selectedPlatformID == platform.id
        return Button { HapticsManager.light(); onSelect(currentScope, platform) } label: {
            VStack(spacing: inline == nil ? 7 : 4) {
                PlatformIconView(platform: platform, size: 30)
                Text(LanguageManager.shared.localizedString(platform.name))
                    .font(.caption).lineLimit(2, reservesSpace: inline != nil).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
            .foregroundStyle(.primary).frame(maxWidth: .infinity, minHeight: inline?.rowHeight ?? rowHeight)
            .padding(.horizontal, 3)
            .background(selected ? Color.themePrimary.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 13))
            .contentShape(RoundedRectangle(cornerRadius: 13))
        }
        .accessibilityIdentifier("browser.platform." + platform.id.uuidString)
        .accessibilityLabel(LanguageManager.shared.localizedString(platform.name))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
