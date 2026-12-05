import SwiftUI

struct CustomizationGuideView: View {
    private enum Topic: String, CaseIterable, Identifiable {
        case create, saved, install, publish, widget, icon

        var id: String { rawValue }
        var title: String { CustomizationText.text("workflow_" + rawValue) }
        var symbol: String {
            switch self {
            case .create: "pencil.and.outline"
            case .saved: "tray.full"
            case .install: "arrow.down.app"
            case .publish: "paperplane"
            case .widget: "square.grid.2x2"
            case .icon: "app.badge"
            }
        }
    }

    private enum EditorControl {
        case example, code, preview, apply, save, publish
    }

    private enum Figure {
        case typePicker
        case editor(EditorControl)
        case savedCopy
        case market
        case installation
        case submission
        case widgets
        case appIcons
        case layout
    }

    private struct Step {
        let title: String
        let symbol: String
        let detail: String
        let path: [String]
        let figure: Figure?

        init(_ title: String, _ symbol: String, _ detailKey: String, path: [String] = [], figure: Figure? = nil) {
            self.title = title
            self.symbol = symbol
            self.detail = CustomizationText.text(detailKey)
            self.path = path
            self.figure = figure
        }
    }

    private static let editableModules: [CustomizationModule] = [.home, .newTab, .widget, .platform]
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var topic: Topic
    @State private var module: CustomizationModule

