import Foundation

/// One recorded pose and presence sample for every body in a Creator MOCAP SCENE.
public struct USDZMocapFrameClock: Sendable
{
    private let frames: [(start: TimeInterval, sample: TimeInterval)]

    public init?(rigs: some Sequence<USDZSkeletalRig>)
    {
        var keys: Set<TimeInterval> = []
        for rig in rigs
        {
            guard let visibility = rig.visibility else { continue }
            keys.formUnion(rig.translations.times)
            keys.formUnion(rig.rotations.times)
            keys.formUnion(rig.scales.times)
            keys.formUnion(visibility.samples.map(\.time))
        }
        guard !keys.isEmpty else { return nil }
        // Creator writes a pose at every capture tick. Model I/O timestamps use
        // tick * interval, while USD visibility uses tick / rate. Reconcile the
        // two Double representations only for keys on that grid.
        let interval = keys.lazy.filter { $0 > 0 }.min()
        let rate = interval.map { 1 / $0 }
        var samplesByStart: [TimeInterval: TimeInterval] = [:]
        for key in keys
        {
            var start = key
            if let interval, let rate, rate.isFinite
            {
                let tick = (key / interval).rounded()
                if tick * interval == key { start = tick / rate }
            }
            samplesByStart[start] = max(samplesByStart[start] ?? start, key)
        }
        frames = samplesByStart.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    public func sampleTime(at seconds: TimeInterval) -> TimeInterval
    {
        var lower = 0
        var upper = frames.count
        while lower < upper
        {
            let middle = lower + (upper - lower) / 2
            if frames[middle].start <= seconds { lower = middle + 1 }
            else { upper = middle }
        }
        return frames[max(0, lower - 1)].sample
    }
}

/// Held visibility samples in seconds relative to the stage start.
public struct USDZRigVisibility: Codable, Sendable
{
    struct Sample: Codable, Sendable
    {
        let time: TimeInterval
        let isVisible: Bool
    }

    /// Stable capture identity authored on a tracked slot. Detector-only slots omit it.
    public let trackID: UInt64?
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
