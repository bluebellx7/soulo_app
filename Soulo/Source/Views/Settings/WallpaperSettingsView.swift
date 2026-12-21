import SwiftUI
import PhotosUI

@MainActor
struct WallpaperSettingsView: View {
    private enum Group: String {
        case sources, effects, refresh, appearance, favorites, discover, bing, gradient, photo, solid
    }

    @ObservedObject var wallpaperManager = WallpaperManager.shared
    var showsFavoritesOnly = false
    @AppStorage("fav_section_collapsed") private var isFavCollapsed = false
    @AppStorage("wallpaper_collapsed_sections") private var collapsedSections = ""
    
    @Environment(\.colorScheme) private var colorScheme
    @State private var editingAppearance: WallpaperAppearance = .light
    @State private var removingPhoto: WallpaperAppearance?
    @State private var removalRevision = 0
    @State private var photoPreviews: [WallpaperAppearance: UIImage] = [:]
    @State private var photoTask: Task<Void, Never>?
    @State private var photoError: String?
    @State private var isSavingPhoto = false
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var searchText = ""

    // Fullscreen state
    @State private var fullScreenContext: FullScreenContext? = nil
    @State private var wallpaperToDelete: RemoteWallpaper? = nil
    @State private var showDeleteConfirm = false

    let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        List {
            if !showsFavoritesOnly {
                collapsibleSection(.sources, title: LText("wallpaper_source"), symbol: HomeToolbarAction.wallpaper.listSymbol) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(WallpaperSource.allCases, id: \.self) { src in sourceTile(src) }
                        }.padding(.vertical, 10).padding(.horizontal, 4)
                    }.accessibilityIdentifier("wallpaper.sources")
                    .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                }

                imageEffectsSection
                if wallpaperManager.source.isRemote {
                    autoRefreshSection
                } else {
                    appearanceSection
                }
            }
            // Storage management can reach favorites without changing the source.
            if (showsFavoritesOnly || wallpaperManager.source.isRemote) && !wallpaperManager.favorites.isEmpty {
                collapsibleSection(
                    .favorites,
                    title: "\(LText("wallpaper_favorites")) (\(wallpaperManager.favorites.count))",
                    symbol: "heart.fill",
                    tint: .pink
                ) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(wallpaperManager.favorites) { wall in wallpaperTile(wall, fromFavorites: true) }
                        }
                        .padding(.vertical, 8)
                    }
                }
            }

            if showsFavoritesOnly {
                if wallpaperManager.favorites.isEmpty {
                    CompatibleUnavailableView(LText("wallpaper_favorites"), systemImage: "heart")
                }
            } else {
                sourceOptions
            }
        }
        .navigationTitle(LText(showsFavoritesOnly ? "wallpaper_favorites" : "settings_wallpaper"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { editingAppearance = WallpaperAppearance(colorScheme) }
        .task(id: wallpaperManager.source) { if !showsFavoritesOnly { await wallpaperManager.ensureCandidatesLoaded() } }
        .task(id: "\(wallpaperManager.source.rawValue)-\(wallpaperManager.customPhotoRevision)") {
            guard !showsFavoritesOnly else { return }
            for appearance in WallpaperAppearance.allCases {
                let pixels = wallpaperManager.source == .photo ? CGSize(width: 900, height: 1200) : CGSize(width: 240, height: 180)
                let image = await wallpaperManager.customPhotoPreview(for: appearance, targetPixels: pixels)
                guard !Task.isCancelled else { return }
                photoPreviews[appearance] = image
            }
        }
        .onDisappear { photoTask?.cancel() }
        .alert(LText("wallpaper_load_error"), isPresented: Binding(
            get: { photoError != nil }, set: { if !$0 { photoError = nil } }
        )) { Button(ToolText.text("done")) { photoError = nil } } message: { Text(photoError ?? "") }
        .fullScreenCover(item: $fullScreenContext) { ctx in
            FullScreenWallpaperView(
                wallpapers: ctx.wallpapers,
                initialSelection: ctx.initialSelection,
                wallpaperManager: wallpaperManager
            )
        }
        .alert(LText("wallpaper_delete_title"), isPresented: $showDeleteConfirm) {
            Button(LText("wallpaper_delete_confirm"), role: .destructive) {
                if let wall = wallpaperToDelete {
                    wallpaperManager.blockWallpaper(wall)
                    wallpaperToDelete = nil
                }
            }
            Button(LText("cancel"), role: .cancel) { wallpaperToDelete = nil }
        } message: {
            Text(LText("wallpaper_delete_msg"))
        }
    }

    @ViewBuilder
    private func collapsibleSection<Content: View>(
        _ group: Group,
        title: String,
        symbol: String,
        tint: Color = .secondary,
        footnote: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let collapsed = group == .favorites
            ? isFavCollapsed
            : collapsedSections.split(separator: ",").contains(Substring(group.rawValue))
        let header = Button {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                if group == .favorites {
                    isFavCollapsed.toggle()
                } else {
                    var keys = Set(collapsedSections.split(separator: ",").map(String.init))
                    if keys.remove(group.rawValue) == nil { keys.insert(group.rawValue) }
                    collapsedSections = keys.sorted().joined(separator: ",")
                }
            }
        } label: {
            HStack {
                Label(title, systemImage: symbol)
                    .foregroundStyle(tint)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .rotationEffect(.degrees(collapsed ? 0 : 90))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 4)
            .frame(minHeight: collapsed ? 44 : 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("wallpaper.section.\(group.rawValue)")

        if collapsed {
            header
                .listRowInsets(EdgeInsets(top: 2, leading: 20, bottom: 2, trailing: 20))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        } else {
            Section {
                content()
            } header: {
                header
            } footer: {
                if let footnote { Text(footnote) }
            }
        }
    }

    private var imageEffectsSection: some View {
        collapsibleSection(.effects, title: FeatureText.text("wallpaper_effects"), symbol: "slider.horizontal.3") {
            if wallpaperManager.source.isRemote || wallpaperManager.source == .photo {
                photoEffects
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(ToolText.text("wallpaper_grain_amount"))
                    Spacer()
                    Text(wallpaperManager.grainAmount, format: .percent.precision(.fractionLength(0)))
                        .foregroundStyle(.secondary).monospacedDigit()
                }
                Slider(value: $wallpaperManager.grainAmount, in: 0...1)
                    .accessibilityLabel(ToolText.text("wallpaper_grain_amount"))
                    .accessibilityIdentifier("wallpaper.grain-amount")
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private var photoEffects: some View {
        Toggle(ToolText.text("wallpaper_image_overlay"), isOn: $wallpaperManager.imageOverlayEnabled)
            .accessibilityIdentifier("wallpaper.image-overlay")
        if wallpaperManager.imageOverlayEnabled {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(ToolText.text("wallpaper_overlay_amount"))
                    Spacer()
                    Text(wallpaperManager.imageOverlayAmount, format: .percent.precision(.fractionLength(0)))
                        .foregroundStyle(.secondary).monospacedDigit()
                }
                Slider(value: $wallpaperManager.imageOverlayAmount, in: 0...1)
                    .accessibilityLabel(ToolText.text("wallpaper_overlay_amount"))
                    .accessibilityIdentifier("wallpaper.overlay-amount")
            }.padding(.vertical, 4)
        }
        Toggle(ToolText.text("wallpaper_image_blur"), isOn: $wallpaperManager.imageBlurEnabled)
            .accessibilityIdentifier("wallpaper.image-blur")
        if wallpaperManager.imageBlurEnabled {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(ToolText.text("wallpaper_blur_amount"))
                    Spacer()
                    Text(wallpaperManager.imageBlurAmount, format: .percent.precision(.fractionLength(0)))
                        .foregroundStyle(.secondary).monospacedDigit()
                }
                Slider(value: $wallpaperManager.imageBlurAmount, in: 0...1)
                    .accessibilityLabel(ToolText.text("wallpaper_blur_amount"))
                    .accessibilityIdentifier("wallpaper.blur-amount")
            }.padding(.vertical, 4)
        }
    }

    private var autoRefreshSection: some View {
        collapsibleSection(.refresh, title: LText("wallpaper_auto_refresh_header"), symbol: "clock.arrow.2.circlepath") {
            Picker(LText("wallpaper_auto_refresh"), selection: $wallpaperManager.autoRefreshInterval) {
                ForEach(WallpaperRefreshInterval.allCases, id: \.self) { interval in
                    Text(interval.localizedName).tag(interval)
                }
            }

            Toggle(
                LText("wallpaper_only_favorites"),
                isOn: $wallpaperManager.onlyUseFavoriteWallpapers
            )
            .disabled(wallpaperManager.favorites.isEmpty)
            .accessibilityIdentifier("wallpaper.only-favorites")
            Text(LText("wallpaper_only_favorites_desc"))
                .font(.caption)
                .foregroundStyle(.secondary)

            if !wallpaperManager.onlyUseFavoriteWallpapers {
                Toggle(LText("wallpaper_random_sources"), isOn: $wallpaperManager.autoRandomizeRemoteSources)
                    .accessibilityIdentifier("wallpaper.randomSources")

                if wallpaperManager.autoRandomizeRemoteSources {
                    ForEach([WallpaperSource.pexels, .pixabay, .bing], id: \.self) { src in
                        Toggle(src.localizedName, isOn: Binding(
                            get: { wallpaperManager.autoRemoteSources.contains(src) },
                            set: { wallpaperManager.setAutoRemoteSource(src, enabled: $0) }
                        ))
                    }
                    Text(LText("wallpaper_random_sources_desc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Toggle(LText("wallpaper_random_topics"), isOn: $wallpaperManager.autoRandomizeTopics)
            }
            Text(LText("wallpaper_auto_refresh_desc"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Components
    private var searchBarView: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(LText("wallpaper_search_placeholder"), text: $searchText)
                .submitLabel(.search)
                .onSubmit { performSearch() }
                .accessibilityIdentifier("wallpaper.discover.search")
            if !searchText.isEmpty {
                Button { searchText = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }.padding(8).background(Color(uiColor: .secondarySystemFill)).cornerRadius(10)
    }

    private var vibeTagsCloud: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(wallpaperManager.vibeTags, id: \.self) { tag in
                    vibeTag(tag)
                }
            }
            .padding(.horizontal, 2)
        }
        .accessibilityIdentifier("wallpaper.discover.tags")
    }

    private func vibeTag(_ tag: String) -> some View {
        let title = WallpaperVibePreset.displayTitle(for: tag)
        let isSelected = wallpaperManager.searchTopic.caseInsensitiveCompare(tag) == .orderedSame
        let select = {
            searchText = title
            performSearch(query: tag)
            HapticsManager.selection()
        }
        let delete = { withAnimation { wallpaperManager.removeVibeTag(tag) } }

        return vibeTagLabel(title, isSelected: isSelected)
            .overlay {
                WallpaperItemInteraction(onTap: select) { size in
                    UIContextMenuConfiguration(identifier: tag as NSString) {
                        let preview = UIHostingController(rootView: vibeTagLabel(title, isSelected: isSelected)
                            .environment(\.colorScheme, colorScheme))
                        preview.preferredContentSize = size
                        preview.view.backgroundColor = .clear
                        return preview
                    } actionProvider: { _ in
                        UIMenu(children: [
                            UIAction(title: LText("delete"), image: UIImage(systemName: "trash"),
                                     attributes: .destructive) { _ in delete() }
                        ])
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityLabel(title)
            .accessibilityIdentifier("wallpaper.vibe.\(tag)")
            .accessibilityAction { select() }
            .accessibilityAction(named: Text(LText("delete"))) { delete() }
    }

    private func vibeTagLabel(_ tag: String, isSelected: Bool) -> some View {
        HStack(spacing: 4) {
            Text(tag).font(.footnote.weight(isSelected ? .bold : .medium))
            if isSelected { Image(systemName: "checkmark").font(.caption2.weight(.bold)) }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 32)
        .background(isSelected ? Color.themePrimary : Color(uiColor: .tertiarySystemFill), in: Capsule())
        .foregroundStyle(isSelected ? .white : .primary)
        .fixedSize()
    }

    private func sourceTile(_ src: WallpaperSource) -> some View {
        let selected = wallpaperManager.source == src
        let shape = RoundedRectangle(cornerRadius: 12)
        return Button {
            HapticsManager.selection()
            Task { await wallpaperManager.selectSource(src) }
        } label: {
            VStack(spacing: 8) {
                sourceSample(src, appearance: wallpaperManager.source.isRemote ? WallpaperAppearance(colorScheme) : editingAppearance)
                    .frame(width: 70, height: 60)
                    .clipShape(shape)
                    .overlay { shape.strokeBorder(selected ? Color.themePrimary : Color.primary.opacity(0.12), lineWidth: selected ? 2 : 0.5) }
                    .accessibilityHidden(true)
                Text(src.localizedName).font(.system(size: 10, weight: selected ? .bold : .medium)).foregroundStyle(selected ? .primary : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("wallpaper.source.\(src.rawValue)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .task { await wallpaperManager.loadSourcePreview(for: src) }
    }

    private func sourceSample(_ source: WallpaperSource, appearance: WallpaperAppearance) -> some View {
        let image = source == .photo ? photoPreviews[appearance] : wallpaperManager.sourcePreviewImage(for: source)
        return WallpaperSourceSample(source: source, appearance: appearance, image: image,
            gradient: wallpaperManager.gradient(for: appearance), solidColor: wallpaperManager.solidColor(for: appearance),
            overlayOpacity: wallpaperManager.imageOverlayEnabled ? wallpaperManager.imageOverlayAmount : 0,
            blurRadius: wallpaperManager.imageBlurEnabled ? CGFloat(wallpaperManager.imageBlurAmount * 30) : 0,
            grainAmount: wallpaperManager.grainAmount,
            placeholderSymbol: sourceIcon(source))
    }

    @ViewBuilder
    private var sourceOptions: some View {
        switch wallpaperManager.source {
        case .gradient: gradientSection
        case .bing:     bingSection
        case .pexels:   remoteGridSection { await wallpaperManager.searchPexels(query: remoteRefreshQuery) }
        case .pixabay:  remoteGridSection { await wallpaperManager.searchPixabay(query: remoteRefreshQuery) }
        case .photo:    photoSection
        case .solid:    solidSection
        }
    }

    private func remoteGridSection(fetchAction: @escaping () async -> Void) -> some View {
        collapsibleSection(.discover, title: LText("wallpaper_discover"), symbol: "sparkles") {
            VStack(alignment: .leading, spacing: 10) {
                searchBarView
                if !wallpaperManager.vibeTags.isEmpty { vibeTagsCloud }
            }
            .padding(.vertical, 4)
            HStack {
                Text(LText("wallpaper_current_vibe")).font(.system(size: 12, weight: .bold)).foregroundStyle(.secondary)
                Text(WallpaperVibePreset.displayTitle(for: wallpaperManager.searchTopic))
                    .font(.system(size: 12, weight: .bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.themePrimary.opacity(0.2))
                    .foregroundStyle(Color.themePrimary)
                    .cornerRadius(4)
                Spacer()
                if wallpaperManager.networkLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Button { Task { await fetchAction() } } label: {
                        Image(systemName: "arrow.clockwise").font(.system(size: 14, weight: .semibold))
                    }.buttonStyle(.plain)
                }
            }.padding(.top, 4)
            HStack(spacing: 12) {
                ToolIllustration(scene: .wallpaperHold, height: 78)
                    .frame(width: 104)
                Text(FeatureText.text("wallpaper_hold_illustrated_hint"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("gesture-guide.IllustrationWallpaperHold")
            }
            .listRowSeparator(.hidden, edges: .bottom)
            if !wallpaperManager.lastRemoteError.isEmpty {
                Label(wallpaperManager.lastRemoteError, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !wallpaperManager.networkLoading && wallpaperManager.lastRemoteError.isEmpty
                && wallpaperManager.candidateWallpapers.isEmpty {
                Text(LText("no_results"))
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            }
            LazyVGrid(columns: columns, spacing: 12) { ForEach(wallpaperManager.candidateWallpapers) { wall in wallpaperTile(wall) } }.padding(.vertical, 8)
        }
    }

    private var bingSection: some View {
        collapsibleSection(.bing, title: LText("wallpaper_bing"), symbol: "globe.americas.fill") {
            HStack {
                Spacer()
                Button { Task { await wallpaperManager.fetchBingWallpaper(random: true) } } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 14, weight: .semibold))
                }
            }
            if !wallpaperManager.lastRemoteError.isEmpty {
                Label(wallpaperManager.lastRemoteError, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let wall = wallpaperManager.candidateWallpapers.first { wallpaperTile(wall, isLarge: true) }
        }
    }

    private var appearanceSection: some View {
        collapsibleSection(
            .appearance,
            title: LText("appearance"),
            symbol: "circle.lefthalf.filled",
            footnote: ToolText.text("wallpaper_appearance_hint")
        ) {
            HStack(spacing: 12) {
                ForEach(WallpaperAppearance.allCases) { appearance in
                    Button {
                        editingAppearance = appearance
                        selectedPhoto = nil
                        HapticsManager.selection()
                    } label: {
                        VStack(alignment: .leading, spacing: 10) {
                            appearanceSample(appearance)
                                .frame(height: 76)
                                .frame(maxWidth: .infinity)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                            HStack(spacing: 6) {
                                Label(appearance.localizedName, systemImage: appearance == .light ? "sun.max" : "moon")
                                Spacer(minLength: 0)
                                if editingAppearance == appearance { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.themePrimary) }
                            }
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        }
                        .padding(12)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(editingAppearance == appearance ? Color.themePrimary : Color.primary.opacity(0.1), lineWidth: editingAppearance == appearance ? 2 : 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("wallpaper.appearance." + appearance.rawValue)
                    .accessibilityAddTraits(editingAppearance == appearance ? .isSelected : [])
                }
            }
            .listRowInsets(EdgeInsets(top: 6, leading: 2, bottom: 6, trailing: 2))
            .listRowBackground(Color.clear)
        }
    }

    private func appearanceSample(_ appearance: WallpaperAppearance) -> some View {
        sourceSample(wallpaperManager.source, appearance: appearance)
    }

    private var gradientSection: some View {
        collapsibleSection(.gradient, title: editingAppearance.localizedName, symbol: "paintpalette.fill") {
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(GradientPreset.presets) { preset in
                    let selected = wallpaperManager.gradientID(for: editingAppearance) == preset.id
                    Button { wallpaperManager.setGradient(preset.id, for: editingAppearance); HapticsManager.light() } label: {
                        ZStack {
                            LinearGradient(colors: preset.colors, startPoint: preset.startPoint, endPoint: preset.endPoint)
                                .frame(height: 80).clipShape(RoundedRectangle(cornerRadius: 12))
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected ? Color.themePrimary : .clear, lineWidth: 3))
                            if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(.white).font(.headline) }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("wallpaper.gradient.\(preset.id)")
                    .accessibilityLabel(preset.id)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }.padding(.vertical, 4)
        }
    }

    private var photoSection: some View {
        let choosePhotoTitle = LText("wallpaper_choose_photo")
        let savingPhoto = isSavingPhoto
        return collapsibleSection(.photo, title: editingAppearance.localizedName, symbol: "photo.on.rectangle") {
            PhotosPicker(selection: $selectedPhoto, matching: .images) {
                HStack {
                    Label(choosePhotoTitle, systemImage: "photo.on.rectangle")
                    Spacer()
                    if savingPhoto { ProgressView() }
                }
            }
            .disabled(isSavingPhoto)
            .onCompatibleChange(of: selectedPhoto) { _, item in
                guard let item else { return }
                let appearance = editingAppearance
                photoTask?.cancel()
                isSavingPhoto = true
                photoTask = Task {
                    defer { isSavingPhoto = false }
                    do {
                        guard let data = try await item.loadTransferable(type: Data.self) else { throw WebResourceDownloadError.invalidImage }
                        try Task.checkCancellation()
                        try await wallpaperManager.saveCustomPhoto(data, for: appearance)
                    } catch is CancellationError { }
                    catch { photoError = error.localizedDescription }
                }
            }
            if let image = photoPreviews[editingAppearance] {
                Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 280)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                Button(role: .destructive) {
                    removalRevision = wallpaperManager.customPhotoRevision
                    removingPhoto = editingAppearance
                } label: {
                    Label(LText("delete"), systemImage: "trash")
                }
                .disabled(isSavingPhoto)
                .accessibilityIdentifier("wallpaper.photo.delete")
                .confirmationDialog(LText("delete"), isPresented: Binding(
                    get: { removingPhoto != nil }, set: { if !$0 { removingPhoto = nil } }
                ), titleVisibility: .visible, presenting: removingPhoto) { slot in
                    Button(LText("delete"), role: .destructive) {
                        do {
                            guard removalRevision == wallpaperManager.customPhotoRevision else { throw CloudDataError.conflict }
                            try wallpaperManager.removeCustomPhoto(for: slot)
                            photoPreviews[slot] = nil
                            selectedPhoto = nil
                        } catch { photoError = LText("save_failed") }
                    }
                    Button(LText("cancel"), role: .cancel) { }
                } message: { slot in
                    Text(CloudDeletionNotice.message(slot.localizedName + " · " + LText("wallpaper_custom"), for: .wallpapers))
                }
            }
        }
    }

    private var solidSection: some View {
        collapsibleSection(.solid, title: editingAppearance.localizedName, symbol: "circle.fill") {
            ColorPicker(LText("wallpaper_color"), selection: Binding(get: { Color(hex: wallpaperManager.solidColor(for: editingAppearance)) }, set: { color in
                let uiColor = UIColor(color)
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
                guard uiColor.getRed(&r, green: &g, blue: &b, alpha: nil) else { return }
                wallpaperManager.setSolidColor(String(format: "#%02X%02X%02X", Int((r*255).rounded()), Int((g*255).rounded()), Int((b*255).rounded())), for: editingAppearance)
            }), supportsOpacity: false)
            .accessibilityIdentifier("wallpaper.color")
        }
    }

    private func wallpaperTile(
        _ wall: RemoteWallpaper,
        isLarge: Bool = false,
        fromFavorites: Bool = false
    ) -> some View {
        let isFavorite = wallpaperManager.favorites.contains { $0.id == wall.id }
        let favoriteLabel = LText(isFavorite ? "accessibility_remove_favorite" : "accessibility_add_favorite")
        let open = {
            HapticsManager.light()
            fullScreenContext = FullScreenContext(
                wallpapers: fromFavorites ? wallpaperManager.favorites : wallpaperManager.candidateWallpapers,
                initialSelection: wall.id
            )
        }
        let toggleFavorite = { wallpaperManager.toggleFavorite(wall) }
        let delete = {
            wallpaperToDelete = wall
            showDeleteConfirm = true
        }
        let cornerRadius: CGFloat = fromFavorites ? 10 : 12

        return wallpaperThumbnail(wall, height: isLarge ? 200 : 120, cornerRadius: cornerRadius)
            .frame(width: fromFavorites ? 80 : nil)
            .overlay(alignment: .topTrailing) {
                if isFavorite {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(.black.opacity(0.48), in: Circle())
                        .padding(6)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .overlay {
                WallpaperItemInteraction(onTap: open) { _ in
                    UIContextMenuConfiguration(identifier: wall.id as NSString) {
                        let preview = UIHostingController(
                            rootView: wallpaperThumbnail(wall, height: 216, cornerRadius: 12)
                                .frame(width: 160)
                                .environment(\.colorScheme, colorScheme)
                        )
                        preview.preferredContentSize = CGSize(width: 160, height: 216)
                        preview.view.backgroundColor = .clear
                        return preview
                    } actionProvider: { _ in
                        var actions = [
                            UIAction(
                                title: favoriteLabel,
                                image: UIImage(systemName: isFavorite ? "heart.slash" : "heart")
                            ) { _ in toggleFavorite() }
                        ]
                        if !fromFavorites {
                            actions.append(UIAction(
                                title: LText("delete"),
                                image: UIImage(systemName: "trash"),
                                attributes: .destructive
                            ) { _ in delete() })
                        }
                        return UIMenu(children: actions)
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("\(wall.topic), \(wall.source)")
            .accessibilityIdentifier("wallpaper.\(fromFavorites ? "favorite" : "gallery").\(wall.id)")
            .accessibilityValue(isFavorite ? LText("wallpaper_favorites") : "")
            .accessibilityHint(LText("accessibility_wallpaper_open_hint"))
            .accessibilityAction { open() }
            .accessibilityAction(named: Text(favoriteLabel)) { toggleFavorite() }
            .accessibilityActions {
                if !fromFavorites {
                    Button(LText("delete"), action: delete)
                }
            }
    }

    private func wallpaperThumbnail(_ wallpaper: RemoteWallpaper, height: CGFloat, cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        return GeometryReader { geometry in
            AsyncImage(url: URL(string: wallpaper.previewURL)) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    Color.gray.opacity(0.1)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipShape(shape)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .frame(height: height)
        .contentShape(shape)
    }

    private var enteredVibeQuery: String {
        WallpaperVibePreset.searchQuery(for: searchText.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private var remoteRefreshQuery: String {
        let query = enteredVibeQuery
        return query.isEmpty ? wallpaperManager.searchTopic : query
    }

    private func performSearch(query: String? = nil) {
        let query = query ?? enteredVibeQuery
        guard !query.isEmpty else { return }
        Task {
            if wallpaperManager.source == .pexels { await wallpaperManager.searchPexels(query: query) }
            else if wallpaperManager.source == .pixabay { await wallpaperManager.searchPixabay(query: query) }
        }
    }

    private func sourceIcon(_ src: WallpaperSource) -> String {
        switch src {
        case .bing:     return "globe.americas.fill"
        case .pexels:   return "camera.fill"
        case .pixabay:  return "photo.on.rectangle"
        case .gradient: return "paintpalette.fill"
        case .photo:    return "person.crop.rectangle"
        case .solid:    return "circle.fill"
        }
    }
}

// Anchor menus to the individual items within the List's composite rows.
private struct WallpaperItemInteraction: UIViewRepresentable {
    let onTap: () -> Void
    let configuration: (CGSize) -> UIContextMenuConfiguration

    func makeCoordinator() -> Coordinator {
        Coordinator(interaction: self)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.accessibilityElementsHidden = true
        view.addInteraction(UIContextMenuInteraction(delegate: context.coordinator))
        view.addGestureRecognizer(UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.open)
        ))
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.interaction = self
    }

    final class Coordinator: NSObject, UIContextMenuInteractionDelegate {
        var interaction: WallpaperItemInteraction

        init(interaction: WallpaperItemInteraction) {
            self.interaction = interaction
        }

        @objc func open() {
            interaction.onTap()
        }

        func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            configurationForMenuAtLocation location: CGPoint
        ) -> UIContextMenuConfiguration? {
            self.interaction.configuration(interaction.view?.bounds.size ?? .zero)
        }
    }
}

// MARK: - FullScreen Context
/// A static miniature of the configured background, with the same image
/// effects as Home. Rendering a tile never changes the app's appearance.
struct WallpaperSourceSample: View {
    let source: WallpaperSource
    let appearance: WallpaperAppearance
    let image: UIImage?
    let gradient: GradientPreset
    let solidColor: String
    let overlayOpacity: Double
    let blurRadius: CGFloat
    var grainAmount = 0.0
    var placeholderSymbol = "photo"

    var body: some View {
        GeometryReader { geometry in
            let scale = min(1, geometry.size.width / max(1, UIScreen.main.bounds.width))
            ZStack {
                switch source {
                case .solid:
                    Color(hex: solidColor)
                case .gradient:
                    DynamicGradientView(colors: gradient.colors, isPaused: true)
                    WallpaperReadabilityScrim(source: source, appearance: appearance, isLight: gradient.isLight, scale: scale)
                default:
                    if let image {
                        WallpaperPhotoLayer(image: image, size: geometry.size, blurRadius: blurRadius * scale)
                        Color.black.opacity(overlayOpacity)
                        if overlayOpacity > 0 {
                            let isLight = image.cgImage.flatMap(WallpaperContrast.ImageSample.init)?
                                .prefersDarkText(overlayAmount: overlayOpacity) ?? false
                            WallpaperReadabilityScrim(source: source, appearance: appearance, isLight: isLight, scale: scale)
                                .opacity(min(1, overlayOpacity / WallpaperContrast.defaultImageOverlayAmount))
                        }
                    } else {
                        Color(uiColor: .secondarySystemFill)
                        Image(systemName: placeholderSymbol).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .overlay { WallpaperGrainOverlay(amount: grainAmount) }
            .clipped()
        }
        .environment(\.colorScheme, appearance == .dark ? .dark : .light)
        // A scaled-to-fill image can retain hit bounds beyond its visual crop.
        // Only the enclosing source/appearance button should receive touches.
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct FullScreenContext: Identifiable {
    let id = UUID()
    let wallpapers: [RemoteWallpaper]
    let initialSelection: String
}

// MARK: - FullScreen Viewer
struct FullScreenWallpaperView: View {
    let wallpapers: [RemoteWallpaper]
    let initialSelection: String
    @ObservedObject var wallpaperManager: WallpaperManager
    @Environment(\.dismiss) private var dismiss

    @State private var selection: String = ""
    @State private var exportPreview: WallpaperExportPreviewModel?

    private var currentWall: RemoteWallpaper? {
        wallpapers.first { $0.id == selection }
    }

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()

            TabView(selection: $selection) {
                ForEach(wallpapers) { wall in
                    WallpaperFullImage(wall: wall, wallpaperManager: wallpaperManager, onDismiss: { dismiss() })
                        .tag(wall.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()

            // Overlays
            VStack {
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(.white, .black.opacity(0.5))
                            .padding()
                    }
                    Spacer()
                }
                Spacer()

                HStack(spacing: 60) {
                    // Apply
                    Button {
                        guard let wall = currentWall else { return }
                        Task {
                            await wallpaperManager.applyWallpaper(wall)
                            HapticsManager.success()
                            dismiss()
                        }
                    } label: {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 50))
                            .foregroundStyle(.white, Color.themePrimary)
                            .shadow(radius: 4)
                    }

                    // Download
                    Button {
                        guard let wall = currentWall else { return }
                        exportPreview = wallpaperManager.exportPreview(for: wall)
                    } label: {
                        Image(systemName: "arrow.down.to.line.circle.fill")
                            .font(.system(size: 50))
                            .foregroundStyle(.white, .black.opacity(0.5))
                            .shadow(radius: 4)
                    }
                    .disabled(currentWall == nil)
                    .accessibilityLabel(LText("wallpaper_download"))
                    .accessibilityIdentifier("wallpaper.download")
                }
                .padding(.bottom, 50)
                .opacity(currentWall != nil ? 1 : 0)
            }
        }
        .sheet(item: $exportPreview) { WallpaperExportPreview(model: $0) }
        .onAppear {
            selection = initialSelection
            // Fallback if initialSelection not found in array
            if currentWall == nil, let first = wallpapers.first {
                selection = first.id
            }
        }
    }

}

// MARK: - Single Wallpaper Full Image (uses HD cache → preview fallback)
private struct WallpaperFullImage: View {
    let wall: RemoteWallpaper
    let wallpaperManager: WallpaperManager
    var onDismiss: () -> Void
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                ZoomableImageSurface(image: Image(uiImage: image), onDismiss: onDismiss)
            } else {
                // Show preview via AsyncImage while loading HD
                AsyncImage(url: URL(string: wall.previewURL)) { phase in
                    if let img = phase.image {
                        ZoomableImageSurface(image: img, onDismiss: onDismiss)
                    } else {
                        ProgressView()
                    }
                }
            }
        }
        .task {
            // Try HD cache first
            if let cached = wallpaperManager.cachedHDImage(for: wall.id) {
                image = cached
                return
            }
            // Try loading HD from URL
            let urlString = wall.url.isEmpty ? wall.previewURL : wall.url
            guard let url = URL(string: urlString) else { return }
            if let (data, _) = try? await URLSession.shared.data(from: url),
               let loaded = UIImage(data: data) {
                image = loaded
            }
            // If HD fails, preview AsyncImage stays visible — no error shown
        }
    }
}


@MainActor
struct WallpaperExportPreview: View {
    @ObservedObject var model: WallpaperExportPreviewModel
    @Environment(\.dismiss) private var dismiss
    @State private var sharing = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color(uiColor: .systemBackground).ignoresSafeArea()
                if let image = model.image {
                    Image(uiImage: image).resizable().scaledToFit()
                        .padding(16)
                        .frame(maxWidth: 900, maxHeight: .infinity)
                        .accessibilityLabel(LText("accessibility_wallpaper_preview"))
                        .accessibilityIdentifier("wallpaper.export.image")
                }
                if model.isLoading { ProgressView().padding(16).background(.ultraThinMaterial, in: Circle()) }
                if model.loadFailed {
                    VStack(spacing: 16) {
                        Label(LText("wallpaper_load_error"), systemImage: "photo.badge.exclamationmark")
                        Button(ToolText.text("retry")) { Task { await model.prepare() } }.buttonStyle(.borderedProminent)
                    }.foregroundStyle(.primary)
                }
            }
            .toolbarBackground(Color(uiColor: .systemBackground), for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .safeAreaInset(edge: .bottom, spacing: 0) { actions }
            .navigationTitle(LText("accessibility_wallpaper_preview"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(ToolText.text("done")) { dismiss() }.disabled(model.isSaving)
                        .accessibilityIdentifier("wallpaper.export.close")
                }
            }
            .sheet(isPresented: $sharing) {
                if let file = model.file { WallpaperExportActivitySheet(file: file) }
            }
            .alert(LText("save_image"), isPresented: Binding(
                get: { model.saveError != nil }, set: { if !$0 { model.saveError = nil } }
            )) { Button(ToolText.text("done")) { model.saveError = nil } } message: { Text(model.saveError ?? "") }
        }
        .task { await model.prepare() }
        .interactiveDismissDisabled(model.isSaving)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var actions: some View {
        VStack(spacing: 12) {
            if model.saved {
                Label(LText("wallpaper_saved"), systemImage: "checkmark.circle.fill")
                    .font(.subheadline).foregroundStyle(.green)
                    .accessibilityIdentifier("wallpaper.export.saved")
            }
            HStack(spacing: 12) {
                Button { sharing = true } label: {
                    Label(LText("share"), systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                }
                .accessibilityIdentifier("wallpaper.export.share")
                Button { Task { await model.saveToPhotos() } } label: {
                    HStack(spacing: 8) {
                        if model.isSaving { ProgressView().tint(.white) }
                        else { Image(systemName: model.saved ? "checkmark" : "square.and.arrow.down") }
                        Text(LText("save_image"))
                    }
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .foregroundStyle(.white)
                    .background(Color.themePrimary, in: Capsule())
                }
                .disabled(model.isSaving || model.saved)
                .accessibilityIdentifier("wallpaper.export.save")
            }
            .font(.body.weight(.semibold))
            .buttonStyle(.plain)
            .disabled(model.file == nil || model.isSaving)
        }
        .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 12)
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial)
    }
}

/// The controller keeps the temporary original alive even if its parent preview closes.
private struct WallpaperExportActivitySheet: UIViewControllerRepresentable {
    let file: WallpaperExportFile
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = RetainedWallpaperActivityController(file: file)
        controller.modalPresentationStyle = .pageSheet
        return controller
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) { }
}

private final class RetainedWallpaperActivityController: UIActivityViewController {
    private let file: WallpaperExportFile
    init(file: WallpaperExportFile) {
        self.file = file
        super.init(activityItems: [file.url], applicationActivities: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
