import SwiftUI

/// The Ask field under a meeting page. Return asks, and ⌘J goes to the
/// field. "/" as the first character opens the recipes. When no model can
/// answer, the field shows dimmed, and a click on it or ⌘J shows why.
/// A button above the empty Ask field: a recipe, or "What did I miss?".
struct MeetingAskChip: Identifiable {
    let id: String
    let title: String
    let run: () -> Void
}

struct MeetingAskComposer: View {
    let placeholder: String
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    /// False: no model can answer.
    let hasModel: Bool
    /// False until the page has read what an Ask reads.
    let canAsk: Bool
    /// The recipes of the "/" menu, in order.
    let recipes: [MeetingRecipe]
    /// The buttons above the empty field; none while an Ask shows.
    let chips: [MeetingAskChip]
    let ask: (String) -> Void
    let run: (MeetingRecipe) -> Void
    let newRecipe: () -> Void
    let editRecipes: () -> Void
    let showNeedsModel: () -> Void
    @State private var highlighted = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if text.isEmpty, !chips.isEmpty, hasModel {
                HStack(spacing: 8) {
                    ForEach(chips) { chip in
                        Button(chip.title, action: chip.run)
                            .buttonStyle(.bordered)
                            .disabled(!canAsk)
                    }
                }
            }
            field
                .overlay(alignment: .bottomLeading) {
                    if showsMenu {
                        menu
                            .alignmentGuide(.bottom) { $0[.bottom] + 48 }
                    }
                }
        }
        .zIndex(1)
        .onChange(of: text) { highlighted = 0 }
    }

    private var field: some View {
        HStack(spacing: 10) {
            Image(systemName: "bubble.left")
                .foregroundStyle(MainWindowPalette.secondaryText)
                .accessibilityHidden(true)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .focused(focus)
                .disabled(!hasModel || !canAsk)
                .onSubmit(submit)
                .onKeyPress(.upArrow) { move(-1) }
                .onKeyPress(.downArrow) { move(1) }
                .onKeyPress(.tab) {
                    guard showsMenu else { return .ignored }
                    submit()
                    return .handled
                }
                .onKeyPress(.escape) {
                    guard showsMenu else { return .ignored }
                    text = ""
                    return .handled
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

    // MARK: - Recipes menu

    private var showsMenu: Bool {
        text.hasPrefix("/") && focus.wrappedValue
    }

    /// The recipes whose name holds the text after "/".
    private var matches: [MeetingRecipe] {
        let filter = text.dropFirst().trimmingCharacters(in: .whitespaces)
        return filter.isEmpty ? recipes : recipes.filter { $0.name.localizedCaseInsensitiveContains(filter) }
    }

    private func row(_ recipe: MeetingRecipe, highlighted: Bool) -> some View {
        Button { choose(recipe) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(recipe.name)
                Text(recipe.line)
                    .font(AppTypography.caption)
                    .foregroundStyle(highlighted ? Color.white.opacity(0.85) : MainWindowPalette.secondaryText)
                    .lineLimit(1)
            }
            .foregroundStyle(highlighted ? Color.white : Color.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(highlighted ? Color.accentColor : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(highlighted ? .isSelected : [])
        .id(recipe.id)
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Recipes")
                .font(AppTypography.caption)
                .foregroundStyle(MainWindowPalette.secondaryText)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            ScrollViewReader { scroller in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(matches.enumerated()), id: \.element.id) { index, recipe in
                            row(recipe, highlighted: index == highlighted)
                        }
                    }
                }
                .onChange(of: highlighted, initial: true) { _, index in
                    if matches.indices.contains(index) {
                        scroller.scrollTo(matches[index].id)
                    }
                }
            }
            .frame(maxHeight: 320)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
                .padding(.vertical, 4)
            Button("New Recipe…") {
                text = ""
                newRecipe()
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            Button("Edit Recipes…") {
                text = ""
                editRecipes()
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
        }
        .padding(6)
        .frame(width: 360, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.regularMaterial)
                .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(MainWindowPalette.cardStroke)
        )
    }

    private func move(_ step: Int) -> KeyPress.Result {
        guard showsMenu, !matches.isEmpty else { return .ignored }
        highlighted = (highlighted + step + matches.count) % matches.count
        return .handled
    }

    private func submit() {
        if text.hasPrefix("/") {
            if matches.indices.contains(highlighted) {
                choose(matches[highlighted])
            }
            return
        }
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        ask(question)
    }

    private func choose(_ recipe: MeetingRecipe) {
        text = ""
        run(recipe)
    }

    private func open() {
        if hasModel {
            focus.wrappedValue = true
        } else {
            showNeedsModel()
        }
    }
}
