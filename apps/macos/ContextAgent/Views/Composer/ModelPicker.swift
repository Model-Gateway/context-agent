import SwiftUI
import AppKit

/// The model picker (ARCHITECTURE.md "Model picker"), the card in
/// `ModelPickerPanel`: auto-focused search, a "Recent" section, prefix groups
/// past 12 entries, fuzzy matches with highlighted runs, a trailing "Use
/// “<typed>” as the model name" row, loading / list-error / switching /
/// capability states, and the effort slider under the list. ↑↓ and Return
/// choose a model from the search field, Tab goes to the slider and back;
/// Esc is `AppCommands`' monitor.
struct ModelPicker: View {
    @Environment(AppState.self) private var appState
    let project: ProjectState
    let effort: EffortSelection
    let placement: ModelPickerPlacement

    static let width: CGFloat = 280
    /// The recent models listed; older ones are under All models again.
    private static let recentLimit = 3
    private static let listMaxHeight: CGFloat = 213

    @State private var query = ""
    /// Index into the selectable rows (headers are skipped).
    @State private var selected = 0
    /// Bumped by ↑↓ and typing; only these scroll the selection into view
    /// (hover selects without scrolling, so the list never moves under the cursor).
    @State private var scrollRequest = 0
    /// Screen location of the last hover that changed the selection. A hover
    /// at the same location comes from rows scrolling under a still cursor
    /// and is ignored, so arrow keys keep their selection.
    @State private var lastHoverLocation: CGPoint?
    @FocusState private var searchFocused: Bool
    @State private var sliderFocus = SliderFocus()

    private struct Row: Identifiable {
        enum Kind {
            case header(String)
            case model(ModelCatalog.Match, recent: Bool)
            case custom(String)
        }

        let id: String
        let kind: Kind

        var isSelectable: Bool {
            if case .header = kind { return false }
            return true
        }

