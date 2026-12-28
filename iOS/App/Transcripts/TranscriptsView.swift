import SwiftUI

/// The app's home: every dictation, newest first, grouped by day.
struct TranscriptsView: View {
    let library: TranscriptLibrary
    let installer: NanoInstaller?
    @State private var query = ""
    @State private var path: [Route] = []
    @State private var tryingKeyboard = false

    enum Route: Hashable {
        case transcript(Transcript)
        case settings
    }

    var body: some View {
        NavigationStack(path: $path) {
            content
                .navigationTitle("Transcripts")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        NavigationLink(value: Route.settings) {
                            Image(systemName: "gearshape")
                        }
                        .accessibilityLabel("Settings")
                    }
                    if !library.transcripts.isEmpty {
                        DefaultToolbarItem(kind: .search, placement: .bottomBar)
                    }
                }
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case .transcript(let transcript):
                        TranscriptView(transcript: transcript) {
                            library.delete(transcript)
                            path.removeAll()
                        }
                    case .settings:
                        SettingsView(library: library, installer: installer)
                    }
                }
        }
        .sheet(isPresented: $tryingKeyboard) {
            TryKeyboardSheet(library: library)
        }
    }

    @ViewBuilder
    private var content: some View {
        if library.transcripts.isEmpty {
            EmptyTranscripts { tryingKeyboard = true }
        } else {
            let days = library.days(matching: query)
            List {
                ForEach(days) { day in
                    Section(day.title) {
                        ForEach(day.transcripts) { transcript in
                            NavigationLink(value: Route.transcript(transcript)) {
                                TranscriptRow(transcript: transcript)
                            }
                            .swipeActions {
                                Button("Delete", systemImage: "trash", role: .destructive) {
                                    library.delete(transcript)
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .searchable(text: $query, prompt: Text("Search transcripts"))
            .overlay {
                if days.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
    }
}

private struct TranscriptRow: View {
    let transcript: Transcript

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(transcript.text)
                .font(.body)
                .lineLimit(2)
            Text(transcript.date, format: .dateTime.hour().minute())
                .font(.footnote)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

private struct EmptyTranscripts: View {
    let tryIt: () -> Void

    var body: some View {
        ContentUnavailableView {
            VStack(spacing: 24) {
                SuniyeMark(size: 64)
                Text("No transcripts yet")
                    .font(.title3.weight(.semibold))
            }
        } description: {
            Text("Switch to the Suniye keyboard in any app to dictate. Everything you say shows up here.")
        } actions: {
            Button("Try it here", action: tryIt)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .fontWeight(.semibold)
                .tint(.primary)
        }
    }
}
