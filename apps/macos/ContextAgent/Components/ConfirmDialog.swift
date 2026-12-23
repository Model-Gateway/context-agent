import SwiftUI

/// A button of a `confirm` dialog; Cancel comes by itself.
struct DialogButton {
    var title: String
    var isDestructive = false
    var action: @MainActor () -> Void

    init(_ title: String, isDestructive: Bool = false, action: @escaping @MainActor () -> Void) {
        self.title = title
        self.isDestructive = isDestructive
        self.action = action
    }
}

extension View {
    /// Asks before doing something, in the app's own style. The last button
    /// is the main one: Return presses it, unless it cannot be undone.
    func confirm(_ title: String, isPresented: Binding<Bool>, message: String, buttons: [DialogButton], cancel: (@MainActor () -> Void)? = nil) -> some View {
        sheet(isPresented: isPresented) {
            ConfirmDialog(title: title, message: message, buttons: buttons, cancel: cancel)
        }
    }

    /// The same about something: the dialog keeps its words while it closes.
    func confirm<Item: Identifiable>(_ item: Binding<Item?>, dialog: @escaping (Item) -> ConfirmDialog) -> some View {
        sheet(item: item, content: dialog)
    }
}

struct ConfirmDialog: View {
    let title: String
    let message: String
    let buttons: [DialogButton]
    var cancel: (@MainActor () -> Void)?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.app(size: 14, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .font(Theme.Font.secondary)
                .foregroundStyle(Theme.textSecondary)
                .lineSpacing(2)
            // Side by side, or stacked where the names are long.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    cancelButton()
                    ForEach(buttons.indices, id: \.self) { button($0) }
                }
                VStack(spacing: 8) {
                    ForEach(buttons.indices.reversed(), id: \.self) { button($0, fills: true) }
                    cancelButton(fills: true)
                }
            }
            .padding(.top, 14)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 16)
        .frame(width: 400)
        .background(Theme.sheet)
        .interactiveDismissDisabled(cancel != nil)
    }

    private func cancelButton(fills: Bool = false) -> some View {
        Button("Cancel") {
            dismiss()
            cancel?()
        }
        .buttonStyle(AppButtonStyle(fillsWidth: fills))
        .keyboardShortcut(.cancelAction)
    }

    private func button(_ index: Int, fills: Bool = false) -> some View {
        let button = buttons[index]
        let isMain = index == buttons.count - 1
        return Button(button.title) {
            dismiss()
            button.action()
        }
        .buttonStyle(AppButtonStyle(kind: button.isDestructive ? .destructive : isMain ? .primary : .outline, fillsWidth: fills))
        .keyboardShortcut(isMain && !button.isDestructive ? .defaultAction : nil)
    }
}

#Preview("Confirm") {
    ConfirmDialog(
        title: "Discard your changes to app.py?", message: "This puts the file back to your last commit. It can’t be undone.",
        buttons: [DialogButton("Discard changes", isDestructive: true) {}]
    )
}