    init(module: CustomizationModule? = nil) {
        let initialModule = module ?? .home
        let canCreate = Self.editableModules.contains(initialModule)
        _module = State(initialValue: canCreate ? initialModule : .home)
        _topic = State(initialValue: canCreate ? .create : .install)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                topicPicker

                VStack(alignment: .leading, spacing: 12) {
                    Text(topic.title)
                        .font(.title2.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)

                    if topic == .create {
                        modulePicker
                    }

                    let workflow = steps
                    VStack(spacing: 0) {
                        ForEach(workflow.indices, id: \.self) { index in
                            stepRow(workflow[index], number: index + 1, isLast: index == workflow.count - 1)
                        }
                    }
                    if topic == .create {
                        formatNotes(for: module, title: text("guide_format"))
                    } else if topic == .install {
                        formatNotes(for: .script, title: CustomizationModule.script.title)
                        formatNotes(for: .webExtension, title: CustomizationModule.webExtension.title)
                    }
                }
            }
            .frame(maxWidth: 600, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity)
        }
        .background(Color.themeGroupedBg.ignoresSafeArea())
        .navigationTitle(text("guide"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var topicPicker: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2)
        return LazyVGrid(columns: columns, spacing: 8) {
            ForEach(Topic.allCases) { item in
                Button { topic = item } label: {
                    Label(item.title, systemImage: item.symbol)
                        .font(.subheadline.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .foregroundStyle(topic == item ? Color.themePrimary : Color.primary)
                        .background(topic == item ? Color.themePrimary.opacity(0.12) : Color.themeCard,
                                    in: RoundedRectangle(cornerRadius: 12))
                        .contentShape(RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(topic == item ? .isSelected : [])
                .accessibilityIdentifier("customization.guide.topic." + item.id)
            }
        }
    }

    private var modulePicker: some View {
        Menu {
            ForEach(Self.editableModules) { item in
                Button { module = item } label: {
                    Label(item.title, systemImage: module == item ? "checkmark" : item.symbol)
                }
                .accessibilityIdentifier("customization.guide.module." + item.id)
            }
        } label: {
            HStack(spacing: 8) {
                Label(module.title, systemImage: module.symbol)
                Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .foregroundStyle(Color.themePrimary)
            .background(Color.themeCard, in: RoundedRectangle(cornerRadius: 12))
        }
        .accessibilityIdentifier("customization.guide.module")
    }

    private func stepRow(_ step: Step, number: Int, isLast: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(number.formatted())
                .font(.footnote.weight(.semibold).monospacedDigit())
                .foregroundStyle(Color.themePrimary)
                .frame(width: 30, height: 30)
                .background(Color.themeCard, in: Circle())
                .overlay { Circle().strokeBorder(Color.themePrimary.opacity(0.32)) }
                .padding(.top, 13)

            VStack(alignment: .leading, spacing: 7) {
                Label(step.title, systemImage: step.symbol)
                    .font(.headline)
                    .labelStyle(GuideStepLabelStyle())
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(step.detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !step.path.isEmpty {
                    Text(step.path.joined(separator: "  ›  "))
                        .font(.footnote.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(Color.themeGroupedBg, in: RoundedRectangle(cornerRadius: 7))
                }
                if let figure = step.figure {
                    illustration(figure)
                        .padding(.top, 4)
                        .accessibilityHidden(true)
                    if case .editor(.code) = figure, module == .home {
                        Text(text("workflow_home_practice"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.themeCard, in: RoundedRectangle(cornerRadius: 15))
        }
        .padding(.bottom, isLast ? 0 : 10)
        .background(alignment: .leading) {
            GeometryReader { geometry in
                Path { path in
                    let x = layoutDirection == .leftToRight ? 15 : geometry.size.width - 15
                    path.move(to: CGPoint(x: x, y: number == 1 ? 28 : 0))
                    path.addLine(to: CGPoint(x: x, y: isLast ? 28 : geometry.size.height))
                }
                .stroke(Color.themePrimary.opacity(0.42), lineWidth: 1.5)
            }
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func illustration(_ figure: Figure) -> some View {
        switch figure {
        case .layout:
            illustrationWindow(text(module == .home ? "home_cfg_title" : "layout_new_tab")) {
                illustrationControl(text(module == .home ? "layout_section_favorites" : "layout_section_clock"),
                                    "checkmark.square.fill", active: true)
                illustrationControl(text("layout_help"), "arrow.up.arrow.down")
                illustrationControl(text("home_cfg_reset"), "arrow.counterclockwise")
            }
        case .typePicker:
            illustrationWindow(text("title")) {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 5) {
                    ForEach(Self.editableModules) { item in
                        illustrationControl(item.title, item.symbol, active: item == module)
                    }
                }
            }
        case .editor(let focus):
            let module = topic == .widget ? .widget : module
            illustrationWindow(module.title) {
                HStack(spacing: 5) {
                    Image(systemName: module.isLanding ? "magnifyingglass" : module.symbol)
                    Text(module.isLanding ? AppLocalization.string("search_placeholder") : module.title)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    if module.isLanding {
                        illustrationControl("", "arrow.up.left.and.arrow.down.right", active: focus == .preview)
                            .fixedSize()
                    }
                }
                .foregroundStyle(.secondary)
                .padding(6)
                .background(Color.themeCard, in: RoundedRectangle(cornerRadius: 7))

                if focus == .example || focus == .code || focus == .save {
                    let columns = dynamicTypeSize.isAccessibilitySize ? 3 : (module.supportsSavedCopies ? 6 : 5)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: columns), spacing: 4) {
                        illustrationTool(AppLocalization.string("example"), "lightbulb", active: focus == .example)
                        illustrationTool(text("dock_saved"), "tray.full")
                        if module.supportsSavedCopies {
                            illustrationTool(text("dock_save"), "plus.square.on.square", active: focus == .save)
                        }
                        illustrationTool(text("dock_prompt"), "AI")
                        illustrationTool(text("dock_code"), "chevron.left.forwardslash.chevron.right", active: focus == .code)
                        illustrationTool(text("dock_more"), "ellipsis.circle")
                    }
                } else if focus != .preview {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 5) { illustrationEditorActions(for: module, focus: focus) }
                        VStack(spacing: 5) { illustrationEditorActions(for: module, focus: focus) }
                    }
                }
            }
        case .savedCopy:
            illustrationWindow(text("dock_saved")) {
                HStack(spacing: 5) {
                    illustrationControl(text("workflow_example_name"), "house")
                    illustrationControl(text("apply"), "checkmark", active: true).fixedSize()
                }
            }
        case .market:
            illustrationWindow(text("market_title")) {
                illustrationControl(text("workflow_example_name"), "house")
                illustrationControl(text("workflow_install_in_soulo"), "arrow.down.app", active: true)
            }
        case .installation:
            illustrationWindow(text("review_install")) {
                illustrationControl(text("workflow_example_name"), "house")
                illustrationControl(text("market_install"), "arrow.down.circle", active: true)
            }
        case .submission:
            illustrationWindow(text("market_publish_title")) {
                illustrationControl(text("market_publish_info"), "doc.text")
                illustrationControl(text("market_submit_button"), "checkmark.seal", active: true)
            }
        case .widgets:
            illustrationWindow(AppLocalization.string("home_screen")) {
                illustrationControl(AppLocalization.string("edit"), "pencil")
                illustrationControl(text("workflow_add_widget_button"), "plus.square", active: true)
            }
        case .appIcons:
            illustrationWindow(text("icon")) {
                HStack(spacing: 6) {
                    ForEach([SouloAppIconStyle.soulo, .dark, .portrait]) { style in
                        VStack(spacing: 4) {
                            Image(style.previewAssetName)
                                .resizable().scaledToFit()
                                .frame(width: 31, height: 31)
                                .clipShape(RoundedRectangle(cornerRadius: 7))
                            Text(style.title).lineLimit(1)
                        }
                        .padding(4)
                        .frame(maxWidth: .infinity)
                        .background(style == .dark ? Color.themePrimary.opacity(0.15) : Color.themeCard,
                                    in: RoundedRectangle(cornerRadius: 7))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func illustrationEditorActions(for module: CustomizationModule, focus: EditorControl) -> some View {
        illustrationControl(text("market_publish"), "paperplane", active: focus == .publish)
        illustrationControl(text(module == .platform ? "import_platforms" : "apply"),
                            module == .platform ? "plus" : "checkmark", active: focus == .apply)
    }

    private func illustrationWindow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 6) {
            Text(title).fontWeight(.semibold)
            Divider()
            content()
        }
        .font(.caption2)
        .padding(8)
        .frame(maxWidth: .infinity)
        .background(Color.themeGroupedBg, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08)) }
    }

    private func illustrationControl(_ title: String, _ icon: String, active: Bool = false) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).fontWeight(.semibold)
            if !title.isEmpty { Text(title).fixedSize(horizontal: false, vertical: true) }
        }
        .foregroundStyle(active ? Color.themePrimary : .secondary)
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, minHeight: 28)
        .background(active ? Color.themePrimary.opacity(0.13) : Color.themeCard, in: RoundedRectangle(cornerRadius: 6))
        .overlay { if active { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.themePrimary.opacity(0.7)) } }
    }

    private func illustrationTool(_ title: String, _ symbol: String, active: Bool = false) -> some View {
        VStack(spacing: 3) {
            Group {
                if symbol == "AI" { Text("AI").monospaced() }
                else { Image(systemName: symbol) }
            }
            .fontWeight(.semibold)
            Text(title)
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(active ? Color.themePrimary : .secondary)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, minHeight: 40)
        .background(active ? Color.themePrimary.opacity(0.13) : Color.themeCard, in: RoundedRectangle(cornerRadius: 6))
        .overlay { if active { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.themePrimary.opacity(0.7)) } }
    }

    private func formatNotes(for module: CustomizationModule, title: String) -> some View {
        DisclosureGroup {
            Text(text("guide_" + module.rawValue + "_format"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
        } label: {
            Label(title, systemImage: module.isLanding ? "doc.text" : module.symbol)
                .font(.subheadline.weight(.semibold))
        }
        .tint(Color.themePrimary)
        .padding(14)
        .background(Color.themeCard, in: RoundedRectangle(cornerRadius: 15))
    }

    private func text(_ key: String) -> String { CustomizationText.text(key) }

    private var steps: [Step] {
        switch topic {
        case .create:
            let action = text(module == .platform ? "import_platforms" : "apply")
            let create = [
                Step(text("workflow_pick_type"), module.symbol, "guide_" + module.rawValue + "_summary",
                     path: [text("title"), module.title], figure: .typePicker),
                Step(text("workflow_starting_point"), "lightbulb", "workflow_starting_point_detail",
                     figure: .editor(.example)),
                Step(text("workflow_edit_source"), "chevron.left.forwardslash.chevron.right", "workflow_edit_source_detail",
                     path: [text("dock_code"), AppLocalization.string("done")], figure: .editor(.code)),
                Step(text("workflow_check_preview"), "eye", "workflow_preview_" + module.rawValue,
                     figure: module.isLanding ? .editor(.preview) : nil),
                Step(action, module == .platform ? "plus" : "checkmark", "workflow_apply_" + module.rawValue,
                     figure: .editor(.apply))
            ]
            if module.isLanding {
                return create + [Step(text("workflow_adjust_layout"), "slider.horizontal.3",
                                      "workflow_adjust_layout_detail", figure: .layout)]
            }
            return create
        case .saved:
            return [
                Step(text("save_copy"), "plus.square.on.square", "workflow_save_detail", figure: .editor(.save)),
                Step(text("workflow_open_saved"), "tray.full", "workflow_open_saved_detail", figure: .savedCopy),
                Step(text("workflow_share_source"), "square.and.arrow.up", "workflow_share_source_detail",
                     path: [text("dock_more"), AppLocalization.string("share")]),
                Step(text("market_installed_section"), "arrow.up.circle", "workflow_manage_installed_detail", path: [text("dock_saved")]),
                Step(text("restore"), "arrow.counterclockwise", "workflow_restore_detail", path: [text("dock_more"), text("restore")])
            ]
        case .install:
            return [
                Step(text("market_browse"), "safari", "workflow_browse_detail", path: [text("title"), text("market_browse")]),
                Step(text("workflow_open_install"), "arrow.down.app", "workflow_open_install_detail", figure: .market),
                Step(text("workflow_review_work"), "checkmark.shield", "workflow_review_work_detail"),
                Step(text("market_install"), "arrow.down.circle", "workflow_install_finish_detail", figure: .installation)
            ]
        case .publish:
            return [
                Step(text("market_publish"), "paperplane", "workflow_publish_start_detail", figure: .editor(.publish)),
                Step(text("market_publish_info"), "photo.on.rectangle", "workflow_publish_info_detail"),
                Step(text("market_submit_button"), "checkmark.seal", "workflow_submit_detail", figure: .submission),
                Step(text("market_my_submissions"), "list.bullet.rectangle", "workflow_submissions_detail",
                     path: [text("title"), text("market_my_submissions")]),
                Step(text("market_new_version"), "arrow.up.circle", "workflow_update_detail", path: [text("market_my_submissions"), text("market_new_version")])
            ]
        case .widget:
            return [
                Step(text("workflow_prepare_widget"), "square.grid.2x2", "workflow_prepare_widget_detail", path: [text("title"), CustomizationModule.widget.title]),
                Step(text("apply"), "checkmark", "workflow_apply_widget_detail"),
                Step(text("workflow_home_widgets"), "plus.rectangle.on.rectangle", "workflow_home_widgets_detail", figure: .widgets),
                Step(text("widget_gallery_title"), "apps.iphone", "workflow_widget_finish_detail")
            ]
        case .icon:
            return [
                Step(text("icon"), "app.badge", "workflow_icon_open_detail", path: [text("title"), text("icon")]),
                Step(text("workflow_choose_icon"), "checkmark.circle", "workflow_icon_apply_detail", figure: .appIcons),
                Step(text("icon_restore_default"), "arrow.counterclockwise", "workflow_icon_restore_detail")
            ]
        }
    }
}

private struct GuideStepLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            configuration.icon
                .foregroundStyle(Color.themePrimary)
                .accessibilityHidden(true)
            configuration.title
        }
    }
}
