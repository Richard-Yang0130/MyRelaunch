import AppKit
import SwiftUI

struct RootView: View {
    let model: RelaunchModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let m = model.metrics
        let folder = model.openFolder
        ZStack(alignment: .topLeading) {
            BackgroundView(model: model)
                .opacity(model.appearance)

            ZStack(alignment: .topLeading) {
                Group {
                    if model.isSearching { SearchGrid(model: model) } else { MainGrid(model: model) }
                }
                // No second full-screen blur: de-emphasis is enough behind the
                // folder's own, bounded Liquid Glass panel.
                .opacity(folder == nil ? 1 : 0.32)
                .allowsHitTesting(folder == nil)
                .disabled(folder != nil)
                .accessibilityHidden(folder != nil)

                SearchBar(model: model)
                    .position(x: m.W / 2, y: m.searchY)
                    .opacity(folder == nil ? 1 : 0)
                    .allowsHitTesting(folder == nil)
                    .disabled(folder != nil)
                    .accessibilityHidden(folder != nil)

                if folder == nil && !model.isSearching {
                    PageDots(count: model.pageCount(.main), pager: model.main, onFocusChange: { focused in
                        model.keyboardFocusDidChange(.pageDots, focused: focused)
                    }) {
                        model.setPage($0, ctx: .main)
                    }
                    .position(x: m.W / 2, y: m.dotsY)
                }

                if let folder {
                    FolderOverlay(model: model, folder: folder)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
                }

                DragOverlay(model: model)
            }
            .scaleEffect(reduceMotion ? 1 : 1 + 0.045 * (1 - model.appearance))
            .opacity(model.appearance)
        }
        .frame(width: m.W, height: m.H)
        .onAppear { model.accessibilityReduceMotion = reduceMotion }
        .onChange(of: reduceMotion) { _, value in model.accessibilityReduceMotion = value }
        .alert(
            model.alert?.title ?? L10n.text("app.name"),
            isPresented: Binding(
                get: { model.alert != nil },
                set: { if !$0 { model.dismissAlert() } }
            ),
            presenting: model.alert
        ) { content in
            if content.retryApplication != nil {
                Button(L10n.text("action.retry")) { model.retryFailedLaunch() }
            }
            Button(L10n.text("action.ok")) { model.dismissAlert() }
        } message: { content in
            Text(content.message)
        }
    }
}

// MARK: Background

struct BackgroundView: View {
    let model: RelaunchModel
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            if reduceTransparency {
                Color(nsColor: .windowBackgroundColor)
            } else {
                // Temporary fallback only. A real wallpaper never uses a
                // behind-window material or another full-screen blur pass.
                if model.wallpaper == nil { VisualEffectBackground() }
                if let image = model.wallpaper {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: model.size.width, height: model.size.height)
                        .clipped()
                        .transition(.opacity)
                }
            }
            AuroraWallpaperScrim(luminance: reduceTransparency ? nil : model.wallpaperLuminance)
        }
        .frame(width: model.size.width, height: model.size.height)
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture { model.backgroundClicked() }
        .contextMenu { BackgroundMenu(model: model) }
    }
}

struct VisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .fullScreenUI
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

struct BackgroundMenu: View {
    let model: RelaunchModel

    var body: some View {
        Toggle(L10n.text("menu.openAtLogin"), isOn: Binding(get: { LoginItem.isEnabled }, set: { LoginItem.set($0) }))
        if PinchGesture.enabled {
            Toggle(L10n.text("menu.pinchOnly"),
                   isOn: Binding(get: { !SystemPinch.isEnabled }, set: { SystemPinch.set(!$0) }))
        }
        Divider()
        if LegacyLaunchpad.databaseURL != nil {
            Button(L10n.text("menu.restoreLaunchpad")) { model.importLegacyLayout() }
        }
        Button(L10n.text("menu.resetLayout")) { model.resetLayout() }
        Divider()
        if Updater.shared.canCheck {
            Button(L10n.text("menu.checkUpdates")) {
                model.hide()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { Updater.shared.checkForUpdates() }
            }
        }
        Button(L10n.text("menu.quit")) { NSApp.terminate(nil) }
        Button(L10n.text("menu.uninstall")) {
            model.hide()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { Uninstaller.confirmAndRunLocalized() }
        }
    }
}

