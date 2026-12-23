import SwiftUI
import AppKit

/// The effort being chosen, shared by the composer's chip and the picker's
/// slider. Both show it at once; the configuration gets it when the choice
/// is made (the end of a drag, or a moment after the last arrow key), not
/// at every step on the way.
@MainActor
@Observable
final class EffortSelection {
    /// What is on the slider while the configuration still says otherwise.
    private var draft: String?
    /// The last level before Auto, which switching Auto off returns to.
    @ObservationIgnored private var remembered: String?
    @ObservationIgnored private var chosen: String?
    @ObservationIgnored private var waiting: Task<Void, Never>?
    @ObservationIgnored private var saving = false

    /// The effort to show; "" is Auto.
    func value(_ appState: AppState) -> String {
        draft ?? appState.config?.model.reasoningEffort ?? ""
    }

    /// A step of a drag.
    func preview(_ value: String) {
        draft = value
    }

    /// `delay` gathers a row of key presses into one change.
    func choose(_ value: String, appState: AppState, delay: Duration = .zero) {
        draft = value
        chosen = value
        waiting?.cancel()
        waiting = Task {
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            // From here on a newer choice must not cancel the request.
            waiting = nil
            await save(appState)
        }
    }

    func setAuto(_ on: Bool, stops: [EffortLevel], appState: AppState) {
        let current = value(appState)
        if on {
            if !current.isEmpty { remembered = current }
            choose("", appState: appState)
        } else {
            choose(level(whenLeavingAuto: stops), appState: appState)
        }
    }

    /// Back to the level before Auto, else Medium, else the middle one.
    func level(whenLeavingAuto stops: [EffortLevel]) -> String {
        for value in [remembered, "medium"] {
            if let value, stops.contains(where: { $0.value == value }) { return value }
        }
        let plain = stops.filter { !$0.isUltra }
        return (plain.isEmpty ? stops : plain)[max(0, (plain.isEmpty ? stops : plain).count - 1) / 2].value
    }

    /// One request at a time; a choice made meanwhile follows it.
    private func save(_ appState: AppState) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        while let value = chosen {
            chosen = nil
            if value != appState.config?.model.reasoningEffort ?? "" {
                do {
                    try await appState.patchConfig(["model.reasoning_effort": value.isEmpty ? .null : .string(value)])
                } catch {
                    if chosen == nil { draft = nil }
                    appState.toasts.show("Could not change the effort: \(error.localizedDescription)", kind: .error, details: error.localizedDescription)
                    continue
                }
            }
            if chosen == nil, draft == value { draft = nil }
        }
    }
}

/// The picker's effort section: "Effort High", the Auto switch and a filled
/// track with a dot per level the model offers. Ultra (which also deploys
/// sub-agents) turns it purple; on Auto there is no handle. Drag, click, or
/// arrow keys while it has the focus; Space switches Auto.
struct EffortSection: View {
    @Environment(AppState.self) private var appState
    let selection: EffortSelection
    /// What the model accepts (`ModelsDevInfo.effortLevels`).
    let offered: [String]?
    let focus: SliderFocus

    /// The section's height, which the picker subtracts from its list.
    static let height: CGFloat = 106

    var body: some View {
        let value = selection.value(appState)
        let level = EffortLevel.level(for: value)
        let stops = EffortLevel.stops(for: offered, current: value)
        let isAuto = level == .auto
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                Text("Effort")
                    .foregroundStyle(Theme.textSecondary)
                Text(verbatim: isAuto ? "Chosen by the model" : level.title)
                    .fontWeight(.medium)
                    .foregroundStyle(level.isUltra ? Theme.ultra : Theme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Toggle("Auto", isOn: Binding(
                    get: { isAuto },
                    set: { selection.setAuto($0, stops: stops, appState: appState) }
                ))
                .toggleStyle(SmallSwitchStyle())
                .help("Let the model decide how much to think")
                .accessibilityLabel("Automatic effort")
            }
            .font(Theme.Font.secondary)
            .frame(height: 18)
            EffortTrack(
                stops: stops,
                index: stops.firstIndex(of: level),
                tint: level.isUltra ? Theme.ultra : Theme.accent,
                isFocused: focus.isFocused,
                preview: { selection.preview(stops[$0].value) },
                choose: { selection.choose(stops[$0].value, appState: appState) }
            )
            .background(SliderKeys(focus: focus) { key in
                if key == .tab {
                    focus.toggle()
                    return true
                }
                guard appState.connection.isReady else { return false }
                switch key {
                case .leftArrow, .downArrow: step(-1, stops)
                case .rightArrow, .upArrow: step(1, stops)
                case .home: jump(to: stops.first)
                case .end: jump(to: stops.last)
                case .space: selection.setAuto(!selection.value(appState).isEmpty, stops: stops, appState: appState)
                default: return false
                }
                return true
            })
            .help(level.description)
            .accessibilityElement()
            .accessibilityLabel("Effort")
            .accessibilityValue(isAuto ? "Automatic, chosen by the model" : level.title)
            .accessibilityHint("Lower is faster, higher is smarter")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: step(1, stops)
                case .decrement: step(-1, stops)
                @unknown default: break
                }
            }
            HStack {
                Text("Faster")
                Spacer()
                Text("Smarter")
            }
            .font(Theme.Font.caption)
            .foregroundStyle(Theme.textTertiary)
            .frame(height: 16)
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(height: Self.height)
        .disabled(!appState.connection.isReady)
    }

    /// A step from Auto lands on the level it was switched on from. Counts
    /// from the value now, not the one drawn: quick keys outrun the drawing.
    private func step(_ by: Int, _ stops: [EffortLevel]) {
        guard let index = stops.firstIndex(of: EffortLevel.level(for: selection.value(appState))) else {
            return selection.setAuto(false, stops: stops, appState: appState)
        }
        let next = min(max(index + by, 0), stops.count - 1)
        if next != index { selection.choose(stops[next].value, appState: appState, delay: .milliseconds(400)) }
    }

    private func jump(to level: EffortLevel?) {
        guard let level else { return }
        selection.choose(level.value, appState: appState, delay: .milliseconds(400))
    }
}

