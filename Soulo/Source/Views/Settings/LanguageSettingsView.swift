import SwiftUI

struct LanguageSettingsView: View {
    @Environment(\.locale) private var locale
    @State private var searchText = ""
    @State private var selectedLanguageCode: String = {
        let saved = UserDefaults.standard.string(forKey: AppConstants.StorageKeys.selectedLanguage)
        return AppConstants.canonicalLanguageCode(
            saved ?? Locale.preferredLanguages.first ?? "en-US"
        )
    }()
    @State private var animatingCode: String? = nil

    var body: some View {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let languages = matchingLanguages(for: query)
        ZStack {
            LinearGradient(
                colors: [
                    Color(uiColor: .systemBackground),
                    Color(uiColor: .secondarySystemBackground)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            if languages.isEmpty {
                CompatibleUnavailableView.search(text: query)
                    .accessibilityIdentifier("settings.language.no-results")
            } else {
                List {
                    Section {
                        ForEach(languages, id: \.code) { language in
                            LanguageRowView(
                                language: language,
                                isSelected: selectedLanguageCode == language.code,
                                isAnimating: animatingCode == language.code
                            ) {
                                selectLanguage(language.code)
                            }
                            .accessibilityIdentifier("settings.language.option.\(language.code)")
                        }
                    } header: {
                        SectionHeader(title: LanguageManager.shared.localizedString("language_select_title"))
                    } footer: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(LanguageManager.shared.localizedString("language_footer"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.top, 4)
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
            }
        }
        .navigationTitle(LanguageManager.shared.localizedString("settings_language"))
        .navigationBarTitleDisplayMode(.inline)
        .background { SettingsSearchActivity() }
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: LanguageManager.shared.localizedString("search"))
    }

    private func matchingLanguages(for query: String) -> [(code: String, name: String, flag: String)] {
        guard !query.isEmpty else { return AppConstants.supportedLanguages }
        let codeQuery = query.replacingOccurrences(of: "_", with: "-").lowercased()
        return AppConstants.supportedLanguages.filter { language in
            if language.code.lowercased().contains(codeQuery) { return true }
            let localizedName = locale.localizedString(forIdentifier: language.code) ?? language.name
            return [language.name, localizedName].contains {
                $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale) != nil
            }
        }
    }

    private func selectLanguage(_ code: String) {
        guard code != selectedLanguageCode else { return }

        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
            animatingCode = code
            selectedLanguageCode = code
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            animatingCode = nil
        }

        LanguageManager.shared.setLanguage(code)
    }
}

// MARK: - Language Row View

struct LanguageRowView: View {
    let language: (code: String, name: String, flag: String)
    let isSelected: Bool
    let isAnimating: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 14) {
                // Flag emoji in a rounded container
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(uiColor: .tertiarySystemFill),
                                    Color(uiColor: .quaternarySystemFill)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 42, height: 42)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(
                                    isSelected
                                    ? Color.themePrimary.opacity(0.4)
                                    : Color.clear,
                                    lineWidth: 1.5
                                )
                        )
                    Text(language.flag)
                        .font(.system(size: 24))
                }
                .shadow(color: .black.opacity(0.06), radius: 4, x: 0, y: 2)
                .scaleEffect(isAnimating ? 1.15 : 1.0)
                .animation(.spring(response: 0.3, dampingFraction: 0.6), value: isAnimating)

                // Language name
                Text(language.name)
                    .font(.body)
                    .fontWeight(isSelected ? .semibold : .regular)
                    .foregroundStyle(.primary)

                Spacer()

                // Selected checkmark with animation
                if isSelected {
                    ZStack {
                        Circle()
                            .fill(Color.themePrimary.gradient)
                            .frame(width: 26, height: 26)
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .transition(.scale.combined(with: .opacity))
                    .shadow(color: Color.themePrimary.opacity(0.4), radius: 4, x: 0, y: 2)
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isSelected ? Color.themePrimary.opacity(0.05) : Color.clear)
                .padding(.horizontal, -4)
        )
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: isSelected)
    }
}

#Preview {
    NavigationStack {
        LanguageSettingsView()
    }
}