// MARK: Paging

/// Applies the single pager translation to the whole page container. Pager owns
/// the spring and supplies every intermediate position; ambient animations must
/// not create a second, cell-specific animation path.
struct PagedOffset: ViewModifier {
    let position: CGFloat
    let width: CGFloat

    func body(content: Content) -> some View {
        content
            .offset(x: -position * width)
            .transaction { transaction in transaction.animation = nil }
    }
}

private struct MainPage: View {
    let model: RelaunchModel
    let entries: [Entry]
    let page: Int
    let current: Int
    let metrics: GridMetrics

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { slot, entry in
                let center = metrics.cellCenter(slot)
                EntryCell(model: model, entry: entry, origin: .main, metrics: metrics,
                          selected: page == current && slot == model.selection,
                          jiggle: model.isEditing && page == current && model.appearance > 0)
                    .position(x: center.x, y: center.y)
            }
        }
        .frame(width: metrics.W, height: metrics.H, alignment: .topLeading)
    }
}

struct MainGrid: View {
    let model: RelaunchModel

    var body: some View {
        let m = model.metrics
        let current = model.main.page
        let position = model.main.position
        let pages = model.displayPages
        let count = model.mainPageCount
        let visible = AuroraPageVisibility.visiblePages(position: position, count: count)

        ZStack(alignment: .topLeading) {
            ForEach(visible, id: \.self) { page in
                MainPage(model: model, entries: pages.indices.contains(page) ? pages[page] : [],
                         page: page, current: current, metrics: m)
                    .offset(x: CGFloat(page) * m.W)
            }
        }
        .frame(width: m.W, height: m.H, alignment: .topLeading)
        .modifier(PagedOffset(position: position, width: m.W))
        .clipped()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("grid.label"))
        .accessibilityValue(L10n.page(current + 1, count: count))
    }
}

// MARK: Search

struct SearchGrid: View {
    let model: RelaunchModel
    @State private var scrollTarget: String?
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .body) private var searchHeight: CGFloat = 44
    @ScaledMetric(relativeTo: .body) private var emptyFontSize: CGFloat = 16

    var body: some View {
        let m = model.metrics
        let results = model.results
        let selectedIndex = model.selection.map { model.search.page * model.capacity + $0 }
        let selectedID = selectedIndex.flatMap { results.indices.contains($0) ? results[$0].id : nil }
        let horizontalPadding = max(24, (m.W - min(720, m.W - 48)) / 2)

        ScrollView {
            LazyVStack(spacing: 6) {
                if results.isEmpty {
                    Text(L10n.text("search.noResults"))
                        .font(.system(size: emptyFontSize, weight: .medium))
                        .foregroundStyle(Color(nsColor: contrast == .increased ? .labelColor : .secondaryLabelColor))
                        .frame(maxWidth: .infinity)
                        .padding(.top, m.H * 0.28)
                        .accessibilityLabel(L10n.text("search.noMatching"))
                } else {
                    ForEach(results) { app in
                        SearchResultRow(model: model, app: app, selected: app.id == selectedID)
                            .id(app.id)
                    }
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.top, m.searchY + max(58, searchHeight + 14))
            .padding(.bottom, 82)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.text("search.resultsLabel"))
            .accessibilityValue(L10n.searchResults(results.count))
        }
        .scrollIndicators(.never)
        .scrollPosition(id: $scrollTarget, anchor: .center)
        .frame(width: m.W, height: m.H)
        .onAppear { scrollTarget = selectedID }
        .onChange(of: selectedID) { _, id in scrollTarget = id }
    }
}

