import SwiftUI

/// The app's push buttons: outlined, filled with the accent colour, or red
/// for what cannot be undone.
struct AppButtonStyle: ButtonStyle {
    enum Kind {
        case outline, primary, destructive
    }

    var kind: Kind = .outline
    /// 28 pt in bars, 32 pt in windows and cards.
    var height: CGFloat = 32
    var fillsWidth = false

    func makeBody(configuration: Configuration) -> some View {
        AppButtonBody(configuration: configuration, style: self)
    }

    fileprivate var fill: Color {
        switch kind {
        case .outline: return Theme.surface
        case .primary: return Theme.accent
        case .destructive: return Theme.danger
        }
    }
}

private struct AppButtonBody: View {
    @Environment(\.isEnabled) private var isEnabled
    let configuration: ButtonStyleConfiguration
    let style: AppButtonStyle
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        configuration.label
            .font(.app(size: style.height < 32 ? 12 : 13, weight: .medium))
            .foregroundStyle(style.kind == .outline ? Theme.textPrimary : isEnabled ? Color.white : Theme.textSecondary)
            .lineLimit(1)
            .padding(.horizontal, style.height < 32 ? 10 : 12)
            .frame(maxWidth: style.fillsWidth ? .infinity : nil)
            .frame(height: style.height)
            // Filled buttons turn grey: white on a pale tint could not be read.
            .background(isEnabled || style.kind == .outline ? style.fill : Theme.disabledFill, in: shape)
            .overlay(shape.fill(overlay))
            .overlay(shape.strokeBorder(style.kind == .outline ? Theme.borderStrong : Color.clear, lineWidth: 1))
            .contentShape(shape)
            .opacity(isEnabled || style.kind != .outline ? 1 : 0.45)
            .onHover { hovering = $0 }
    }

    private var overlay: Color {
        guard isEnabled else { return .clear }
        if configuration.isPressed { return Color.black.opacity(0.12) }
        return hovering ? Color.black.opacity(0.05) : .clear
    }
}

/// The label as it is: `.plain` also fades it when the button is disabled.
struct BareButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}

extension ButtonStyle where Self == AppButtonStyle {
    static var outline: AppButtonStyle { AppButtonStyle() }
    static var primary: AppButtonStyle { AppButtonStyle(kind: .primary) }
    static var destructive: AppButtonStyle { AppButtonStyle(kind: .destructive) }
    static var bar: AppButtonStyle { AppButtonStyle(height: 28) }
}

/// A 16 pt checkbox, alone or with its label.
struct CheckBox: View {
    var isOn: Bool
    var label: String
    var showsLabel = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isOn ? Theme.accent : Theme.surface)
                    .overlay {
                        if isOn {
                            Image(icon: Icons.copied)
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white)
                        } else {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(Theme.borderStrong, lineWidth: 1)
                        }
                    }
                    .frame(width: 16, height: 16)
                if showsLabel {
                    Text(label)
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize()
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(label, isOn: Binding(get: { isOn }, set: { _ in action() }))
        }
    }
}

/// "+38 −4".
struct LineCounts: View {
    var added: Int?
    var removed: Int?
    var weight: Font.Weight = .medium

    var body: some View {
        HStack(spacing: 6) {
            if let added, added > 0 {
                Text(verbatim: "+\(added)").foregroundStyle(Theme.success)
            }
            if let removed, removed > 0 {
                Text(verbatim: "−\(removed)").foregroundStyle(Theme.danger)
            }
        }
        .font(.app(size: 12, weight: weight))
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spoken(added: added, removed: removed))
    }

    static func spoken(added: Int?, removed: Int?) -> String {
        var parts: [String] = []
        if let added { parts.append("\(added) line\(added == 1 ? "" : "s") added") }
        if let removed, removed > 0 { parts.append("\(removed) removed") }
        return parts.joined(separator: ", ")
    }
}

#Preview("App buttons") {
    VStack(alignment: .leading, spacing: 12) {
        HStack {
            Button("Cancel") {}.buttonStyle(.outline)
            Button("Push") {}.buttonStyle(.primary)
            Button("Overwrite and push") {}.buttonStyle(.destructive)
            Button("Push") {}.buttonStyle(.primary).disabled(true)
        }
        CheckBox(isOn: true, label: "Include", showsLabel: true) {}
        CheckBox(isOn: false, label: "Include", showsLabel: true) {}
        LineCounts(added: 38, removed: 4)
    }
    .padding(24)
    .background(Theme.canvas)
}
