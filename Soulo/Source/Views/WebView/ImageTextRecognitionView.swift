import NaturalLanguage
import SwiftUI

enum ImageWordSelection {
    static func text(in source: String, words: [Range<String.Index>], selected: IndexSet) -> String {
        guard !selected.isEmpty else { return source }
        var result = ""
        var previousEnd: String.Index?
        for run in selected.rangeView {
            guard words.indices.contains(run.lowerBound), words.indices.contains(run.upperBound - 1) else { continue }
            let start = words[run.lowerBound].lowerBound
            let end = words[run.upperBound - 1].upperBound
            if let previousEnd {
                result += source[previousEnd..<start].contains(where: \.isNewline) ? "\n" : " "
            }
            result += source[start..<end]
            previousEnd = end
        }
        return result
    }
}

struct ImageTextRecognitionView: View {
    let result: ImageTextRecognitionResult
    let onSearch: (String, SearchPlatform?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selection = IndexSet()
    @State private var copied = false
    private let words: [Range<String.Index>]

    init(result: ImageTextRecognitionResult, onSearch: @escaping (String, SearchPlatform?) -> Void) {
        self.result = result
        self.onSearch = onSearch
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = result.text
        let indices = result.text.startIndex..<result.text.endIndex
        words = ImageTextRecognitionService.validatedWords(Array(tokenizer.tokens(for: indices).prefix(600)), in: result.text)
    }

    private var actionText: String {
        ImageWordSelection.text(in: result.text, words: words, selected: selection)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !words.isEmpty {
                        FlowLayout {
                            ForEach(words.indices, id: \.self) { index in
                                wordButton(index)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if tokenizerOutputIsTruncated {
                            Text(result.text).textSelection(.enabled)
                        }
                    } else {
                        Text(result.text).textSelection(.enabled)
                    }
                    DisclosureGroup(AppLocalization.string("resource_images")) {
                        Image(uiImage: result.image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity)
                            .accessibilityHidden(true)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }
                .padding()
            }
            .navigationTitle(AppLocalization.string("image_extract_text"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(AppLocalization.string("done")) { dismiss() }
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button {
                        UIPasteboard.general.string = actionText
                        copied = true
                    } label: {
                        Label(AppLocalization.string(copied ? "copied" : (selection.isEmpty ? "copy_all" : "copy_summary")), systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    Menu {
                        Button(AppLocalization.string("search")) { search(with: nil) }
                        ForEach(imageTextSearchPlatforms()) { platform in
                            Button(AppLocalization.string(platform.name)) { search(with: platform) }
                        }
                    } label: {
                        Label(AppLocalization.string("search"), systemImage: "magnifyingglass")
                    }
                }
            }
        }
    }

    private var tokenizerOutputIsTruncated: Bool { words.count == 600 }

    private func wordButton(_ index: Int) -> some View {
        let selected = selection.contains(index)
        return Button {
            copied = false
            if selected { selection.remove(index) }
            else { selection.insert(index) }
        } label: {
            Text(result.text[words[index]])
                .lineLimit(1)
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background(selected ? Color.accentColor : Color(uiColor: .secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func search(with platform: SearchPlatform?) {
        let query = actionText
        dismiss()
        onSearch(query, platform)
    }
}

@MainActor
private func imageTextSearchPlatforms() -> [SearchPlatform] {
    ["icon_baidu", "icon_google"].compactMap { icon in
        PlatformDataStore.shared.platforms.first { $0.isBuiltIn && $0.iconName == icon }
    }
}

private struct ScreenTextSelectionView: View {
    let result: ImageTextRecognitionResult
    let onSearch: (String, SearchPlatform?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<Int> = []
    @GestureState private var dragArea: CGRect?
    @State private var copied = false

    private func selectionArea(_ drag: DragGesture.Value) -> CGRect? {
        let width = abs(drag.translation.width), height = abs(drag.translation.height)
        guard width + height >= 5 else { return nil }
        return CGRect(x: min(drag.startLocation.x, drag.location.x),
                      y: min(drag.startLocation.y, drag.location.y),
                      width: width, height: height).insetBy(dx: -3, dy: -3)
    }

    private var actionText: String {
        guard !selected.isEmpty else { return result.text }
        var text = ""
        var previous: Int?
        for index in selected.sorted() {
            let region = result.regions[index]
            if let previous { text += index == previous + 1 ? region.separatorBefore : "\n" }
            text += region.text
            previous = index
        }
        return text
    }

    var body: some View {
        GeometryReader { geometry in
            let frame = imageFrame(in: geometry.size)
            let bounds = result.regions.map { region in
                CGRect(x: region.bounds.minX * frame.width + frame.minX, y: region.bounds.minY * frame.height + frame.minY,
                       width: region.bounds.width * frame.width, height: region.bounds.height * frame.height)
            }
            ZStack(alignment: .topLeading) {
                Color(uiColor: .systemBackground)
                Image(uiImage: result.image)
                    .resizable()
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
                    .accessibilityHidden(true)
                Color.black.opacity(0.27)
                Canvas { context, _ in
                    for index in bounds.indices {
                        let rect = ScreenTextLayout.outline(bounds[index])
                        let path = Path(roundedRect: rect, cornerRadius: 3)
                        if selected.contains(index) || dragArea?.intersects(bounds[index]) == true {
                            context.fill(path, with: .color(.cyan.opacity(0.4)))
                            context.stroke(path, with: .color(.cyan), lineWidth: 1.5)
                        } else {
                            context.stroke(path, with: .color(.white.opacity(0.42)), lineWidth: 1)
                        }
                    }
                    if let dragArea {
                        let path = Path(roundedRect: dragArea, cornerRadius: 3)
                        context.fill(path, with: .color(.cyan.opacity(0.13)))
                        context.stroke(path, with: .color(.cyan.opacity(0.85)), lineWidth: 1)
                    }
                }
                .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($dragArea) { drag, area, _ in area = selectionArea(drag) }
                .onEnded { drag in
                    // Commit only the final rectangle. Dragging back or cancelling
                    // must leave earlier selections intact.
                    copied = false
                    if let area = selectionArea(drag) {
                        selected.formUnion(bounds.indices.filter { bounds[$0].intersects(area) })
                    } else if let index = ScreenTextLayout.hit(drag.location, in: bounds) {
                        if !selected.insert(index).inserted { selected.remove(index) }
                    } else {
                        selected.removeAll()
                    }
                })
        }
        .ignoresSafeArea()
        .overlay(alignment: .bottom) {
            HStack(spacing: 14) {
                Button {
                    UIPasteboard.general.string = actionText
                    copied = true
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(copied || !selected.isEmpty
                    ? ToolText.text(copied ? "copied" : "copy") : AppLocalization.string("copy_all"))
                .accessibilityValue(selected.isEmpty ? "" : actionText)
                .accessibilityIdentifier("browser.screenText.copy")
                Menu {
                    Button(AppLocalization.string("search")) { search(with: nil) }
                    ForEach(imageTextSearchPlatforms()) { platform in
                        Button(AppLocalization.string(platform.name)) { search(with: platform) }
                    }
                } label: {
                    Image(systemName: "magnifyingglass").frame(width: 44, height: 44)
                }
                .accessibilityLabel(AppLocalization.string("search"))
                .accessibilityIdentifier("browser.screenText.search")
                Button { dismiss() } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }
                .accessibilityLabel(AppLocalization.string("done"))
                .accessibilityIdentifier("browser.screenText.close")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 7)
            .background(.regularMaterial, in: Capsule())
            .padding(.bottom, 8)
        }
    }

    private func imageFrame(in size: CGSize) -> CGRect {
        if let frame = result.screenFrame,
           frame.width > 0, frame.height > 0, frame.maxX <= size.width + 1, frame.maxY <= size.height + 1 {
            return frame
        }
        let image = result.image.size
        let scale = min(size.width / max(1, image.width), size.height / max(1, image.height))
        let width = image.width * scale, height = image.height * scale
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }

    private func search(with platform: SearchPlatform?) {
        let query = actionText
        dismiss()
        onSearch(query, platform)
    }
}

struct ImageTextRecognitionPresentationModifier: ViewModifier {
    let webViewModel: WebViewModel
    let isActiveTab: Bool
    @Binding var result: ImageTextRecognitionResult?
    @Binding var errorMessage: String?
    let onSearch: (String, SearchPlatform?) -> Void

    func body(content: Content) -> some View {
        content
            .sheet(item: resultBinding(screen: false)) { value in
                ImageTextRecognitionView(result: value, onSearch: onSearch)
                    .presentationDetents([.medium, .large])
            }
            .fullScreenCover(item: resultBinding(screen: true)) { value in
                ScreenTextSelectionView(result: value, onSearch: onSearch)
                    .id(value.id)
            }
            .alert(
                LanguageManager.shared.localizedString("image_extract_text"),
                isPresented: Binding(
                    get: { errorMessage != nil },
                    set: { if !$0 { errorMessage = nil } }
                )
            ) {
                Button(LanguageManager.shared.localizedString("confirm"), role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .onReceive(NotificationCenter.default.publisher(for: .imageTextRecognitionCompleted)) { notification in
                guard isActiveTab,
                      notification.object as AnyObject? === webViewModel,
                      let value = notification.userInfo?["result"] as? ImageTextRecognitionResult else { return }
                result = value
            }
            .onReceive(NotificationCenter.default.publisher(for: .imageTextRecognitionFailed)) { notification in
                guard isActiveTab, notification.object as AnyObject? === webViewModel else { return }
                errorMessage = (notification.userInfo?["error"] as? Error)?.localizedDescription
                    ?? LanguageManager.shared.localizedString("image_text_unavailable")
            }
    }

    private func resultBinding(screen: Bool) -> Binding<ImageTextRecognitionResult?> {
        Binding(get: { result.flatMap { $0.isScreenCapture == screen ? $0 : nil } },
                set: { if result?.isScreenCapture == screen { result = $0 } })
    }
}
