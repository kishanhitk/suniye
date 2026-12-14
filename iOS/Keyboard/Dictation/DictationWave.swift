import Observation
import SwiftUI

/// What the pill's dot wave draws. With no stage, the wave is not in the view tree and draws no
/// frames.
@Observable
final class DictationWaveModel {
    var stage: DotScopeStage?
    /// A new dictation starts a new wave, so that its strands unfold again.
    private(set) var generation = 0
    private(set) var tuning = DotScope.Tuning()

    /// The Mac's dot pitch and turns per point, on a grid as wide as the pill's wave.
    func begin(width: CGFloat) {
        var tuning = DotScope.Tuning()
        tuning.columns = max(Int((Float(width) - 6) / tuning.spacing), tuning.rows)
        tuning.helixCycles *= Float(tuning.columns) / Float(DotScope.Tuning().columns)
        self.tuning = tuning
        generation += 1
        stage = .listening
    }
}

struct DictationWave: View {
    let model: DictationWaveModel
    let voice: DotScopeVoice
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let stage = model.stage {
            DotScopeField(stage: stage, palette: .dictation, voice: voice, reduceMotion: reduceMotion, tuning: model.tuning)
                .id(model.generation)
        }
    }
}