private struct SearchResultRow: View {
    let model: RelaunchModel
    let app: AppInfo
    let selected: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var focused: Bool
    @ViewState private var hovering = false
    @ScaledMetric(relativeTo: .body) private var nameFontSize: CGFloat = 13
    @ScaledMetric(relativeTo: .caption) private var locationFontSize: CGFloat = 11

    private var location: String {
        let category = app.category ?? L10n.text("application.fallback")
        for page in model.pages {
            for case .folder(let folder) in page where folder.apps.contains(app.id) {
                let name = folder.name.isEmpty ? L10n.text("folder.untitled") : folder.name
                return L10n.format("search.folderLocation", name, category)
            }
        }
        return category
    }

    var body: some View {
        HStack(spacing: 15) {
            AppIconView(model: model, applicationID: app.id, size: 48)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: app.name)
                    .font(.system(size: nameFontSize, weight: .semibold))
                    .foregroundStyle(Color(nsColor: .labelColor))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(location)
                    .font(.system(size: locationFontSize))
                    .foregroundStyle(Color(nsColor: contrast == .increased ? .labelColor : .secondaryLabelColor))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 68)
        .background {
            if selected || hovering || focused {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.primary.opacity(
                        contrast == .increased ? (selected ? 0.28 : 0.18) : (selected ? 0.14 : 0.09)))
            }
        }
        .overlay {
            if focused {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor),
                                  lineWidth: contrast == .increased ? 3 : 2)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovering)
        .onTapGesture {
            focused = true
            model.activate(.app(app.id))
        }
        .contextMenu { EntryMenu(model: model, entry: .app(app.id), origin: .search) }
        .focusable(true)
        .focused($focused)
        .onKeyPress(.return) {
            model.activate(.app(app.id))
            return .handled
        }
        .onKeyPress(.space) {
            model.activate(.app(app.id))
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: app.name))
        .accessibilityValue(location)
        .accessibilityHint(L10n.text("search.openHint"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onAppear {
            if model.focusRequest?.target == .searchResult(app.id) { focused = true }
        }
        .onChange(of: focused) { _, isFocused in
            model.keyboardFocusDidChange(.searchResult(app.id), focused: isFocused)
            guard isFocused, let index = model.results.firstIndex(where: { $0.id == app.id }) else { return }
            model.selectSearchResult(at: index)
        }
        .onChange(of: model.focusRequest) { _, request in
            if request?.target == .searchResult(app.id) { focused = true }
        }
    }
}

// MARK: Cells

struct EntryCell: View {
    let model: RelaunchModel
    let entry: Entry
    let origin: Origin
    let metrics: GridMetrics
    var selected = false
    var jiggle = false
    var cellWidth: CGFloat? = nil
    var cellHeight: CGFloat? = nil
    var iconSize: CGFloat? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var focused: Bool
    @AccessibilityFocusState private var accessibilityFocused: Bool
    @ViewState private var hovering = false
    @ScaledMetric(relativeTo: .caption) private var labelScale: CGFloat = 1

    private var title: String { model.title(of: entry) }
    private var actionName: String {
        if case .folder = entry { return L10n.text("action.openFolder") }
        return L10n.text("action.open")
    }
    private var value: String { model.accessibilityValue(for: entry, origin: origin) }

