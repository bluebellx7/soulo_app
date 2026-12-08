import SwiftUI

struct SearchAutocompleteView: View {
    struct Item: Identifiable, Equatable {
        let term: String
        let isHistory: Bool
        var id: String { term.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current) }

        static func results(query: String, history: [String], suggestions: [String], limit: Int) -> [Item] {
            let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let matchingHistory = search.isEmpty ? history : history.filter { $0.localizedStandardContains(search) }
            let local = matchingHistory.map { Item(term: $0, isHistory: true) }
            let remote = search.isEmpty ? [] : suggestions.map { Item(term: $0, isHistory: false) }
            var seen = Set<String>()
            return Array((local + remote).filter { !$0.term.isEmpty && seen.insert($0.id).inserted }.prefix(limit))
        }
    }

    static let rowHeight: CGFloat = 44
    let items: [Item]
    let query: String
    let darkVariant: Bool
    var embedded = false
    var onSelect: (String) -> Void
    var onFill: ((String) -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(LanguageManager.shared.localizedString("recent_searches"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(iconColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.top, 11)
                    .padding(.bottom, 3)
                    .accessibilityAddTraits(.isHeader)
            }
            ForEach(items) { item in
                row(item)
                if item.id != items.last?.id {
                    Divider()
                        .background(dividerColor)
                        .padding(.leading, 42)
                }
            }
        }
        .background {
            if !embedded {
                let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
                shape.fill(.regularMaterial)
                    .environment(\.colorScheme, darkVariant ? .dark : .light)
                    .overlay { shape.strokeBorder(borderColor, lineWidth: 0.5) }
                    .shadow(color: .black.opacity(darkVariant ? 0.24 : 0.10), radius: 14, y: 5)
            }
        }
    }

    // MARK: - Row

    private func row(_ item: Item) -> some View {
        HStack(spacing: 0) {
            Button {
                HapticsManager.light()
                onSelect(item.term)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: item.isHistory ? "clock.arrow.circlepath" : "magnifyingglass")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(iconColor)
                        .frame(width: 20)
                        .accessibilityHidden(true)

                    highlightedText(item.term)

                    Spacer(minLength: 4)
                    if embedded {
                        Image(systemName: "arrow.turn.up.left")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(iconColor)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 12)
                .frame(minHeight: Self.rowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(HomePressButtonStyle(scale: 0.98, enabled: darkVariant))
            .accessibilityLabel(item.isHistory ? AppAccessibility.formatted("accessibility_recent_search", item.term) : item.term)
            .accessibilityHint(
                LanguageManager.shared.localizedString(embedded ? "accessibility_fill_search_hint" : "accessibility_search_suggestion_hint")
            )
            .accessibilityIdentifier(item.isHistory ? "home.search.history-item" : "home.search.suggestion-item")

            if let onFill {
                Button {
                    HapticsManager.light()
                    onFill(item.term)
                } label: {
                    Image(systemName: "arrow.up.left")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(iconColor)
                        .frame(width: Self.rowHeight, height: Self.rowHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(HomePressButtonStyle(enabled: darkVariant))
                .accessibilityLabel(AppAccessibility.formatted("accessibility_fill_search", item.term))
                .accessibilityHint(LanguageManager.shared.localizedString("accessibility_fill_search_hint"))
            }
        }
    }

    // MARK: - Highlighted text

    /// Highlights the query portion (matches) vs the rest (suggested addition).
    private func highlightedText(_ suggestion: String) -> some View {
        buildHighlightedText(suggestion)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    private func buildHighlightedText(_ suggestion: String) -> Text {
        guard let parts = Self.highlightedParts(suggestion, query: query) else {
            return Text(suggestion)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(textColor)
        }

        let prefixText = Text(parts.prefix).font(.system(size: 14)).foregroundColor(addendumColor)
        let middleText = Text(parts.match).font(.system(size: 14, weight: .semibold)).foregroundColor(textColor)
        let suffixText = Text(parts.suffix).font(.system(size: 14)).foregroundColor(addendumColor)
        return prefixText + middleText + suffixText
    }

    static func highlightedParts(_ suggestion: String, query: String) -> (prefix: String, match: String, suffix: String)? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // Case conversion can change Unicode length and string storage. Always
        // obtain the range from the same string that will be sliced.
        guard !trimmed.isEmpty, let range = suggestion.range(of: trimmed, options: .caseInsensitive) else { return nil }
        return (String(suggestion[..<range.lowerBound]), String(suggestion[range]), String(suggestion[range.upperBound...]))
    }

    // MARK: - Colors

    private var textColor: Color {
        darkVariant ? Color.white.opacity(0.95) : Color(UIColor.label)
    }

    private var addendumColor: Color {
        darkVariant ? Color.white.opacity(0.55) : Color(UIColor.secondaryLabel)
    }

    private var iconColor: Color {
        darkVariant ? Color.white.opacity(0.55) : Color(UIColor.secondaryLabel)
    }

    private var dividerColor: Color {
        darkVariant ? Color.white.opacity(0.08) : Color(UIColor.separator).opacity(0.3)
    }

    private var borderColor: Color {
        darkVariant ? Color.white.opacity(0.1) : Color(UIColor.separator).opacity(0.3)
    }
}
