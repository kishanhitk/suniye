import SwiftUI

/// The Transcript tab of a meeting: the player bar while the meeting's audio
/// is on the Mac, and the transcript with the lines that play marked. The
/// position changes ten times a second, so only this view reads it.
struct MeetingTranscriptPane: View {
    let playback: MeetingPlayback
    let id: UUID
    let segments: [MeetingSegment]
    let lines: [MeetingTranscriptLine]
    let hasSpeakers: Bool
    let timeline: MeetingTimeline
    let hasAudio: Bool
    var reveal: MeetingTranscriptReveal?
    let isEditable: Bool
    let edited: (_ texts: [UUID: String], _ ended: Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if hasAudio {
                MeetingPlayerBar(playback: playback, id: id, timeline: timeline)
            }
            MeetingTranscriptView(
                lines: lines,
                hasSpeakers: hasSpeakers,
                isEditable: isEditable,
                marked: marked,
                follow: MeetingTranscriptFollow(moves: moves, reveals: reveal?.count ?? 0),
                seek: hasAudio && !playback.isBlocked ? seek : nil,
                edited: edited
            )
            .padding(.horizontal, -MeetingTranscriptView.markOverhang)
        }
    }

    private var moves: Int {
        playback.meetingID == id ? playback.moves : 0
    }

    /// The lines that Show in Transcript chose, until the playback moves.
    /// Else no line is marked until the audio plays or its position moves.
    private var marked: Set<UUID> {
        if let reveal, reveal.moves == moves {
            return reveal.lines
        }
        guard hasAudio, playback.meetingID == id, playback.moves > 0 else { return [] }
        return MeetingPlayback.playingLines(at: Int(playback.position * Double(MeetingAudioFormat.sampleRate)), in: segments)
    }

    private func seek(_ lineID: UUID) {
        guard let segment = segments.first(where: { $0.id == lineID }) else { return }
        playback.play(segment, of: id)
    }
}

/// The transcript lines that Show in Transcript marks.
struct MeetingTranscriptReveal: Equatable {
    let lines: Set<UUID>
    /// The playback's moves when the lines were chosen: a later move marks
    /// the lines that play instead.
    let moves: Int
    /// Goes up at each Show in Transcript, so the view scrolls to the lines
    /// again.
    let count: Int
}

/// Play or pause, the position, and the time as the lines show it.
struct MeetingPlayerBar: View {
    let playback: MeetingPlayback
    let id: UUID
    let timeline: MeetingTimeline
    /// A drag moves the audio when it ends; until then the bar shows this.
    @State private var dragged: TimeInterval?
    @State private var isDragging = false

    var body: some View {
        HStack(spacing: 10) {
            Button(action: playOrPause) {
                MeetingIcon(systemName: isPlaying ? "pause.fill" : "play.fill")
            }
            .buttonStyle(.plain)
            .disabled(playback.isBlocked || isFailed)
            .help(isPlaying ? "Pause (Space)" : "Play (Space)")
            .accessibilityLabel(isPlaying ? "Pause" : "Play")
            if isFailed {
                Text("Couldn’t play the audio.")
                    .font(AppTypography.callout)
                    .foregroundStyle(MainWindowPalette.secondaryText)
                Spacer(minLength: 0)
            } else {
                Slider(value: Binding(get: { dragged ?? position }, set: move), in: 0 ... max(duration, 1)) { editing in
                    isDragging = editing
                    if !editing, let dragged {
                        playback.seek(to: dragged)
                        self.dragged = nil
                    }
                }
                .controlSize(.small)
                .disabled(!isOpen)
                .accessibilityLabel("Position")
                .accessibilityValue("\(clock(dragged ?? position)) of \(clock(duration))")
                Text(numbers: "\(clock(dragged ?? position)) / \(clock(duration))")
                    .font(AppTypography.callout)
                    .foregroundStyle(MainWindowPalette.secondaryText)
            }
        }
        .frame(height: AppMetrics.iconButtonSize)
        .background(MeetingSpaceKey(action: playOrPause))
        .onAppear { playback.open(id) }
    }

    private var isOpen: Bool {
        playback.meetingID == id
    }

    private var isPlaying: Bool {
        isOpen && playback.isPlaying
    }

    private var isFailed: Bool {
        isOpen && playback.failed
    }

    private var position: TimeInterval {
        isOpen ? playback.position : 0
    }

    private var duration: TimeInterval {
        isOpen ? playback.duration : 0
    }

    /// The time on the wall clock, as the lines show it: the paused time
    /// counts.
    private func clock(_ audioSeconds: TimeInterval) -> String {
        MeetingTranscript.clock(timeline.wallSeconds(forAudioSeconds: audioSeconds))
    }

    /// A drag waits for its end; a key or VoiceOver moves the audio at once.
    private func move(_ time: TimeInterval) {
        if isDragging {
            dragged = time
        } else {
            playback.seek(to: time)
        }
    }

    private func playOrPause() {
        guard !playback.isBlocked, !isFailed else { return }
        if isPlaying {
            playback.pause()
        } else {
            playback.open(id)
            playback.play()
        }
    }
}
