import SwiftUI
import UIKit

/// One transcript, to read, copy, share or delete.
struct TranscriptView: View {
    let transcript: Transcript
    let delete: () -> Void
    @State private var confirmsDelete = false
    @State private var copied = false
    @State private var showsOriginal = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(Self.dateLine(transcript.date))
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Text(shownText)
                    .font(.system(size: 22))
                    .lineSpacing(9)
                    .tracking(-0.2)
                    .textSelection(.enabled)
                    .contentTransition(.opacity)
                if transcript.original != nil {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) { showsOriginal.toggle() }
                    } label: {
                        Text(showsOriginal ? "Show formatted" : "Show original")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Palette.ink)
                            .padding(.horizontal, 14)
                            .frame(height: 34)
                            .background(Palette.badge, in: .capsule)
                            .frame(height: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .bottomBar) {
                Button("Delete", systemImage: "trash") { confirmsDelete = true }
                ShareLink(item: shownText)
            }
            ToolbarSpacer(.flexible, placement: .bottomBar)
            ToolbarItem(placement: .bottomBar) {
                Button(action: copy) {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .labelStyle(.titleAndIcon)
                        .fontWeight(.semibold)
                        .foregroundStyle(Palette.onPrimary)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.glassProminent)
                .tint(Palette.primary)
            }
        }
        .confirmationDialog("Delete this transcript?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive, action: delete)
        }
        .sensoryFeedback(.success, trigger: copied) { _, now in now }
    }

    private func copy() {
        UIPasteboard.general.string = shownText
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }

    /// The words before Magic Format while the user asks for them, and the text otherwise.
    private var shownText: String {
        showsOriginal ? transcript.original ?? transcript.text : transcript.text
    }

    /// "Today at 10:12 AM", "Yesterday at 6:40 PM", "Dec 7, 2026 at 4:05 PM".
    private static func dateLine(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter.string(from: date)
    }
}
