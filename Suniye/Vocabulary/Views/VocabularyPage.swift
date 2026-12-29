import SwiftUI

/// The user's words and the words learned from their corrections. The Cohere
/// speech models and Magic Format use them.
struct VocabularyPage: View {
    @Bindable var appState: AppState

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var vocabularyDraft = ""
    @State private var isAddingWord = false
    @FocusState private var isWordFieldFocused: Bool

    var body: some View {
        SettingsForm(title: MainWindowSection.vocabulary.title) {
            wordsSection
        }
    }

    /// The switch first, then the words, so the footer that explains the
    /// words sits under them.
    private var wordsSection: some View {
        SettingsSection {
            ToggleSettingRow(.keepLearning, in: appState, isOn: $appState.learnFromEditsEnabled)

            SettingsCustomRow(anchor: .vocabulary) {
                VStack(alignment: .leading, spacing: 12) {
                    // Inline, not a sheet: adding five words should be five
                    // keystrokes and no dismissals, so the field stays open and
                    // focused after Add. It sits above the words, so a long
                    // list never pushes it out of view.
                    if isAddingWord {
                        HStack(spacing: 8) {
                            TextField("Word or phrase", text: $vocabularyDraft)
                                .textFieldStyle(.roundedBorder)
                                .frame(maxWidth: 260)
                                .focused($isWordFieldFocused)
                                .onSubmit(addTerm)
                                .onExitCommand(perform: stopAddingWords)
                                .onAppear { isWordFieldFocused = true }

                            Button("Add", action: addTerm)
                                .disabled(vocabularyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                            Button("Done", action: stopAddingWords)
                                .buttonStyle(.borderless)
                        }
                        .transition(.opacity)
                    } else {
                        Button("Add a Word") {
                            withAnimation(SettingsMotion.curve(reduceMotion: reduceMotion)) {
                                isAddingWord = true
                            }
                        }
                        .transition(.opacity)
                    }

                    if !appState.vocabularyTerms.isEmpty {
                        // A word that is added or removed scales in or out where
                        // it sits, and the words after it move to their places.
                        FlowLayout(spacing: 6) {
                            ForEach(appState.vocabularyTerms, id: \.self) { term in
                                VocabularyTag(
                                    term: term,
                                    isAutoLearned: appState.isAutoLearnedVocabularyTerm(term)
                                ) {
                                    withAnimation(SettingsMotion.curve(reduceMotion: reduceMotion)) {
                                        appState.removeVocabularyTerm(term)
                                    }
                                }
                                .transition(.opacity.combined(with: .scale(scale: 0.9)))
                            }
                        }
                    }
                }
            }
        } footer: {
            if let note = SettingsRowID.vocabulary.info {
                Text(note)
            }
        }
    }

    private func addTerm() {
        withAnimation(SettingsMotion.curve(reduceMotion: reduceMotion)) {
            appState.addVocabularyTerm(vocabularyDraft)
        }
        vocabularyDraft = ""
        isWordFieldFocused = true
    }

    private func stopAddingWords() {
        vocabularyDraft = ""
        withAnimation(SettingsMotion.curve(reduceMotion: reduceMotion)) {
            isAddingWord = false
        }
    }
}

struct VocabularyTag: View {
    let term: String
    var isAutoLearned = false
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            if isAutoLearned {
                Image(systemName: "sparkles")
                    .font(.system(size: 9))
                    .foregroundStyle(MainWindowPalette.secondaryText)
                    .help("Learned from your edits")
            }

            // One line, cut in the middle: a long phrase must not push its own
            // remove button out of the card.
            Text(term)
                .font(AppTypography.callout)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 240, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .help(term)

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(MainWindowPalette.secondaryText)
                    // The glyph stays small; the hit area does not.
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle(pressedScale: 0.85))
            .accessibilityLabel("Remove \(term)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Capsule()
                .fill(MainWindowPalette.selectedFill)
        )
        .overlay(
            Capsule()
                .stroke(MainWindowPalette.cardStroke, lineWidth: 0.5)
        )
    }
}
