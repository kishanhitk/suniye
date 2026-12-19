import SwiftUI

/// The Download button of the local model, or its progress.
struct MeetingModelDownload: View {
    let appState: AppState

    var body: some View {
        switch appState.localGemmaInstallState {
        case .downloading, .verifying:
            VStack(spacing: 8) {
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
