import ImageIO
import QuickLook
import SwiftUI

/// The snapshots of a meeting under its notes, two to a row, in time order.
struct MeetingSnapshotsView: View {
    let meetings: MeetingCoordinator
    let actions: MeetingActions
    let id: UUID
    let snapshots: [MeetingSnapshot]
    @State private var previewing: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Snapshots")
                .font(AppTypography.bodyMedium)
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(snapshots) { snapshot in
                        MeetingSnapshotThumbnail(url: url(of: snapshot), caption: Self.caption(of: snapshot)) {
                            previewing = url(of: snapshot)
                        }
                        .contextMenu {
                            Button("Delete Snapshot") {
                                actions.deleteSnapshot(snapshot.id, of: id, meetings: meetings)
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 280)
        }
        .quickLookPreview($previewing, in: snapshots.map(url))
    }

    private func url(of snapshot: MeetingSnapshot) -> URL {
        meetings.snapshotImageURL(snapshot.id, of: id)
    }

    /// "Snapshot · 12:04", the recorded time of the capture.
    static func caption(of snapshot: MeetingSnapshot) -> String {
        "Snapshot · \(MeetingTranscript.clock(Double(snapshot.position) / Double(MeetingAudioFormat.sampleRate)))"
    }
}

private struct MeetingSnapshotThumbnail: View {
    let url: URL
    let caption: String
    let open: () -> Void
    @State private var image: CGImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(MainWindowPalette.secondaryText.opacity(0.08))
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            Text(numbers: caption)
                .font(AppTypography.caption)
                .foregroundStyle(MainWindowPalette.secondaryText)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .focusable()
        .onKeyPress(.space) {
            open()
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(caption)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { open() }
        .task(id: url) {
            let thumbnail = await Self.thumbnail(of: url)
            if !Task.isCancelled {
                image = thumbnail
            }
        }
    }

    @concurrent
    private static func thumbnail(of url: URL) async -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 640,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