    var body: some View {
        let m = metrics
        let width = cellWidth ?? m.cellW
        let height = cellHeight ?? m.cellH
        let iconSide = iconSize ?? m.iconSize
        let labelFontSize = m.labelFont * max(1, labelScale)
        let labelHeight = ceil(labelFontSize * 1.35)
        let hidden = model.drag?.entry.id == entry.id
        let isTarget = model.drag?.mergeTarget == entry.id

        VStack(spacing: m.spacing) {
            EntryIcon(model: model, entry: entry, size: iconSide)
                .background {
                    if selected || isTarget {
                        RoundedRectangle(cornerRadius: iconSide * 0.27, style: .continuous)
                            .fill(Color.primary.opacity(isTarget ? 0.24 : 0.14))
                            .frame(width: iconSide * 1.24, height: iconSide * 1.24)
                    }
                }
                .overlay {
                    if selected || isTarget {
                        RoundedRectangle(cornerRadius: iconSide * 0.27, style: .continuous)
                            .strokeBorder(Color.primary.opacity(contrast == .increased ? 0.9 : 0.34),
                                          lineWidth: contrast == .increased ? 2 : 1)
                            .frame(width: iconSide * 1.24, height: iconSide * 1.24)
                    }
                }
                .scaleEffect(reduceMotion ? 1 : (isTarget ? 1.08 : (hovering ? 1.04 : 1)))
                .offset(y: reduceMotion || !hovering ? 0 : -4)
                .modifier(Jiggle(active: jiggle))
            Text(verbatim: title)
                .font(.system(size: labelFontSize, weight: .medium))
                .foregroundStyle(Color(nsColor: .labelColor))
                .lineLimit(1)
                .truncationMode(.tail)
                .shadow(color: .black.opacity(0.48), radius: 2, y: 1)
                .frame(width: width * 0.94, height: max(m.labelH, labelHeight))
        }
        .contentShape(Rectangle())
        .frame(width: width, height: height)
        .overlay {
            if focused {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor),
                                  lineWidth: contrast == .increased ? 3 : 2)
                    .padding(2)
            }
        }
        .opacity(hidden ? 0.24 : 1)
        .allowsHitTesting(!hidden)
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: hovering)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isTarget)
        .gesture(
            DragGesture(minimumDistance: 5, coordinateSpace: .global).onChanged { value in
                hovering = false
                model.dragGesture(entry: entry, origin: origin, start: value.startLocation, current: value.location)
            }
        )
        .onTapGesture {
            focused = true
            model.activate(entry)
        }
        .contextMenu { EntryMenu(model: model, entry: entry, origin: origin) }
        .focusable(true)
        .focused($focused)
        .onKeyPress(.return) {
            model.activate(entry)
            return .handled
        }
        .onKeyPress(.space) {
            model.activate(entry)
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(value)
        .accessibilityHint(actionName)
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction(named: Text(actionName)) { model.activate(entry) }
        .modifier(EntryAlternativeAccessibilityActions(model: model, entry: entry, origin: origin))
        .accessibilityFocused($accessibilityFocused)
        .accessibilityHidden(hidden)
        .onAppear {
            if model.focusRequest?.target == .entry(entry.id) { focused = true }
        }
        .onChange(of: focused) { _, isFocused in
            model.keyboardFocusDidChange(.entry(entry.id), focused: isFocused)
            guard isFocused else { return }
            model.selectForKeyboardFocus(entry, origin: origin)
        }
        .onChange(of: model.focusRequest) { _, request in
            if request?.target == .entry(entry.id) { focused = true }
        }
        .onChange(of: model.openFolderID) { oldID, newID in
            guard case .folder(let folder) = entry, oldID == folder.id, newID == nil else { return }
            let pages = model.displayPages
            if pages.indices.contains(model.main.page),
               let slot = pages[model.main.page].firstIndex(where: { $0.id == entry.id }) {
                model.selection = slot
            }
            accessibilityFocused = true
            focused = true
        }
    }
}

private struct EntryAlternativeAccessibilityActions: ViewModifier {
    let model: RelaunchModel
    let entry: Entry
    let origin: Origin

    @ViewBuilder
    func body(content: Content) -> some View {
        switch entry {
        case .app(let id):
            if case .folder(let folderID) = origin {
                content.accessibilityAction(named: Text(L10n.text("action.removeFromFolder"))) {
                    model.removeFromFolder(id, folder: folderID)
                }
            } else {
                content
            }
        case .folder(let folder):
            content.accessibilityAction(named: Text(L10n.text("action.ungroupFolder"))) {
                model.ungroup(folder.id)
            }
        }
    }
}