        var height: CGFloat { isSelectable ? 30 : 26 }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(spacing: 0) {
            searchField
                .padding(.horizontal, 8)
                .padding(.top, 8)
            list
            if hasStatus {
                statusFooter
            }
            Rectangle()
                .fill(Theme.border)
                .frame(height: 1)
                .accessibilityHidden(true)
            EffortSection(selection: effort, offered: appState.modelInfo(project.info.model)?.effortLevels, focus: sliderFocus)
        }
        .padding(1)
        .frame(width: Self.width)
        .clipShape(shape)
        .background {
            shape.fill(Theme.sheet)
                .shadow(color: .black.opacity(0.06), radius: 1.5, y: 1)
                .shadow(color: .black.opacity(0.12), radius: 16, y: 12)
        }
        .overlay(shape.strokeBorder(Theme.border, lineWidth: 1))
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { placement.cardHeight = $0 }
        .frame(maxHeight: placement.maxHeight, alignment: placement.isAbove ? .bottom : .top)
        .padding(ModelPickerAnchor.margin)
        .frame(maxHeight: .infinity, alignment: placement.isAbove ? .bottom : .top)
        .defaultFocus($searchFocused, true)
        // On the container (an ancestor of the focused search field), so the
        // arrows move the selection instead of the caret. They come here
        // first from the slider too, whose keys they then are.
        .onKeyPress(.upArrow) {
            guard !sliderFocus.isFocused else { return .ignored }
            move(-1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            guard !sliderFocus.isFocused else { return .ignored }
            move(1)
            return .handled
        }
        .onKeyPress(.tab) {
            sliderFocus.toggle()
            return .handled
        }
        .onChange(of: query) { _, _ in
            selected = 0
            scrollRequest += 1
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Model and effort")
        .task {
            // The panel becomes key a beat after its content is created; focusing then sticks.
            try? await Task.sleep(for: .milliseconds(30))
            searchFocused = true
            // Normally prefetched when the project opened; fetches only when missing or stale.
            await appState.refreshModels(force: false)
        }
    }

    // MARK: - Search

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(icon: Icons.search)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textTertiary)
                .frame(width: 14)
                .accessibilityHidden(true)
            TextField("", text: $query)
                .textFieldStyle(.plain)
                // Its own placeholder: the field's turns dark once Tab moves on to the slider.
                .background(alignment: .leading) {
                    if query.isEmpty {
                        Text("Search models")
                            .foregroundStyle(Theme.textTertiary)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .font(Theme.Font.secondary)
                .foregroundStyle(Theme.textPrimary)
                .focused($searchFocused)
                .onSubmit { activateSelection() }
                .accessibilityLabel("Search models")
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(icon: Icons.clear)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textTertiary)
                }
                .buttonStyle(.plain)
                .help("Clear")
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 32)
    }

    // MARK: - List

    private var list: some View {
        let rows = rows(query: query)
        let ids = selectableIds(rows)
        let selectedId = ids.isEmpty ? nil : ids[min(max(selected, 0), ids.count - 1)]
        // A running task keeps the model it started with; the switch
        // applies to the next turn, so the picker stays live while it runs.
        let interactive = project.switchingModel == nil

        return ScrollViewReader { proxy in
            ScrollView {
                // Not lazy: headers and rows differ in height, and a lazy
                // stack re-measuring them mid-scroll made scrolling stall.
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(rows) { row in
                        rowView(row, isSelected: row.id == selectedId, interactive: interactive) {
                            let location = NSEvent.mouseLocation
                            guard location != lastHoverLocation else { return }
                            lastHoverLocation = location
                            if let index = ids.firstIndex(of: row.id) { selected = index }
                        }
                        .frame(height: row.height)
                        .id(row.id)
                    }
                    if rows.isEmpty {
                        Text(project.models.showsLoading ? "Loading models…" : "No models listed")
                            .font(Theme.Font.secondary)
                            .foregroundStyle(Theme.textTertiary)
                            .padding(8)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .padding(.top, 1)
            .onChange(of: scrollRequest) { _, _ in
                // No anchor: scroll only as far as needed to show the row.
                if let selectedId { proxy.scrollTo(selectedId) }
            }
        }
        .frame(maxHeight: listHeight)
    }

    /// Fits the whole list, up to about seven rows. Taken without the query,
    /// so that nothing moves while typing.
    private var listHeight: CGFloat {
        let rows = rows(query: "")
        let content = rows.reduce(0) { $0 + $1.height + 1 } + 8
        return min(max(content, 100), Self.listMaxHeight)
    }

    @ViewBuilder
    private func rowView(_ row: Row, isSelected: Bool, interactive: Bool, onHover: @escaping () -> Void) -> some View {
        switch row.kind {
        case .header(let title):
            Text(title)
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.textTertiary)
                .padding(.horizontal, 8)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 2)
                .accessibilityAddTraits(.isHeader)
        case .model(let match, let recent):
            let isCurrent = match.name == project.info.model
            ModelRow(
                title: Self.highlighted(match),
                logoModelId: match.name,
                systemImage: nil,
                savings: appState.modelStat(match.name, in: project)?.savingsLabel,
                isCurrent: isCurrent,
                isSelected: isSelected,
                interactive: interactive,
                action: { choose(match.name) },
                onHover: onHover
            )
            .help(match.display == match.name ? "" : match.name)
            .rightClickMenu {
                if recent {
                    MenuEntry("Remove from recent", icon: Icons.close) { project.models.removeRecent(match.name) }
                }
            }
        case .custom(let typed):
            ModelRow(
                title: Text("Use “\(typed)” as the model name").foregroundStyle(Theme.textPrimary),
                logoModelId: nil,
                systemImage: Icons.addCustom,
                savings: nil,
                isCurrent: false,
                isSelected: isSelected,
                interactive: interactive,
                action: { choose(typed) },
                onHover: onHover
            )
        }
    }

    // MARK: - Footer (states)

    /// The footer only appears with something to report: a switch in
    /// progress or failed, a first load, a list error or a model the probe
    /// ruled out (no idle "N models · Refresh" line).
    private var hasStatus: Bool {
        let catalog = project.models
        let ruledOut = catalog.lastSwitch.map { $0.model == project.info.model && !$0.capability.agentCapable } ?? false
        return project.switchingModel != nil || catalog.switchError != nil
            || catalog.showsLoading || catalog.error != nil || ruledOut
    }

    private var statusFooter: some View {
        let catalog = project.models
        return VStack(alignment: .leading, spacing: 5) {
            if project.switchingModel != nil {
                HStack(spacing: 6) {
                    BrailleSpinner(size: 11, tint: Theme.textSecondary)
                    Text("Switching… probing the endpoint can take up to 2 min")
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            if let error = catalog.switchError {
                footerLine(systemImage: Icons.failed, tint: Theme.danger, error)
            }
            if catalog.showsLoading {
                HStack(spacing: 6) {
                    BrailleSpinner(size: 11, tint: Theme.textSecondary)
                    Text("Loading models…")
                        .foregroundStyle(Theme.textSecondary)
                }
            } else if let error = catalog.error {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    footerLine(systemImage: Icons.warning, tint: Theme.danger, error)
                    Spacer(minLength: 4)
                    refreshButton(catalog)
                }
            }
            // Capabilities are in the right sidebar; only a probe that rules
            // the model out for agent runs is worth a line here.
            if let last = catalog.lastSwitch, last.model == project.info.model, !last.capability.agentCapable {
                footerLine(systemImage: Icons.failed, tint: Theme.danger, Self.capabilityLine(last.capability))
            }
        }
        .font(Theme.Font.caption)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hairline(.top)
    }

    /// Retries the fetch after a list error (bypassing the backend's cache);
    /// a spinner while it runs.
    @ViewBuilder
    private func refreshButton(_ catalog: ModelCatalog) -> some View {
        if catalog.loading {
            BrailleSpinner(size: 11, tint: Theme.textSecondary)
                .accessibilityLabel("Refreshing models")
        } else {
            Button("Refresh") {
                Task { await appState.refreshModels(force: true) }
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.accent)
            .help("Fetch the model list again")
        }
    }

    private func footerLine(systemImage: String, tint: Color, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(icon: systemImage)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(text)
                .foregroundStyle(tint)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Rows and selection

    private func rows(query: String) -> [Row] {
        let catalog = project.models
        var out: [Row] = []
        var recent: Set<String> = []
        let sections = catalog.sections(query: query, displayName: appState.modelDisplayName)
        for section in sections {
            var items = section.items
            if section.kind == .recent {
                items = Array(items.prefix(Self.recentLimit))
                recent = Set(items.map(\.name))
            } else {
                items.removeAll { recent.contains($0.name) }
            }
            guard !items.isEmpty else { continue }
            let title = section.kind == .all && query.isEmpty ? "All models" : groupTitle(section, among: sections)
            out.append(Row(id: "header:\(section.id)", kind: .header(title)))
            for item in items {
                out.append(Row(id: "\(section.id):\(item.name)", kind: .model(item, recent: section.kind == .recent)))
            }
        }
        if catalog.offersCustomName(for: query) {
            out.append(Row(id: "custom", kind: .custom(query.trimmingCharacters(in: .whitespaces))))
        }
        return out
    }

    /// The maker's name over its models ("Anthropic"), unless two groups
    /// would have the same; then the prefix the group was made by.
    private func groupTitle(_ section: ModelCatalog.Section, among sections: [ModelCatalog.Section]) -> String {
        func maker(_ section: ModelCatalog.Section) -> String? {
            guard section.kind == .group else { return nil }
            let names = Set(section.items.compactMap { appState.modelInfo($0.name)?.labName })
            return names.count == 1 ? names.first : nil
        }
        guard let name = maker(section), sections.filter({ maker($0) == name }).count == 1 else {
            return section.title.prefix(1).uppercased() + section.title.dropFirst()
        }
        return name
    }

    private func selectableIds(_ rows: [Row]) -> [String] {
        rows.filter(\.isSelectable).map(\.id)
    }

    private func move(_ delta: Int) {
        let count = selectableIds(rows(query: query)).count
        guard count > 0 else { return }
        selected = min(max(selected + delta, 0), count - 1)
        scrollRequest += 1
    }

    /// Return: the selected row (model or custom name).
    private func activateSelection() {
        let rows = rows(query: query)
        let ids = selectableIds(rows)
        guard !ids.isEmpty else { return }
        let id = ids[min(max(selected, 0), ids.count - 1)]
        guard let row = rows.first(where: { $0.id == id }) else { return }
        switch row.kind {
        case .model(let match, _): choose(match.name)
        case .custom(let typed): choose(typed)
        case .header: break
        }
    }

    /// Closes the picker and runs `models/switch` in the background: the
    /// composer chip shows "Switching…", and a failure or a model the probe
    /// rules out for agent runs comes back as a toast. Choosing the current
    /// model again re-runs the switch unless it last passed the probe, so a
    /// model that failed validation gets probed again. Allowed while a task
    /// runs: that turn keeps its model, the next one uses the new model.
    private func choose(_ name: String) {
        guard project.switchingModel == nil else { return }
        appState.modelPickerVisible = false
        let passed = project.models.lastSwitch.map { $0.model == name && $0.capability.agentCapable } ?? false
        guard name != project.info.model || !passed else { return }
        let toasts = appState.toasts
        let display = appState.modelDisplayName(name)
        Task {
            do {
                let result = try await appState.switchModel(name)
                if !result.capability.agentCapable {
                    toasts.show("\(display): \(Self.capabilityLine(result.capability))", kind: .warning)
                }
            } catch {
                toasts.show("Could not switch to \(display): \(error.localizedDescription)", kind: .error, details: error.localizedDescription)
            }
        }
    }

    // MARK: - Formatting

    /// Matched runs in `accent` semibold.
    static func highlighted(_ match: ModelCatalog.Match) -> Text {
        match.segments.reduce(Text("")) { partial, segment in
            let run = Text(segment.text)
                .foregroundStyle(segment.matched ? Theme.accent : Theme.textPrimary)
                .fontWeight(segment.matched ? .semibold : nil)
            return Text("\(partial)\(run)")
        }
    }

    /// The probe's blocking issue for a model that cannot run agent tasks.
    static func capabilityLine(_ capability: CapabilitySummary) -> String {
        "Not usable for agent runs" + (capability.issues.first.map { ": \($0)" } ?? "")
    }
}

// MARK: - Row

private struct ModelRow: View {
    let title: Text
    /// Draws the model's lab logo (models.dev, ✳ when unknown) in front of the title.
    let logoModelId: String?
    let systemImage: String?
    /// What ModelGateway saves on this model ("−40%").
    let savings: String?
    let isCurrent: Bool
    /// Under the pointer, or reached with the arrow keys.
    let isSelected: Bool
    let interactive: Bool
    let action: () -> Void
    let onHover: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Metrics.radiusSmall, style: .continuous)
        Button(action: action) {
            HStack(spacing: 9) {
                if let logoModelId {
                    ModelLogo(modelId: logoModelId, size: 15, tint: isCurrent ? Theme.textPrimary : Theme.textSecondary)
                } else if let systemImage {
                    Image(icon: systemImage)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textTertiary)
                        .frame(width: 15)
                        .accessibilityHidden(true)
                }
                title
                    .font(.app(size: 13, weight: isCurrent ? .medium : .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                if let savings {
                    Text(verbatim: savings)
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.success)
                        .fixedSize()
                }
                if isCurrent {
                    Image(icon: Icons.copied)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textPrimary)
                        .frame(width: 14)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 8)
            .frame(maxHeight: .infinity)
            .background(shape.fill(isSelected ? Theme.sheetHighlight : Color.clear))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(!interactive)
        .opacity(interactive ? 1 : 0.55)
        .onHover { inside in
            if inside, interactive { onHover() }
        }
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

// MARK: - Previews

@MainActor
private enum ModelPickerPreview {
    static let names: [String] = [
        "gpt-4.1", "gpt-4.1-mini", "gpt-4.1-nano", "gpt-4o", "gpt-4o-mini", "o3", "o3-mini", "o4-mini",
        "claude-sonnet-4", "claude-opus-4", "claude-haiku-3.5", "meta/llama-3.3-70b", "meta/llama-3.1-8b",
        "mistral-large", "mistral-small", "qwen/qwen2.5-coder",
    ]

    static func make(listed: Bool = true, running: Bool = false, error: String? = nil) -> AppState {
        let defaults = UserDefaults(suiteName: "dev.contextagent.desktop.preview") ?? .standard
        let preferences = Preferences(defaults: defaults)
        let app = AppState(preferences: preferences, backend: BackendClient(), recents: RecentProjectStore(), toasts: ToastCenter(), notifier: TaskNotifier())
        let info = ProjectInfo(
            projectId: "a1b2c3d4e5f6a1b2c3d4e5f6", root: "/Users/me/Projects/context-agent", name: "context-agent",
            git: nil,
            index: IndexStats(generation: 12, files: 310, symbols: 0, chunks: 0, relationships: 0, embeddings: 0, lastFullIndexAt: nil, languages: []),
            indexing: false, model: "gpt-4.1", permissionProfile: "approval_required", sandbox: "none",
            validationCommands: [], languages: [], buildFiles: [], fileCount: 310,
            runningTask: running ? RunningTask(sessionId: "s1", taskId: nil, startedAt: "2025-10-21T10:00:00Z") : nil
        )
        let catalog = ModelCatalog(preferences: preferences, baseURL: "https://api.openai.com/v1")
        catalog.apply(ModelsList(models: listed ? names : [], current: "gpt-4.1", source: listed ? "endpoint" : "fallback", error: error))
        catalog.promote("gpt-4.1-mini")
        catalog.promote("o3")
        let project = ProjectState(info: info, models: catalog)
        app.projects = [project]
        app.selectedProjectId = project.id
        return app
    }
}

#Preview("Grouped list") {
    let app = ModelPickerPreview.make()
    return ModelPicker(project: app.projects[0], effort: EffortSelection(), placement: ModelPickerPlacement())
        .environment(app)
}

#Preview("List error + running") {
    let app = ModelPickerPreview.make(listed: false, running: true, error: "GET /models: 401 Unauthorized")
    return ModelPicker(project: app.projects[0], effort: EffortSelection(), placement: ModelPickerPlacement())
        .environment(app)
}
