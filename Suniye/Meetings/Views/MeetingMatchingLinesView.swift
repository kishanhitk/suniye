import SwiftUI

/// The popover of a summary line that the model wrote: the transcript lines
/// that share its words. A time, or Play, plays from that line on the
/// Transcript tab while the audio is on the Mac.
struct MeetingMatchingLinesView: View {
    let lines: [MeetingTranscriptLine]
    let canPlay: Bool
    let play: (UUID) -> Void
    let show: ([UUID]) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Matching lines")
                .font(AppTypography.calloutMedium)
                .foregroundStyle(MainWindowPalette.secondaryText)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
                ForEach(lines, id: \.id) { line in
                    GridRow {
                        Button {
                            canPlay ? play(line.id) : show([line.id])
                        } label: {
                            Text(verbatim: line.time)
                                .monospaced()
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(MainWindowPalette.secondaryText)
                        .help(canPlay ? "Play from \(line.time)" : "Show in Transcript")
                        if case let .speech(speaker?) = line.kind {
                            Text(speaker.speakerLabel)
                                .fontWeight(.semibold)
                                .foregroundStyle(speaker == .you ? Color.accentColor : MainWindowPalette.secondaryText)
                        }
                        Text(line.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .font(AppTypography.body)
            HStack(spacing: 8) {
                if canPlay, let first = lines.first {
                    Button {
                        play(first.id)
                    } label: {
                        Label("Play", systemImage: "play.fill")
                    }
                }
                Button("Show in Transcript") { show(lines.map(\.id)) }
            }
        }
        .padding(16)
        .frame(width: 340, alignment: .leading)
    }
}