struct EntryMenu: View {
    let model: RelaunchModel
    let entry: Entry
    let origin: Origin

    var body: some View {
        switch entry {
        case .app(let id):
            Button(L10n.text("action.open")) { model.activate(entry) }
            Button(L10n.text("action.showInFinder")) { model.reveal(id) }
            if case .folder(let folderID) = origin {
                Divider()
                Button(L10n.text("action.removeFromFolder")) { model.removeFromFolder(id, folder: folderID) }
            }
        case .folder(let folder):
            Button(L10n.text("action.openFolder")) { model.openFolder(folder.id) }
            Button(L10n.text("action.ungroupFolder")) { model.ungroup(folder.id) }
        }
    }
}

struct EntryIcon: View {
    let model: RelaunchModel
    let entry: Entry
    let size: CGFloat

    var body: some View {
        switch entry {
        case .app(let id): AppIconView(model: model, applicationID: id, size: size)
        case .folder(let folder): FolderIconView(model: model, folder: folder, size: size)
        }
    }
}

struct AppIconView: View {
    let model: RelaunchModel
    let applicationID: String
    let size: CGFloat

    var body: some View {
        // A miss is only a placeholder. CatalogIconService performs the real
        // NSWorkspace lookup and 256px bitmap rendering on its operation queue.
        Image(nsImage: model.iconImage(for: applicationID)
              ?? NSImage(named: NSImage.applicationIconName)!)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
            .onAppear { model.iconDidAppear(applicationID) }
            .onDisappear { model.iconDidDisappear(applicationID) }
    }
}

/// A glass tile with a 2×2 preview of its first four real application icons.
struct FolderIconView: View {
    let model: RelaunchModel
    let folder: Folder
    let size: CGFloat

    var body: some View {
        let inner = size * 0.8
        let gap = max(3, inner * 0.075)
        let mini = (inner - gap) / 2
        let apps = Array(folder.apps.prefix(4))

        VStack(spacing: gap) {
            ForEach(0..<2, id: \.self) { row in
                HStack(spacing: gap) {
                    ForEach(0..<2, id: \.self) { column in
                        let index = row * 2 + column
                        if index < apps.count {
                            AppIconView(model: model, applicationID: apps[index], size: mini)
                        } else {
                            Color.clear.frame(width: mini, height: mini)
                        }
                    }
                }
            }
        }
        .frame(width: inner, height: inner)
        .glass(RoundedRectangle(cornerRadius: inner * 0.24, style: .continuous))
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct Jiggle: ViewModifier {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var seed = Double.random(in: 0..<1)

    func body(content: Content) -> some View {
        if active && !reduceMotion {
            TimelineView(.animation) { context in
                let time = context.date.timeIntervalSinceReferenceDate
                content.rotationEffect(.degrees(sin((time * 3.4 + seed) * .pi * 2) * 1.6))
            }
        } else {
            content
        }
    }
}

// MARK: Chrome

struct SearchBar: View {
    let model: RelaunchModel
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .body) private var searchHeight: CGFloat = 44
    @ScaledMetric(relativeTo: .body) private var fontSize: CGFloat = 13

    var body: some View {
        let m = model.metrics
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color(nsColor: contrast == .increased ? .labelColor : .secondaryLabelColor))
                .accessibilityHidden(true)
            TextField("", text: Binding(get: { model.query }, set: { model.setQuery($0) }),
                      prompt: Text(L10n.text("search.prompt")).foregroundStyle(Color(nsColor: .placeholderTextColor)))
                .textFieldStyle(.plain)
                .foregroundStyle(Color(nsColor: .labelColor))
                .focused($focused)
                .accessibilityLabel(L10n.text("search.label"))
                .accessibilityHint(L10n.text("search.hint"))
        }
        .font(.system(size: fontSize))
        .padding(.horizontal, 14)
        .frame(width: focused ? m.focusedSearchWidth : m.searchWidth, height: max(m.searchHeight, searchHeight))
        .glass(RoundedRectangle(cornerRadius: m.searchCornerRadius, style: .continuous))
        .overlay {
            if focused {
                RoundedRectangle(cornerRadius: m.searchCornerRadius, style: .continuous)
                    .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor),
                                  lineWidth: contrast == .increased ? 2.5 : 1.5)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: focused)
        .onAppear { focused = true }
        .onChange(of: focused) { _, value in model.keyboardFocusDidChange(.search, focused: value) }
        .onChange(of: model.focusToken) { _, _ in focused = true }
        .onChange(of: model.focusRequest) { _, request in
            if request?.target == .search { focused = true }
        }
        .onChange(of: model.openFolderID) { _, id in
            // Closing restores focus to the source folder in EntryCell instead.
            if id != nil { focused = false }
        }
    }
}