/// Whether the slider has the keyboard, and the way to give it.
@MainActor
@Observable
final class SliderFocus {
    fileprivate(set) var isFocused = false
    @ObservationIgnored fileprivate weak var view: NSView?

    /// The text field Tab came from.
    @ObservationIgnored private weak var previous: NSResponder?

    /// Tab: to the slider, or from it to where it came from.
    func toggle() {
        isFocused ? giveBack() : take()
    }

    private func take() {
        guard let window = view?.window else { return }
        // A text field types through a shared editor, whose delegate it is.
        previous = (window.firstResponder as? NSTextView)?.delegate as? NSResponder
        window.makeFirstResponder(view)
    }

    /// SwiftUI still believes the field has the focus, so setting its
    /// `FocusState` again would do nothing.
    private func giveBack() {
        guard let previous else { return }
        view?.window?.makeFirstResponder(previous)
    }
}

/// Takes the keys for the slider. An AppKit view, because SwiftUI does not
/// hand the focus of a text field on to a `focusable` view in the panel.
private struct SliderKeys: NSViewRepresentable {
    let focus: SliderFocus
    /// False for a key that means nothing here.
    let press: (KeyEquivalent) -> Bool

    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        view.focus = focus
        // The bar draws its own, in the level's colour.
        view.focusRingType = .none
        focus.view = view
        return view
    }

    func updateNSView(_ view: KeyView, context: Context) {
        view.press = press
    }

    final class KeyView: NSView {
        var focus: SliderFocus?
        var press: (KeyEquivalent) -> Bool = { _ in false }

        override var acceptsFirstResponder: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        // The slider itself is the accessibility element.
        override func isAccessibilityElement() -> Bool { false }

        override func becomeFirstResponder() -> Bool {
            focus?.isFocused = true
            return super.becomeFirstResponder()
        }

        override func resignFirstResponder() -> Bool {
            focus?.isFocused = false
            return super.resignFirstResponder()
        }

        override func keyDown(with event: NSEvent) {
            guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
                  let character = event.charactersIgnoringModifiers?.first,
                  // Shift-Tab comes as a character of its own.
                  press(character == "\u{19}" ? .tab : KeyEquivalent(character)) else { return super.keyDown(with: event) }
        }
    }
}

/// The bar itself: 24 pt high, filled up to a 20 pt handle.
private struct EffortTrack: View {
    let stops: [EffortLevel]
    /// nil on Auto.
    let index: Int?
    let tint: Color
    let isFocused: Bool
    let preview: (Int) -> Void
    let choose: (Int) -> Void

    private static let height: CGFloat = 24

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.sheetHighlight)
                if let index {
                    Capsule().fill(tint)
                        .frame(width: x(index, width) + Self.height / 2)
                }
                ForEach(stops.indices, id: \.self) { stop in
                    let isFilled = index.map { stop < $0 } ?? false
                    Circle()
                        .fill(isFilled ? Color.white.opacity(0.55) : Theme.textTertiary.opacity(0.6))
                        .frame(width: 4, height: 4)
                        .offset(x: x(stop, width) - 2)
                        .opacity(stop == index ? 0 : 1)
                }
                if let index {
                    Circle().fill(.white)
                        .shadow(color: .black.opacity(0.08), radius: 1, y: 1)
                        .shadow(color: .black.opacity(0.06), radius: 5, y: 3)
                        .frame(width: 20, height: 20)
                        .offset(x: x(index, width) - 10)
                }
            }
            .overlay {
                if isFocused {
                    RoundedRectangle(cornerRadius: 15.5, style: .circular)
                        .strokeBorder(tint.opacity(0.35), lineWidth: 2)
                        .padding(-3.5)
                }
            }
            .animation(.snappy(duration: 0.16), value: index)
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let stop = nearest(drag.location.x, width)
                        guard stop != index else { return }
                        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
                        preview(stop)
                    }
                    .onEnded { choose(nearest($0.location.x, width)) }
            )
        }
        .frame(height: Self.height)
    }

    /// The centre of a stop; a lone one sits at the strong end.
    private func x(_ stop: Int, _ width: CGFloat) -> CGFloat {
        let inset = Self.height / 2
        guard stops.count > 1 else { return width - inset }
        return inset + CGFloat(stop) * (width - 2 * inset) / CGFloat(stops.count - 1)
    }

    private func nearest(_ point: CGFloat, _ width: CGFloat) -> Int {
        stops.indices.min { abs(x($0, width) - point) < abs(x($1, width) - point) } ?? 0
    }
}

/// "Auto" with a 28 × 16 switch after it.
private struct SmallSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 6) {
                configuration.label
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.textSecondary)
                Capsule()
                    .fill(configuration.isOn ? Theme.accent : Theme.borderStrong)
                    .frame(width: 28, height: 16)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(.white).frame(width: 12, height: 12).padding(2)
                    }
                    .animation(.snappy(duration: 0.16), value: configuration.isOn)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}
