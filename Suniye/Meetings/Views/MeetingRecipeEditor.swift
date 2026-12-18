import AppKit
import SwiftUI

/// Edits the recipes. Changes stay drafts until Done.
struct MeetingRecipeEditor: View {
    let asks: MeetingAsks
    /// The editor opens with a new recipe selected.
    let startsWithNewRecipe: Bool
    /// Where a new recipe is used: the page that opened the editor.
    let newRecipeScope: MeetingRecipe.Scope
    private static let textInset = NSTextContainer().lineFragmentPadding

    @Environment(\.dismiss) private var dismiss
    @State private var drafts: [MeetingRecipe] = []
    @State private var selectedID: String?
    @State private var saveError: String?
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Recipes")
                .font(AppTypography.cardTitle)
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    recipeList
                    Button("New Recipe", action: addRecipe)
                }
                .frame(width: 180, alignment: .topLeading)
                if let index = selectedIndex {
                    editor(for: index)
                } else {
                    Spacer()
                }
            }
            HStack {
                if let index = selectedIndex {
                    if let shipped = drafts[index].shipped {
                        Button("Reset to Default") {
                            drafts[index] = shipped
                        }
                        .disabled(drafts[index] == shipped)
                    } else {
                        Button("Delete Recipe", role: .destructive) {
                            let id = drafts[index].id
                            drafts.removeAll { $0.id == id }
                            selectedID = drafts.first?.id
                        }
                    }
                }
                Spacer()
                Button("Done") { save() }
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large)
            }
        }
        .disabled(saving)
        .padding(20)
        .frame(width: 600, height: 460)
        .task {
            drafts = asks.recipes
            if startsWithNewRecipe {
                addRecipe()
            } else {
                selectedID = drafts.first?.id
            }
        }
        .alert("Couldn’t save the recipes", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("OK") {}
        } message: {
            Text(saveError ?? "")
        }
    }

    private var selectedIndex: Int? {
        drafts.firstIndex { $0.id == selectedID }
    }

    private var recipeList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(drafts.filter(\.isBuiltIn)) { recipe in
                    row(recipe)
                }
                if drafts.contains(where: { !$0.isBuiltIn }) {
                    Divider()
                        .padding(.vertical, 4)
                    ForEach(drafts.filter { !$0.isBuiltIn }) { recipe in
                        row(recipe)
                    }
                }
            }
            .padding(4)
        }
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor))
        )
    }

    private func row(_ recipe: MeetingRecipe) -> some View {
        let isSelected = recipe.id == selectedID
        return Button { selectedID = recipe.id } label: {
            Text(recipe.name)
                .lineLimit(1)
                .padding(.vertical, 5)
                .padding(.horizontal, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isSelected ? Color.accentColor : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func editor(for index: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Name")
                    .font(AppTypography.caption)
                    .foregroundStyle(MainWindowPalette.secondaryText)
                TextField("Name", text: $drafts[index].name)
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
            }
            if !drafts[index].isBuiltIn {
                HStack(spacing: 10) {
                    Text("Use in")
                        .font(AppTypography.caption)
                        .foregroundStyle(MainWindowPalette.secondaryText)
                    Picker("Use in", selection: $drafts[index].scope) {
                        ForEach(MeetingRecipe.Scope.allCases, id: \.self) { scope in
                            Text(scope.title).tag(scope)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("Instructions")
                    .font(AppTypography.caption)
                    .foregroundStyle(MainWindowPalette.secondaryText)
                TextEditor(text: $drafts[index].instructions)
                    .font(AppTypography.body)
                    .scrollContentBackground(.hidden)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 6 - Self.textInset)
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
    }

    private func addRecipe() {
        let recipe = MeetingRecipe(id: UUID().uuidString, name: "New recipe", instructions: "", scope: newRecipeScope)
        drafts.append(recipe)
        selectedID = recipe.id
    }

    /// Done keeps the drafts; with no change it only closes.
    private func save() {
        guard drafts != asks.recipes else {
            dismiss()
            return
        }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await asks.saveRecipes(drafts)
                dismiss()
            } catch {
                if case let .emptyName(recipeID) = error as? MeetingRecipeError {
                    selectedID = recipeID
                }
                saveError = error.localizedDescription
            }
        }
    }
}
