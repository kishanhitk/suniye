import SwiftUI

/// The Download button of the local model, under the cause of a failed
/// download, or the progress of the download.
struct MeetingModelDownload: View {
    let appState: AppState
    var alignment = HorizontalAlignment.center

    var body: some View {
        switch appState.localGemmaInstallState {
        case .downloading, .verifying:
            VStack(alignment: alignment, spacing: 8) {
                if let progress = appState.localGemmaInstallProgress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .frame(width: 260)
                }
                Text(numbers: appState.localGemmaInstallStatusText)
                    .font(AppTypography.caption)
                    .foregroundStyle(MainWindowPalette.secondaryText)
                Button("Cancel") { appState.cancelLocalGemmaDownload() }
            }
        case .notInstalled, .failed, .installed, .unavailable:
            VStack(alignment: alignment, spacing: 8) {
                if case let .failed(cause) = appState.localGemmaInstallState {
                    Text(numbers: "Download failed. \(cause)")
                        .font(AppTypography.caption)
                        .foregroundStyle(MainWindowPalette.warningText)
                        .multilineTextAlignment(alignment == .center ? .center : .leading)
                }
                Button {
                    appState.startLocalGemmaDownload()
                } label: {
                    Text(numbers: "Download · \(LocalGemmaDefaults.expectedSizeText)")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!appState.canStartLocalGemmaDownload)
            }
        }
    }
}
