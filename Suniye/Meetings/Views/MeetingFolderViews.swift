import SwiftUI

/// Add to Folder in a meeting's menus: each folder, with a checkmark on the
/// folders that hold the meeting, then New Folder….
struct MeetingAddToFolderMenu: View {
    let meetingID: UUID
    let meetings: MeetingCoordinator
    let actions: MeetingActions

    var body: some View {
        Menu("Add to Folder") {
            ForEach(meetings.folders) { folder in
                Toggle(folder.name, isOn: Binding(
                    get: { folder.meetingIDs.contains(meetingID) },
                    set: { actions.setFolder(folder.id, contains: $0, for: meetingID, meetings: meetings) }
                ))
            }
            if !meetings.folders.isEmpty {
                Divider()
            }
            Button("New Folder…") { actions.namingFolder = .new(adding: meetingID) }
        }
    }
}

/// The ··· button of a folder's list: rename, delete, and stop adding a
/// series.
struct MeetingFolderMenu: View {
    let folder: MeetingFolder
    let meetings: MeetingCoordinator
    let actions: MeetingActions

    var body: some View {
        Menu {
            Button("Rename Folder…") { actions.namingFolder = .rename(folder) }
            Button("Delete Folder…") { actions.deletingFolder = folder }
            if !folder.addsSeries.isEmpty {
                Divider()
                ForEach(folder.addsSeries, id: \.self) { seriesID in
                    Button("Stop Adding \(meetings.seriesTitle(seriesID) ?? "This Series")") {
                        Task { await actions.answerSeries(seriesID, adds: false, in: folder.id, meetings: meetings) }
                    }
                }
            }
        } label: {
            MeetingIcon(systemName: "ellipsis.circle")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Folder")
    }
}

/// New Folder and Rename Folder.
struct MeetingFolderNameSheet: View {
    let meetings: MeetingCoordinator
    let naming: MeetingActions.FolderNaming
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var failure: String?
    @State private var isSaving = false

    init(meetings: MeetingCoordinator, naming: MeetingActions.FolderNaming) {
        self.meetings = meetings
        self.naming = naming
        if case let .rename(folder) = naming {
            _name = State(initialValue: folder.name)
        } else {
            _name = State(initialValue: "")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(AppTypography.bodyMedium)
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
                .onChange(of: name) { failure = nil }
            if let message = isTaken ? MeetingFolders.nameTakenMessage : failure {
                Text(message)
                    .font(AppTypography.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSaving)
                Button(actionTitle, action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
        }
        .padding(20)
        .frame(width: 320)
        .interactiveDismissDisabled(isSaving)
    }

    private var title: String {
        if case .rename = naming { "Rename Folder" } else { "New Folder" }
    }

    private var actionTitle: String {
        if case .rename = naming { "Rename" } else { "Create" }
    }

    private var renamed: UUID? {
        if case let .rename(folder) = naming { folder.id } else { nil }
    }

    private var isTaken: Bool {
        MeetingFolders.isTaken(name, in: meetings.folders, excluding: renamed)
    }

    private var canSave: Bool {
        !MeetingFolders.trimmed(name).isEmpty && !isTaken && !isSaving
    }

    private func save() {
        guard canSave else { return }
        isSaving = true
        Task {
            do {
                switch naming {
                case let .new(adding):
                    let id = try await meetings.createFolder(named: name, adding: adding)
                    if adding == nil {
                        meetings.listScope = .folder(id)
                    }
                case let .rename(folder):
                    try await meetings.renameFolder(folder.id, to: name)
                }
                dismiss()
            } catch {
                failure = error.localizedDescription
                isSaving = false
            }
        }
    }
}
