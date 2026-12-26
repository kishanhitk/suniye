import SwiftUI

/// The Ask field under a meeting page. Return asks, and ⌘J goes to the
/// field. When no model can answer, the field shows dimmed, and a click on
/// it or ⌘J shows why.
struct MeetingAskComposer: View {
    let placeholder: String
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    /// False: no model can answer.
    let hasModel: Bool
    /// False until the page has read what an Ask reads.
    let canAsk: Bool
    let ask: (String) -> Void
    let showNeedsModel: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "bubble.left")
                .foregroundStyle(MainWindowPalette.secondaryText)
                .accessibilityHidden(true)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .truncationMode(.tail)
                .focused(focus)
                .disabled(!hasModel || !canAsk)
                .onSubmit {
                    let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !question.isEmpty else { return }
                    ask(question)
                }
            Button(action: open) {
                Text("⌘J")
                    .font(AppTypography.caption)
                    .foregroundStyle(MainWindowPalette.tertiaryText)
            }
            .buttonStyle(.plain)
            .keyboardShortcut("j", modifiers: .command)
            .accessibilityHidden(true)
        }
        .font(AppTypography.body)
        .padding(.horizontal, 14)
        .frame(height: 40)
        .background(
            RoundedRectangle(cornerRadius: AppMetrics.cardCornerRadius, style: .continuous)
                .fill(MainWindowPalette.editorBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppMetrics.cardCornerRadius, style: .continuous)
                .strokeBorder(focus.wrappedValue ? Color.accentColor.opacity(0.6) : MainWindowPalette.cardStroke, lineWidth: focus.wrappedValue ? 2 : 1)
        )
        .opacity(hasModel ? 1 : 0.55)
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
    }

    private func open() {
        if hasModel {
            focus.wrappedValue = true
        } else {
            showNeedsModel()
        }
    }
}
