import SwiftUI

/// The selected project's model: its lab's logo, name and maker, then what
/// models.dev and ModelGateway know about it. It changes only when another
/// model is selected; rows still loading keep their place, rows nobody has a
/// value for are left out.
struct ModelSection: View {
    @Environment(AppState.self) private var appState
    var project: ProjectState
    var showBackend: () -> Void

    private var model: String { project.info.model }

    var body: some View {
        let facts = ModelFacts(model: model, project: project, appState: appState)
        InspectorSection(spacing: 12) {
            HStack(spacing: 10) {
                logo(facts)
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: facts.name)
                        .font(.app(size: 13, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .frame(height: 18)
                    if let maker = facts.maker {
                        Text(verbatim: maker)
                            .font(Theme.Font.caption)
                            .foregroundStyle(Theme.textTertiary)
                            .frame(height: 16)
                    } else if facts.isLoading {
                        SkeletonBar(width: 56, height: 8).frame(height: 16)
                    }
                }
                .lineLimit(1)
                .truncationMode(.middle)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                .help(facts.about)
                Spacer(minLength: 0)
                InspectorMenu(label: "Model options") {
                    MenuEntry("Change model…", icon: Icons.model) {
                        if !appState.modelPickerVisible { appState.toggleModelPicker() }
                    }
                    MenuEntry("Copy model ID", icon: Icons.copy) { appState.copyToPasteboard(model) }
                    MenuEntry.divider
                    MenuEntry("Backend details…", icon: Icons.remoteHost, action: showBackend)
                }
            }
            if !facts.rows.isEmpty {
                VStack(spacing: 8) {
                    ForEach(facts.rows) { row in
                        InspectorRow(label: row.label, lines: 2) {
                            if let value = row.value {
                                Text(verbatim: value).foregroundStyle(row.tint)
                            } else {
                                SkeletonBar(width: 44, height: 8)
                            }
                        }
                    }
                }
                // Rows are 24 pt apart with 4 pt of their own above and below.
                .padding(.top, 4)
                .padding(.bottom, 2)
            }
        }
        // Usually loaded with the project; a remote one that never connected
        // would otherwise keep its placeholders. A no-op once it is loaded.
        .task(id: project.id) { await appState.modelsDev.load() }
    }

    private func logo(_ facts: ModelFacts) -> some View {
        Group {
            if facts.isLogoLoading {
                Color.clear
            } else {
                LabLogo(image: facts.logo, size: 18, tint: Theme.textPrimary)
            }
        }
        .frame(width: 32, height: 32)
        .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// What the section says about a model.
@MainActor
struct ModelFacts {
    struct Row: Identifiable {
        var label: String
        /// nil while it is loading.
        var value: String?
        var tint = Theme.textPrimary
        var id: String { label }
    }

    var name: String
    var maker: String?
    /// The tooltip: the model's id and models.dev's one-line description.
    var about: String
    var logo: NSImage?
    var isLogoLoading: Bool
    var isLoading: Bool
    var rows: [Row] = []

    init(model: String, project: ProjectState, appState: AppState) {
        let catalog = appState.modelsDev
        let info = appState.modelInfo(model)
        let stat = appState.modelStat(model, in: project)
        isLoading = info == nil && catalog.isLoading
        name = appState.modelDisplayName(model)
        maker = info?.labName ?? (isLoading || model == name ? nil : model)
        about = [model, info?.description].compactMap { $0 }.joined(separator: "\n")
        logo = info.flatMap { catalog.logo(for: $0.labId) }
        isLogoLoading = isLoading || info.map { catalog.isLogoLoading($0.labId) } == true

        // The gateway's numbers come with the project's model list.
        let waiting = stat == nil && appState.gatewayRoutingActive && project.models.loading && project.models.lastLoaded == nil

        // What runs are sized for, when models.dev does not list the model.
        let settings = appState.config?.model
        let window = info?.contextWindow ?? (settings?.name == model ? settings?.effectiveContextWindow : nil)
        add("Context", window.map(ModelsDevInfo.tokens), loading: isLoading)
        add("Output", info?.maxOutput.map(ModelsDevInfo.tokens), loading: isLoading)
        add("Knowledge", info?.knowledge.map(Self.month), loading: isLoading)
        // Not the list price first and the billed one a moment later.
        add("Price per 1M", waiting ? nil : Self.price(stat: stat, info: info), loading: isLoading || waiting)
        if let info {
            // Agent runs need tools, so a model without them says so.
            var capabilities = [info.toolCall ? "Tools" : "No tools"]
            if info.reasoning { capabilities.append("reasoning") }
            if info.vision { capabilities.append("vision") }
            if info.openWeights { capabilities.append("open weights") }
            add("Capabilities", capabilities.joined(separator: ", "), tint: info.toolCall ? Theme.textPrimary : Theme.warning)
        } else {
            add("Capabilities", nil, loading: isLoading)
        }

        let rate = stat?.errorRate24h ?? 0
        add("Errors, 24 h", stat?.errorRateLabel, tint: rate < 5 ? Theme.textPrimary : rate < 20 ? Theme.warning : Theme.danger, loading: waiting)
        let savings = (stat?.savingsPercent ?? 0).rounded()
        add("Savings", savings >= 1 ? "\(Int(savings))%" : nil, tint: Theme.success, loading: waiting)
    }

    private mutating func add(_ label: String, _ value: String?, tint: Color = Theme.textPrimary, loading: Bool = false) {
        guard value != nil || loading else { return }
        rows.append(Row(label: label, value: value, tint: tint))
    }

    /// "$4 in · $20 out": what ModelGateway bills, else models.dev's list price.
    private static func price(stat: ModelStat?, info: ModelsDevInfo?) -> String? {
        if let output = stat?.outputPrice {
            let out = "\(ModelsDevInfo.money(output)) out"
            return stat?.inputPrice.map { "\(ModelsDevInfo.money($0)) in · \(out)" } ?? out
        }
        guard let input = info?.inputCost, let output = info?.outputCost else { return nil }
        return "\(ModelsDevInfo.money(input)) in · \(ModelsDevInfo.money(output)) out"
    }

    /// In English like the rest of the app, whatever the Mac's language.
    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    /// "2024-04" and "2024-04-30" → "Apr 2024"; anything else as it is.
    private static func month(_ date: String) -> String {
        let parts = date.split(separator: "-")
        guard parts.count >= 2, let month = Int(parts[1]), (1...12).contains(month) else { return date }
        return "\(months[month - 1]) \(parts[0])"
    }
}
