import SwiftUI

/// Follow-up Email: To, Subject and a body to copy or open in the email app.
/// Suniye sends nothing.
struct MeetingFollowUpEmailSheet: View {
    @State private var editor: MeetingFollowUpEmailEditor
    @Environment(\.dismiss) private var dismiss
    @FocusState private var typesAddress: Bool

    init(meetings: MeetingCoordinator, record: MeetingRecord, summary: String) {
        _editor = State(initialValue: MeetingFollowUpEmailEditor(meetings: meetings, record: record, summary: summary))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Follow-up email")
                .font(AppTypography.cardTitle)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                // A scroll view gives the row no text baseline.
                GridRow(alignment: .top) {
                    label("To")
                        .padding(.top, Self.fieldVerticalInset + RecipientChip.verticalPadding)
                    recipientsField
                }
                GridRow(alignment: .firstTextBaseline) {
                    label("Subject")
                    TextField("Subject", text: $editor.subject)
                        .textFieldStyle(.plain)
                        .labelsHidden()
                        .padding(.horizontal, Self.fieldInset)
                        .padding(.vertical, Self.fieldVerticalInset)
                        .fieldBox()
                }
                GridRow {
                    Color.clear
                        .gridCellUnsizedAxes([.horizontal, .vertical])
                    emailBody
                }
            }
            HStack {
                Button {
                    editor.copy()
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .disabled(editor.isWriting)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Open in Mail") {
                    if editor.open() {
                        dismiss()
                    }
                }
                .keyboardShortcut(typesAddress && !editor.addressText.isEmpty ? nil : .defaultAction)
                .disabled(editor.isWriting || editor.showsInvalidAddress)
            }
            if editor.isLong, !editor.isWriting {
                Text("This email is long. Open in Mail copies the text for you to paste into the message.")
                    .font(AppTypography.body)
                    .foregroundStyle(MainWindowPalette.secondaryText)
            }
            if editor.openFailed {
                Text("Couldn’t open an email app. Copy the email and paste it into a new message.")
                    .font(AppTypography.body)
                    .foregroundStyle(MainWindowPalette.errorText)
            }
        }
        .padding(20)
        .frame(width: 560)
        .task {
            await editor.write()
        }
        .onChange(of: editor.meetingIsGone) { _, gone in
            if gone {
                dismiss()
            }
        }
    }

    private static let bodyInset: CGFloat = 8
    /// Where the text of To and Subject starts: under the first letter of
    /// the body, which the text view insets by its 5 pt line fragment
    /// padding.
    private static let fieldInset: CGFloat = bodyInset + 5
    private static let fieldVerticalInset: CGFloat = 5

    private func label(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(MainWindowPalette.secondaryText)
            .gridColumnAlignment(.trailing)
    }

    private var recipientsField: some View {
        ScrollView {
            recipientChips
                .padding(.horizontal, Self.fieldInset)
                .padding(.vertical, Self.fieldVerticalInset)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 96)
        .fixedSize(horizontal: false, vertical: true)
        .fieldBox()
    }

    private var recipientChips: some View {
        FlowLayout(spacing: 6) {
            ForEach(editor.recipients, id: \.address) { recipient in
                RecipientChip(recipient: recipient) { editor.remove(recipient) }
            }
            TextField("", text: $editor.addressText)
                .focused($typesAddress)
                .textFieldStyle(.plain)
                .foregroundStyle(editor.showsInvalidAddress ? MainWindowPalette.errorText : Color.primary)
                .padding(.vertical, RecipientChip.verticalPadding)
                .frame(minWidth: 160)
                .onSubmit { editor.commitAddresses() }
                .onChange(of: editor.addressText) { old, new in
                    if new.count(where: { $0 == "," }) > old.count(where: { $0 == "," }) {
                        editor.commitAddresses()
                    }
                }
        }
    }

    private var emailBody: some View {
        ZStack {
            TextEditor(text: $editor.text)
                .scrollContentBackground(.hidden)
                .padding(Self.bodyInset)
                .disabled(editor.isWriting)
                .opacity(editor.isWriting ? 0 : 1)
            if editor.isWriting {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Writing the email…")
                        .foregroundStyle(MainWindowPalette.secondaryText)
                }
            }
        }
        .frame(height: 300)
        .fieldBox()
    }
}

private extension View {
    func fieldBox() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor))
            )
    }
}

private struct RecipientChip: View {
    static let verticalPadding: CGFloat = 3

    let recipient: MeetingMailRecipient
    let remove: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 4) {
            Text(recipient.label)
            if isHovered {
                Button(action: remove) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(MainWindowPalette.secondaryText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(recipient.label)")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, Self.verticalPadding)
        .background(Capsule().fill(MainWindowPalette.selectedFill))
        .help(recipient.address)
        .onHover { isHovered = $0 }
    }
}
