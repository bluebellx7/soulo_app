import SwiftUI
import Translation

@MainActor private func translationLanguageName(_ id: String) -> String {
    let locale = Locale(identifier: LanguageManager.shared.selectedLanguage)
    return locale.localizedString(forIdentifier: id)?.capitalized(with: locale) ?? id
}

struct TranslationPreferenceLink: View {
    let page: WebTranslationRules.Page
    let choice: WebTranslationRules.Rule
    @Binding var followsLinks: Bool
    @AppStorage(WebTranslationRules.storageKey) private var stored: Data?

    private var summary: String {
        let rules = stored.flatMap { try? WebTranslationRules.decode($0) } ?? [:]
        if rules[page.site] != nil { return String(page.site.dropFirst(WebTranslationRules.sitePrefix.count)) }
        if let language = page.language, rules[language] != nil {
            return translationLanguageName(String(language.dropFirst(WebTranslationRules.languagePrefix.count)))
        }
        return LanguageManager.shared.localizedString(followsLinks ? "web_translate_tab" : "web_translate_once")
    }

    var body: some View {
        NavigationLink {
            TranslationPreferencesView(page: page, choice: choice, followsLinks: $followsLinks)
        } label: {
            HStack {
                Text(LanguageManager.shared.localizedString("web_translate_preferences"))
                    .layoutPriority(1)
                Spacer(minLength: 8)
                Text(summary).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
        .accessibilityIdentifier("browser.translate.preferences")
    }
}

struct TranslationPreferencesView: View {
    typealias Rule = WebTranslationRules.Rule
    var page: WebTranslationRules.Page?
    var choice: Rule?
    @Binding var followsLinks: Bool
    @AppStorage(WebTranslationRules.storageKey) private var stored: Data?
    @AppStorage(WebTranslationRules.googlePermissionKey) private var allowsGoogle = false
    @State private var pendingGoogleKey: String?
    @State private var asksForPermission = false

    init(page: WebTranslationRules.Page? = nil, choice: Rule? = nil,
         followsLinks: Binding<Bool> = .constant(false)) {
        self.page = page
        self.choice = choice
        self._followsLinks = followsLinks
    }

    private var rules: WebTranslationRules.Rules {
        stored.flatMap { try? WebTranslationRules.decode($0) } ?? [:]
    }

    var body: some View {
        let saved = rules
        List {
            if let page, let choice {
                Section {
                    Toggle(LanguageManager.shared.localizedString("web_translate_tab"), isOn: $followsLinks)
                        .disabled(page.match(in: saved) != nil)
                        .accessibilityIdentifier("translation.tab")
                    preferenceToggle(page.site, title: "web_translate_site", choice: choice, saved: saved)
                    if let language = page.language {
                        preferenceToggle(language, title: "web_translate_language", choice: choice, saved: saved)
                    }
                } header: {
                    Text(description(for: choice)).textCase(nil)
                } footer: {
                    if !followsLinks && page.match(in: saved) == nil {
                        Text(LanguageManager.shared.localizedString("web_translate_once"))
                    } else if page.match(in: saved)?.provider == .apple {
                        Text(LanguageManager.shared.localizedString("web_translate_system_desc"))
                    }
                }
            }
            if allowsGoogle || saved.values.contains(where: { $0.provider == .google }) {
                Section {
                    Toggle(LanguageManager.shared.localizedString("web_translate_google_access"), isOn: Binding(
                        get: { allowsGoogle },
                        set: { value in
                            if value { requestPermission(for: nil) } else { allowsGoogle = false }
                        }
                    ))
                    .accessibilityIdentifier("translation.google.permission")
                }
            }
            savedSection("web_translate_sites", prefix: WebTranslationRules.sitePrefix, saved: saved)
            savedSection("web_translate_languages", prefix: WebTranslationRules.languagePrefix, saved: saved)
            Section {
                Label {
                    Text(LanguageManager.shared.localizedString("web_translate_hint"))
                        .font(.footnote).foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: "info.circle").foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(LanguageManager.shared.localizedString("web_translate_preferences"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !saved.isEmpty {
                ToolbarItem(placement: .primaryAction) { EditButton() }
            }
        }
        .alert(LanguageManager.shared.localizedString("web_translate_google_notice"), isPresented: $asksForPermission) {
            Button(LanguageManager.shared.localizedString("cancel"), role: .cancel) { pendingGoogleKey = nil }
            Button(LanguageManager.shared.localizedString("confirm")) {
                allowsGoogle = true
                if let key = pendingGoogleKey, let choice { save(key, choice: choice) }
                pendingGoogleKey = nil
            }
        }
    }

    private func title(for key: String) -> String {
        if key.hasPrefix(WebTranslationRules.sitePrefix) { return String(key.dropFirst(WebTranslationRules.sitePrefix.count)) }
        return translationLanguageName(String(key.dropFirst(WebTranslationRules.languagePrefix.count)))
    }

    private func description(for rule: Rule) -> String {
        rule.provider.compactTitle + " → " + translationLanguageName(rule.target)
    }

    private func requestPermission(for key: String?) {
        pendingGoogleKey = key
        asksForPermission = true
    }

    private func save(_ key: String, choice: Rule) {
        followsLinks = false
        var rule = choice
        if key.hasPrefix(WebTranslationRules.languagePrefix) { rule.includeImages = nil }
        WebTranslationRules.update(key, from: nil, to: rule)
    }

    private func preferenceToggle(_ key: String, title label: String, choice: Rule,
                                  saved: WebTranslationRules.Rules) -> some View {
        let active = saved[key]
        let sameLanguage = key.hasPrefix(WebTranslationRules.languagePrefix)
            && WebTranslationRules.languageKey(choice.target) == key
        return Toggle(isOn: Binding(
            get: { active != nil },
            set: { enabled in
                if !enabled {
                    WebTranslationRules.update(key, from: active, to: nil)
                } else if choice.provider == .google && !allowsGoogle {
                    requestPermission(for: key)
                } else {
                    save(key, choice: choice)
                }
            }
        )) {
            VStack(alignment: .leading, spacing: 3) {
                Text(LanguageManager.shared.localizedString(label))
                Text(title(for: key)).font(.footnote).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                if let active, active.provider != choice.provider || active.target != choice.target {
                    Text(description(for: active)).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .disabled(active == nil && sameLanguage)
        .accessibilityIdentifier("translation.\(label)")
    }

    @ViewBuilder
    private func savedSection(_ label: String, prefix: String, saved: WebTranslationRules.Rules) -> some View {
        let keys = saved.keys.filter { $0.hasPrefix(prefix) }.sorted {
            title(for: $0).localizedStandardCompare(title(for: $1)) == .orderedAscending
        }
        if !keys.isEmpty {
            Section {
                ForEach(keys, id: \.self) { key in
                    if let rule = saved[key] {
                        NavigationLink {
                            TranslationRuleTargetPicker(key: key, rule: rule)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(title(for: key)).lineLimit(1).truncationMode(.middle)
                                Text(description(for: rule)).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityIdentifier("translation.rule.\(key)")
                    }
                }
                .onDelete { indices in
                    for index in indices {
                        let key = keys[index]
                        WebTranslationRules.update(key, from: saved[key], to: nil)
                    }
                }
            } header: { Text(LanguageManager.shared.localizedString(label)) }
        }
    }
}

private struct TranslationRuleTargetPicker: View {
    let key: String
    let rule: WebTranslationRules.Rule
    @State private var targets: [WebTranslationTarget]?

    var body: some View {
        Group {
            if let targets, !targets.isEmpty {
                TranslationLanguagePicker(targets: targets, selection: Binding(
                    get: { rule.target },
                    set: { target in
                        let replacement = rule.changingTarget(to: target)
                        WebTranslationRules.update(key, from: rule, to: replacement)
                    }
                ))
            } else if targets == nil {
                ProgressView()
            } else {
                Text(LanguageManager.shared.localizedString("web_translate_system_requires_ios18"))
                    .foregroundStyle(.secondary).padding()
            }
        }
        .task {
            let all: [WebTranslationTarget]
            if rule.provider == .google {
                all = WebTranslationLanguageCatalog.googleTargets()
            } else if #available(iOS 18.0, *), WebTranslationProvider.availableCases.contains(.apple) {
                all = WebTranslationLanguageCatalog.appleTargets(from: await LanguageAvailability().supportedLanguages)
            } else {
                all = []
            }
            targets = all.filter { WebTranslationRules.languageKey($0.id) != key }
        }
    }
}
