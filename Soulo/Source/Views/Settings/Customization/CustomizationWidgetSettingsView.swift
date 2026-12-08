import SwiftUI

struct CustomizationWidgetSettingsView: View {
    private typealias Configuration = SouloCustomWidgetConfiguration

    private struct ShortcutDraft: Identifiable {
        let id = UUID()
        var value: Configuration.Shortcut
    }

    @Environment(\.dismiss) private var dismiss
    @State private var draft: Configuration
    @State private var shortcuts: [ShortcutDraft]
    @State private var feed: Configuration.Feed
    @State private var useFeed: Bool
    @State private var feedPath: String

    let wallpaper: UIImage?
    let onSave: (SouloCustomWidgetConfiguration) -> Void

    init(configuration: SouloCustomWidgetConfiguration, wallpaper: UIImage?,
         onSave: @escaping (SouloCustomWidgetConfiguration) -> Void) {
        _draft = State(initialValue: configuration)
        _shortcuts = State(initialValue: (configuration.shortcuts ?? []).map { ShortcutDraft(value: $0) })
        let originalFeed = configuration.feed
        _useFeed = State(initialValue: originalFeed != nil)
        _feed = State(initialValue: originalFeed ?? .init(url: "", path: [], prefix: nil, suffix: nil,
                                                         fallback: "—", refreshMinutes: 60))
        let originalPath = (try? JSONEncoder().encode(originalFeed?.path ?? [])).map {
            String(decoding: $0, as: UTF8.self)
        } ?? "[]"
        _feedPath = State(initialValue: originalPath)
        self.wallpaper = wallpaper
        self.onSave = onSave
    }

