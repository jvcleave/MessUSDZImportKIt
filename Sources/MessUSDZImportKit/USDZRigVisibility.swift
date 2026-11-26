import Foundation

/// Held visibility samples in seconds relative to the stage start.
public struct USDZRigVisibility: Codable, Sendable
{
    struct Sample: Codable, Sendable
    {
        let time: TimeInterval
        let isVisible: Bool
    }

    let samples: [Sample]

    var isValid: Bool
    {
        (1 ... 16384).contains(samples.count) && samples.allSatisfy { $0.time.isFinite }
            && zip(samples, samples.dropFirst()).allSatisfy { $0.time < $1.time && $0.isVisible != $1.isVisible }
    }

    var byteCount: Int { samples.count * MemoryLayout<Sample>.stride }

    public func isVisible(at seconds: TimeInterval) -> Bool
    {
        guard seconds.isFinite, let first = samples.first, let last = samples.last else { return false }
        if seconds <= first.time { return first.isVisible }
        if seconds >= last.time { return last.isVisible }
        var lower = 0
        var upper = samples.count - 1
        while upper - lower > 1
        {
            let middle = (lower + upper) / 2
            if samples[middle].time <= seconds { lower = middle }
            else { upper = middle }
        }
        return samples[lower].isVisible
    }
}
