import Foundation

/// One weather clock for every display. Change the number of flakes entering at the top;
/// never change the speed, opacity or path of flakes already in flight.
struct NaturalSnowfall {
    enum Mode { case steady, natural, demo }
    static let peak: Float = 1.5
    private(set) var mode = Mode.steady
    private(set) var time = 0.0
    private var from: Float = 1, target: Float = 1
    private var start = 0, duration = 1, next = Int.max
    private var changesUntilClear = 0

    // One sample per second, indexed by the flake's birth time in both Swift and Metal.
    // 256 s covers a full trip at 30 pt/s even on a portrait 6K display.
    private(set) var history = [Float](repeating: 1, count: 256)
    private(set) var maximum: Float = 1
    private(set) var varying = false
    private var travel = 1
    var strength: Float { history[Int(time) & 255] }

    func strength(age: Double) -> Float {
        history[Int(floor(time - min(255, max(0, age)))) & 255]
    }

    mutating func setDisplayHeight(_ height: Double) {
        travel = min(255, Int(ceil((height + 20) / 30)))
        updateRange()
    }

    mutating func setMode(_ newMode: Mode) {
        guard newMode != mode else { return }
        mode = newMode
        switch mode {
        case .steady:
            // Even from a clear spell, resume at the top rather than filling the screen at once.
            transition(to: 1, seconds: 6, hold: nil)
        case .natural:
            changesUntilClear = Int.random(in: 3...5)
            transition(to: 1, seconds: 90, hold: Int.random(in: 480...960))
        case .demo:
            transition(to: Self.peak, seconds: 10, hold: 3)
        }
    }

    private mutating func transition(to value: Float, seconds: Int, hold: Int?) {
        from = strength
        target = value
        start = Int(time)
        duration = seconds
        next = hold.map { start + duration + $0 } ?? Int.max
    }

    private mutating func changeWeather() {
        if mode == .demo {
            if target == Self.peak { transition(to: 0, seconds: 18, hold: travel + 6) }
            else { transition(to: 1, seconds: 16, hold: nil) }
            return
        }
        let level: Float
        if target == 0 {
            changesUntilClear = Int.random(in: 3...5)
            level = Float.random(in: 0.75...1)
        } else if changesUntilClear == 0 {
            transition(to: 0, seconds: Int.random(in: 120...240), hold: Int.random(in: 240...480))
            return
        } else {
            changesUntilClear -= 1
            let heavier = target < 0.8 || (target <= 1 && Bool.random())
            level = heavier ? Float.random(in: 1.2...Self.peak) : Float.random(in: 0.35...0.7)
        }
        transition(to: level, seconds: Int.random(in: 90...180), hold: Int.random(in: 480...960))
    }

    mutating func advance(by dt: Double) {
        let previous = Int(time)
        time += min(dt, 1) // no catch-up after sleep or a manual pause
        let second = Int(time)
        guard second != previous else { return }
        // At a boundary the previous sample is still the starting level of the next ramp.
        history[second & 255] = history[previous & 255]
        if second >= next { changeWeather() }
        let t = min(1, Float(second - start) / Float(duration))
        history[second & 255] = t == 1 ? target : from + (target - from) * t * t * (3 - 2 * t)
        if varying || strength != maximum { updateRange() }
    }

    /// Draw only the prefix that can still be in flight. A clear sky needs no flake draw.
    private mutating func updateRange() {
        var low = strength, high = strength
        for age in 1...travel {
            let value = history[(Int(time) - age) & 255]
            low = min(low, value)
            high = max(high, value)
        }
        maximum = high
        varying = low != high
    }
}