struct PageDots: View {
    let count: Int
    let pager: Pager
    var showsGlass = true
    var onFocusChange: ((Bool) -> Void)? = nil
    let onSelect: (Int) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var focusedPage: Int?

    var body: some View {
        if count > 1 {
            Group {
                if showsGlass {
                    dots.padding(5).glass(RoundedRectangle(cornerRadius: 18, style: .continuous))
                } else {
                    dots.padding(5)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.text("page.label"))
            .accessibilityValue(L10n.page(pager.page + 1, count: count))
            .onChange(of: focusedPage) { _, page in onFocusChange?(page != nil) }
        }
    }

    private var dots: some View {
        HStack(spacing: 3) {
            ForEach(0..<count, id: \.self) { index in
                Button { onSelect(index) } label: {
                    Capsule()
                        .fill(Color.primary.opacity(
                            index == pager.page ? 0.95 : (contrast == .increased ? 0.58 : 0.35)))
                        .frame(width: index == pager.page ? 18 : 6, height: 6)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focused($focusedPage, equals: index)
                .overlay {
                    if focusedPage == index {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor),
                                          lineWidth: contrast == .increased ? 2.5 : 1.5)
                            .frame(width: 28, height: 28)
                    }
                }
                .accessibilityLabel(L10n.page(index + 1, count: count))
                .accessibilityValue(index == pager.page ? L10n.text("page.current") : "")
                .accessibilityAddTraits(index == pager.page ? .isSelected : [])
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: pager.page)
        }
    }
}

// MARK: Folder

private struct FolderPage: View {
    let model: RelaunchModel
    let apps: [String]
    let page: Int
    let folderID: UUID
    let metrics: FolderMetrics

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(apps.enumerated()), id: \.element) { slot, id in
                let center = metrics.cellCenterLocal(slot)
                EntryCell(model: model, entry: .app(id), origin: .folder(folderID), metrics: metrics.grid,
                          selected: page == model.folderPager.page && slot == model.selection,
                          jiggle: model.isEditing && page == model.folderPager.page && model.appearance > 0,
                          cellWidth: metrics.cellW, cellHeight: metrics.cellH, iconSize: metrics.iconSize)
                    .position(x: center.x, y: center.y)
            }
        }
        .frame(width: metrics.pageW, height: metrics.gridH, alignment: .topLeading)
    }
}

struct FolderOverlay: View {
    let model: RelaunchModel
    let folder: Folder

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let apps = model.folderApps(folder)
        let fm = model.folderMetrics(apps.count)
        let m = fm.grid
        let rect = fm.panelRect
        let position = model.folderPager.position
        let visible = AuroraPageVisibility.visiblePages(position: position, count: fm.pages)

