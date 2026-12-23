import SwiftUI
import AppKit

/// The right pane (ARCHITECTURE.md "Inspector"): tab *Run* with the model,
/// the selected chat's context, the project's changes and the current run
/// (RunTab.swift); tab *Files* with the project's file tree; tab *Terminal*
/// with a shell in the selected project's root; tab *Agents* with one tab per
/// sub-agent of the selected chat; tab *Browser* with the project's embedded
/// web page, which the agent can drive without the Inspector switching to it.
/// The icon switcher slides its selection and the tab content between them.
struct InspectorView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack {
                switch appState.inspectorTab {
                case .run:
                    RunTab()
                        .transition(.move(edge: .leading).combined(with: .opacity))
                case .files:
                    FilesTab()
                        .transition(.opacity)
                case .terminal:
                    TerminalTab()
                        .transition(.opacity)
                case .agents:
                    AgentsTab()
                        .transition(.opacity)
                case .browser:
                    BrowserTab()
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .clipped()
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.canvas)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Inspector")
    }

    private var header: some View {
        HStack(spacing: 8) {
            InspectorTabs()
            Spacer(minLength: 0)
            IconButton(Icons.close, label: "Hide inspector", size: 17) {
                appState.inspectorVisible = false
            }
        }
        .padding(.leading, 12)
        // The button's hover square reaches past its glyph, which sits 12 pt from the edge.
        .padding(.trailing, 8)
        .frame(height: 48)
        .hairline(.bottom)
    }
}

// MARK: - Tabs

/// Icon buttons over a raised track; the selected button's card slides to
/// the new tab, the others lift on hover.
private struct InspectorTabs: View {
    @Environment(AppState.self) private var appState
    @Namespace private var selection

    var body: some View {
        HStack(spacing: 2) {
            ForEach(InspectorTab.allCases) { tab in
                InspectorTabButton(tab: tab, selected: appState.inspectorTab == tab, busy: tab == .browser && appState.browserDriven, namespace: selection) {
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                        appState.inspectorTab = tab
                    }
                }
            }
        }
        .padding(2)
        .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Metrics.radiusSmall, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Inspector tabs")
    }
}

private struct InspectorTabButton: View {
    var tab: InspectorTab
    var selected: Bool
    /// Something is happening in the tab (the agent drives the browser):
    /// a dot marks it while another tab is selected.
    var busy: Bool = false
    var namespace: Namespace.ID
    var action: () -> Void

    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Button(action: action) {
            Image(icon: tab.systemImage)
                .font(.system(size: 11.5))
                .foregroundStyle(selected || hovering ? Theme.textPrimary : Theme.textSecondary)
                .scaleEffect(hovering && !selected ? 1.12 : 1)
                .offset(y: hovering && !selected ? -0.5 : 0)
                .frame(width: 34, height: 24)
                .overlay(alignment: .topTrailing) {
                    if busy && !selected {
                        Circle()
                            .fill(Theme.accent)
                            .frame(width: 6, height: 6)
                            .padding(.top, 4)
                            .padding(.trailing, 6)
                            .transition(.scale.combined(with: .opacity))
                            .accessibilityHidden(true)
                    }
                }
                .background {
                    if selected {
                        shape
                            .fill(Theme.surface)
                            .overlay(shape.strokeBorder(Theme.border, lineWidth: 1))
                            .matchedGeometryEffect(id: "selection", in: namespace)
                    } else if hovering {
                        shape.fill(Theme.textPrimary.opacity(0.06))
                    }
                }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            withAnimation(.easeOut(duration: 0.15)) { hovering = inside }
        }
        .help(busy && !selected ? "\(tab.title) · the agent is using it" : tab.title)
        .accessibilityLabel(busy && !selected ? "\(tab.title), in use by the agent" : tab.title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

// MARK: - Previews

#Preview("Inspector · Run") {
    let state = MainWindowPreview.appState()
    state.selectedSessionId = "s3"
    state.inspectorTab = .run
    return InspectorView()
        .frame(width: Theme.Metrics.inspectorWidth, height: 720)
        .environment(state)
}

#Preview("Inspector · Files") {
    let state = MainWindowPreview.appState()
    state.selectedSessionId = "s3"
    state.inspectorTab = .files
    return InspectorView()
        .frame(width: Theme.Metrics.inspectorWidth, height: 720)
        .environment(state)
}

#Preview("Inspector · Terminal") {
    let state = MainWindowPreview.appState()
    state.selectedSessionId = "s3"
    state.inspectorTab = .terminal
    return InspectorView()
        .frame(width: Theme.Metrics.inspectorWidth, height: 720)
        .environment(state)
}

#Preview("Inspector · Browser") {
    let state = MainWindowPreview.appState()
    state.selectedSessionId = "s3"
    state.inspectorTab = .browser
    return InspectorView()
        .frame(width: Theme.Metrics.inspectorWidth, height: 720)
        .environment(state)
}

#Preview("Inspector · Agents") {
    let state = MainWindowPreview.appState()
    state.selectedSessionId = "s3"
    state.inspectorTab = .agents
    return InspectorView()
        .frame(width: Theme.Metrics.inspectorWidth, height: 720)
        .environment(state)
}
