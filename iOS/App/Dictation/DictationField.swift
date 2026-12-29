import SwiftUI

/// The dot wave at the size of a plate: the Mac's dots at a wider pitch, as many as fit.
struct DictationField: View {
    let stage: DotScopeStage
    let voice: DotScopeVoice
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let pitch: Float = 5

    var body: some View {
        GeometryReader { geometry in
            DotScopeField(stage: stage, palette: .dictation, voice: voice, reduceMotion: reduceMotion, tuning: Self.tuning(for: geometry.size))
                .id("\(geometry.size.width)x\(geometry.size.height)")
        }
    }

    private static func tuning(for size: CGSize) -> DotScope.Tuning {
        let mac = DotScope.Tuning()
        var tuning = mac
        let scale = pitch / mac.spacing
        tuning.spacing = pitch
        tuning.columns = max(Int((Float(size.width) - 6) / pitch), mac.rows)
        tuning.rows = max(Int((Float(size.height) - 6) / pitch) | 1, 3)
        tuning.helixCycles *= Float(tuning.columns) / Float(mac.columns)
        tuning.historySpeed *= scale
        return tuning
    }
}