        ZStack(alignment: .topLeading) {
            Color.black.opacity(reduceTransparency ? 0.42 : 0.18)
                .contentShape(Rectangle())
                .onTapGesture { model.closeFolder() }
                .accessibilityHidden(true)

            VStack(spacing: 0) {
                FolderTitleField(model: model, folder: folder)
                    .frame(height: fm.titleH)
                ZStack(alignment: .topLeading) {
                    ForEach(visible, id: \.self) { page in
                        let start = page * fm.capacity
                        let end = min(start + fm.capacity, apps.count)
                        FolderPage(model: model,
                                   apps: start < end ? Array(apps[start..<end]) : [],
                                   page: page, folderID: folder.id, metrics: fm)
                            .offset(x: CGFloat(page) * fm.pageW)
                    }
                }
                .frame(width: fm.pageW, height: fm.gridH, alignment: .topLeading)
                .modifier(PagedOffset(position: position, width: fm.pageW))
                .frame(width: fm.pageW, height: fm.gridH)
                .clipped()
                PageDots(count: fm.pages, pager: model.folderPager, showsGlass: false, onFocusChange: { focused in
                    model.keyboardFocusDidChange(.pageDots, focused: focused)
                }) {
                    model.setPage($0, ctx: .folder)
                }
                .frame(height: fm.dotsH)
            }
            .frame(width: rect.width, height: rect.height)
            .contentShape(Rectangle())
            .onTapGesture {}
            .glass(RoundedRectangle(cornerRadius: 34, style: .continuous), level: .panel)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.format("folder.accessibilityLabel", model.title(of: .folder(folder))))
            .accessibilityValue(L10n.applications(apps.count))
            .offset(x: rect.minX, y: rect.minY)
        }
        .frame(width: m.W, height: m.H, alignment: .topLeading)
    }
}

struct FolderTitleField: View {
    let model: RelaunchModel
    let folder: Folder
    @ViewState private var text = ""
    @FocusState private var focused: Bool
    @AccessibilityFocusState private var accessibilityFocused: Bool
    @ScaledMetric(relativeTo: .title) private var titleFontSize: CGFloat = 26

    var body: some View {
        TextField("", text: $text, prompt: Text(L10n.text("folder.untitled")).foregroundStyle(Color(nsColor: .placeholderTextColor)))
            .textFieldStyle(.plain)
            .multilineTextAlignment(.center)
            .font(.system(size: titleFontSize, weight: .semibold))
            .foregroundStyle(Color(nsColor: .labelColor))
            .padding(.horizontal, 40)
            .frame(minHeight: 44)
            .focused($focused)
            .accessibilityLabel(L10n.text("folder.name"))
            .accessibilityValue(folder.name.isEmpty ? L10n.text("folder.untitled") : folder.name)
            .accessibilityFocused($accessibilityFocused)
            .onAppear {
                text = folder.name
                accessibilityFocused = true
                if model.focusRequest?.target == .folderName { focused = true }
            }
            .onChange(of: folder.id) { _, _ in text = folder.name }
            .onChange(of: focused) { _, value in model.keyboardFocusDidChange(.folderName, focused: value) }
            .onChange(of: model.focusRequest) { _, request in
                if request?.target == .folderName { focused = true }
            }
            .onChange(of: text) { _, value in
                if value != folder.name { model.renameFolder(folder.id, to: value) }
            }
            .onSubmit {
                model.renameFolder(folder.id, to: text)
                text = folder.name
            }
    }
}

struct DragOverlay: View {
    let model: RelaunchModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let drag = model.drag {
            let location = model.dragLocation
            EntryIcon(model: model, entry: drag.entry, size: model.metrics.iconSize)
                .scaleEffect(reduceMotion ? 1 : (drag.landing ? drag.landingScale : 1.08))
                .opacity(drag.landing && drag.landingScale < 1 ? 0 : 1)
                .shadow(color: .black.opacity(drag.landing ? 0 : 0.35), radius: 12, y: 6)
                .position(x: location.x - drag.grab.width, y: location.y - drag.grab.height)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// The macOS 27 SDK declares `@State` as a macro whose plugin ships only with
/// Xcode. The property wrapper is unchanged, so alias it to build with the
/// Command Line Tools as well.
typealias ViewState<Value> = SwiftUI.State<Value>
