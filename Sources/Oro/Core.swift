import Foundation
import OroCore
import OroSpeech

// Oro's own values, passed to `OroCore` and `OroSpeech`, which can't read `Config`.

extension Speech {
    init(listening: Bool) {
        self.init(words: Config.Paths.words,
                  tinyAsr: Config.Paths.tinyAsr,
                  tinyAsrQueueLabel: Config.Queue.tinyAsr,
                  listening: listening,
                  endSilence: Int(Config.Recording.endSilence * Double(sampleRate)),
                  warmUpSilence: Int(Config.Warmup.silence * Double(sampleRate))) { log($0) }
    }
}

extension Stages {
    /// Times the steps of a write under this take.
    var mark: Speech.Mark {
        { step, begins in
            let stage: Stage = switch step {
            case .model: .model
            case .wordSpotter: .wordSpotter
            case .wordFixes: .wordFixes
            }
            if begins { self.begin(stage) } else { self.end(stage) }
        }
    }
}

func trimSilence(_ samples: [Float]) -> [Float] {
    OroCore.trimSilence(samples, sampleRate: sampleRate)
}

extension PendingPaste {
    init(window: TimeInterval = Config.LateClick.window, now: @escaping () -> Date = Date.init) {
        self.init(window: window, trigger: Config.LateClick.trigger, now: now)
    }
}
