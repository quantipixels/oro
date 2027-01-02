import Accelerate

public func rms(_ samples: UnsafeBufferPointer<Float>) -> Float {
    guard let base = samples.baseAddress, !samples.isEmpty else { return 0 }
    var result: Float = 0
    vDSP_rmsqv(base, 1, &result, vDSP_Length(samples.count))
    return result
}

public func rms(_ samples: ArraySlice<Float>) -> Float {
    guard !samples.isEmpty else { return 0 }
    return samples.withUnsafeBufferPointer { rms($0) }
}

/// Cuts silence from both ends, keeping a quarter second around the speech.
/// Returns nothing when no frame is loud enough, so a silent press pastes nothing.
public func trimSilence(_ samples: [Float], sampleRate: Int) -> [Float] {
    let frame = sampleRate / 50
    guard frame > 0, samples.count >= frame else { return [] }
    let limit = samples.count - frame
    let threshold: Float = 0.005

    var first: Int?
    var offset = 0
    while offset <= limit {
        if rms(samples[offset..<(offset + frame)]) > threshold {
            first = offset
            break
        }
        offset += frame
    }
    guard let first else { return [] }

    // Scan inward from the end so frames inside the speech are never re-measured.
    var last = first
    var tailOffset = (limit / frame) * frame
    while tailOffset > first {
        if rms(samples[tailOffset..<(tailOffset + frame)]) > threshold {
            last = tailOffset
            break
        }
        tailOffset -= frame
    }

    let pad = sampleRate / 4
    let start = max(0, first - pad)
    let end = min(samples.count, last + frame + pad)
    var speech: [Float] = []
    speech.reserveCapacity(max(sampleRate, end - start))
    speech.append(contentsOf: samples[start..<end])
    // The model wants at least one second of audio.
    if speech.count < sampleRate {
        speech.append(contentsOf: repeatElement(Float(0), count: sampleRate - speech.count))
    }
    return speech
}
