import SwiftUI

/// A practice field for the Suniye keyboard.
struct PracticeField: View {
    @Binding var text: String
    var contentType: UITextContentType?
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text, axis: .vertical)
            .font(.system(size: 17))
            .lineLimit(3...6)
            .focused($focused)
            .textContentType(contentType)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(minHeight: 104, alignment: .topLeading)
            .background(Palette.field, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Palette.fieldEdge, lineWidth: 1)
            }
            .onAppear { focused = true }
            .accessibilityLabel("Practice field")
    }
}

extension TranscriptLibrary {
    /// The keyboard works when it saves a dictation while the practice field is on screen.
    func hasDictation(since date: Date) -> Bool {
        transcripts.first.map { $0.date > date } ?? false
    }
}

/// "Ready to dictate", after the first dictation with the keyboard.
struct ReadyCard: View {
    var body: some View {
        HStack(spacing: 12) {
            SuniyeMark(size: 28)
            Text("Ready to dictate")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Palette.ink)
            Spacer(minLength: 0)
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 22))
                .foregroundStyle(.green)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .frame(height: 58)
        .setupCard()
        .accessibilityElement(children: .combine)
    }
}

/// "Try it here" from the empty transcripts screen.
struct TryKeyboardSheet: View {
    let library: TranscriptLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var since = Date.now

    var body: some View {
        let dictated = library.hasDictation(since: since)
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("Switch to Suniye with the globe key, then tap or hold to talk.")
                    .font(.system(size: 17))
                    .foregroundStyle(Palette.secondary)
                if dictated {
                    ReadyCard()
                        .transition(.opacity)
                }
                PracticeField(text: $text)
                if !dictated {
                    Text("If Suniye asks for Full Access, turn it on in Settings.")
                        .font(.system(size: 15))
                        .foregroundStyle(Palette.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .animation(.easeOut(duration: 0.2), value: dictated)
            .sensoryFeedback(.success, trigger: dictated) { _, now in now }
            .navigationTitle("Try the keyboard")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
    }
}