    private var configuration: Configuration {
        var value = draft
        value.title = value.title.trimmingCharacters(in: .whitespacesAndNewlines)
        value.shortcuts = shortcuts.isEmpty ? nil : shortcuts.map(\.value)
        if useFeed {
            var edited = feed
            edited.path = (try? JSONDecoder().decode([String].self, from: Data(feedPath.utf8))) ?? [""]
            value.feed = edited
        } else {
            value.feed = nil
        }
        return value
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SouloCustomWidgetContent(configuration: configuration, isWide: true)
                        .padding(16)
                        .frame(maxWidth: 320)
                        .frame(height: 150)
                        .background {
                            SouloCustomWidgetBackground(palette: draft.palette, wallpaper: wallpaper,
                                customColor: Configuration.Colors.color(draft.colors?.background))
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 24))
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("customization.widget.settings-preview")
                }
                Section(text("layout_option_contents")) {
                    TextField(text("layout_option_title"), text: $draft.title)
                        .accessibilityIdentifier("customization.widget.title")
                    TextField(text("widget_subtitle"), text: optional($draft.subtitle))
                    iconPicker
                    destinationPicker(selection: Binding(get: { draft.destination }, set: {
                        if let destination = $0 { draft.destination = destination }
                    }), allowsWebsite: false)
                    TextField(text("widget_main_url"), text: optional($draft.tapURL))
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Section(text("layout_option_appearance")) {
                    Picker(text("widget_base_palette"), selection: $draft.palette) {
                        ForEach(Configuration.Palette.allCases, id: \.self) { palette in
                            Text(text("widget_palette_" + palette.rawValue)).tag(palette)
                        }
                    }
                    ColorPicker(text("layout_option_theme"), selection: themeColor, supportsOpacity: false)
                    if draft.colors != nil {
                        Button(text("widget_reset_colors")) { draft.colors = nil }
                    }
                }
                Section {
                    ForEach($shortcuts) { $shortcut in
                        shortcutFields($shortcut.value)
                    }
                    .onDelete { shortcuts.remove(atOffsets: $0) }
                    .onMove { shortcuts.move(fromOffsets: $0, toOffset: $1) }
                    if shortcuts.count < 3 {
                        Button {
                            let destination = draft.destination
                            shortcuts.append(.init(value: .init(title: String(destinationName(destination).prefix(18)),
                                                                 destination: destination, url: nil)))
                        } label: {
                            Label(text("widget_add_shortcut"), systemImage: "plus")
                        }
                    }
                } header: {
                    Text(text("layout_option_entries"))
                } footer: {
                    Text(text("widget_shortcut_hint"))
                }
                Section(text("widget_feed_settings")) {
                    Toggle(text("widget_feed_settings"), isOn: $useFeed)
                    if useFeed {
                        TextField("https://…", text: $feed.url)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        TextField(text("widget_feed_path"), text: $feedPath)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        TextField(text("widget_feed_fallback"), text: $feed.fallback)
                        TextField(text("widget_feed_prefix"), text: optional($feed.prefix))
                        TextField(text("widget_feed_suffix"), text: optional($feed.suffix))
                        Stepper(text("widget_feed_refresh") + " \(feed.refreshMinutes ?? 1440)",
                                value: Binding(get: { feed.refreshMinutes ?? 1440 }, set: { feed.refreshMinutes = $0 }),
                                in: 30...1440, step: 30)
                    }
                }
                if let field = configuration.invalidField {
                    Section {
                        Label(CustomizationText.format("invalid_field", text(fieldLabel(field))),
                              systemImage: "exclamationmark.circle")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(text("widget_edit_settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLocalization.string("cancel")) { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    if !shortcuts.isEmpty { EditButton() }
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(AppLocalization.string("done")) {
                        onSave(configuration)
                        dismiss()
                    }
                    .disabled(configuration.invalidField != nil)
                    .accessibilityIdentifier("customization.widget.settings-done")
                }
            }
        }
    }

    private var iconPicker: some View {
        DisclosureGroup {
            choicesGrid {
                choice(text("widget_automatic_icon"), symbol: draft.destination.symbol, selected: draft.symbol == nil) {
                    draft.symbol = nil
                }
                ForEach(Configuration.Destination.allCases, id: \.self) { item in
                    choice(destinationName(item), symbol: item.symbol, selected: draft.symbol == item.symbol) {
                        draft.symbol = item.symbol
                    }
                }
            }
        } label: {
            HStack {
                Text(text("widget_symbol"))
                    .foregroundStyle(.primary)
                Spacer()
                Image(systemName: draft.displaySymbol)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier("customization.widget.icon-picker")
    }

    private func shortcutFields(_ shortcut: Binding<Configuration.Shortcut>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(text("layout_option_title"), text: shortcut.title)
            destinationPicker(selection: Binding(
                get: { shortcut.wrappedValue.destination },
                set: { destination in
                    shortcut.wrappedValue.destination = destination
                    shortcut.wrappedValue.url = destination == nil ? (shortcut.wrappedValue.url ?? "") : nil
                }
            ), allowsWebsite: true)
            if shortcut.wrappedValue.destination == nil {
                TextField("https://…", text: optional(shortcut.url))
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
        }
        .padding(.vertical, 4)
    }

    private func text(_ key: String) -> String { CustomizationText.text(key) }

    private func destinationPicker(selection: Binding<Configuration.Destination?>, allowsWebsite: Bool) -> some View {
        let destination = selection.wrappedValue
        return DisclosureGroup {
            choicesGrid {
                ForEach(Configuration.Destination.allCases, id: \.self) { item in
                    choice(destinationName(item), symbol: item.symbol, selected: destination == item) {
                        selection.wrappedValue = item
                    }
                }
                if allowsWebsite {
                    choice(text("widget_website"), symbol: "link", selected: destination == nil) {
                        selection.wrappedValue = nil
                    }
                }
            }
        } label: {
            HStack {
                Text(text("widget_main_action"))
                Spacer()
                Label(destination.map(destinationName) ?? text("widget_website"), systemImage: destination?.symbol ?? "link")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func choicesGrid<Choices: View>(@ViewBuilder choices: () -> Choices) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 68), spacing: 6)], spacing: 6) {
            choices()
        }
        .padding(.vertical, 6)
    }

    private func choice(_ name: String, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.body)
                Text(name).font(.caption2).lineLimit(2)
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(selected ? Color.themePrimary : .primary)
            .padding(4)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(selected ? Color.themePrimary.opacity(0.12) : Color.themeGroupedBg,
                        in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func destinationName(_ destination: Configuration.Destination) -> String {
        let action: HomeToolbarAction? = switch destination {
        case .scan: .scanner
        case .privateSearch: .privateBrowsing
        default: HomeToolbarAction(rawValue: destination.rawValue)
        }
        return action?.title ?? destination.rawValue
    }

    private func optional(_ field: Binding<String?>) -> Binding<String> {
        Binding(get: { field.wrappedValue ?? "" }, set: { field.wrappedValue = $0.isEmpty ? nil : $0 })
    }

    private var themeColor: Binding<Color> {
        Binding(
            get: { Configuration.Colors.color(draft.colors?.background) ?? draft.palette.colors.first ?? .black },
            set: { newColor in
                var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
                guard UIColor(newColor).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return }
                let rgb = [red, green, blue].map { min(max($0, 0), 1) }
                func hex(_ rgb: [CGFloat]) -> String {
                    let components = rgb.map { Int(($0 * 255).rounded()) }
                    return String(format: "#%02X%02X%02X", components[0], components[1], components[2])
                }
                let background = hex(rgb)
                let light = Configuration.Colors(background: background).backgroundIsLight
                let foreground: CGFloat = light ? 0 : 1
                let tint = rgb.map { $0 * 0.12 + foreground * 0.88 }
                draft.colors = .init(background: background, text: light ? "#000000" : "#FFFFFF", accent: hex(tint))
            }
        )
    }

    private func fieldLabel(_ field: String) -> String {
        switch field {
        case "title": "layout_option_title"
        case "subtitle": "widget_subtitle"
        case "symbol": "widget_symbol"
        case "tapURL": "widget_main_url"
        case "feed": "widget_feed_settings"
        case "shortcuts": "layout_option_entries"
        default: "layout_option_appearance"
        }
    }
}
