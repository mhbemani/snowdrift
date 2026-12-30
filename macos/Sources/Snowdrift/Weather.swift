import Foundation

/// Presets sit on top of the five original preferences. Trying several presets, even across
/// launches, leaves the last hand-tuned weather available under Custom.
struct Weather: Equatable {
    enum Preset: String, CaseIterable {
        case gentle, evening, storm, custom

        var title: String {
            switch self {
            case .gentle: "Gentle Snowfall"
            case .evening: "Winter Evening"
            case .storm: "Snowstorm"
            case .custom: "Custom"
            }
        }
    }

    struct Conditions: Equatable {
        var snowfall: Controller.Snowfall
        var wind: Controller.Wind
        var snowColor, flakeSize, pileDepth: Int

        var flakeScale: Float { [0.7, 1, 1.5][flakeSize] }
        var depthScale: Float { [0.5, 1, 1.6][pileDepth] }
    }

    var preset: Preset
    private var custom: Conditions

    var current: Conditions {
        get {
            switch preset {
            case .gentle: Conditions(snowfall: .light, wind: .calm, snowColor: 0, flakeSize: 0, pileDepth: 0)
            case .evening: Conditions(snowfall: .medium, wind: .breeze, snowColor: 1, flakeSize: 1, pileDepth: 1)
            case .storm: Conditions(snowfall: .heavy, wind: .windy, snowColor: 0, flakeSize: 2, pileDepth: 2)
            case .custom: custom
            }
        }
        set {
            // Editing one control starts from what the user sees, including the other four.
            guard newValue != current else { return }
            custom = newValue
            preset = .custom
        }
    }

    @MainActor init(defaults: UserDefaults) {
        func index(_ key: String, fallback: Int = 1, count: Int = 3) -> Int {
            guard let value = defaults.object(forKey: key) as? Int, (0..<count).contains(value) else { return fallback }
            return value
        }
        preset = defaults.string(forKey: "weatherPreset").flatMap(Preset.init(rawValue:)) ?? .custom
        custom = Conditions(snowfall: Controller.Snowfall(rawValue: index("snowfall")) ?? .medium,
                            wind: Controller.Wind(rawValue: index("wind")) ?? .breeze,
                            snowColor: index("snowColor", fallback: 0, count: Controller.snowColors.count),
                            flakeSize: index("flakeSize"), pileDepth: index("pileDepth"))
    }

    func save(to defaults: UserDefaults) {
        if preset == .custom {
            defaults.set(custom.snowfall.rawValue, forKey: "snowfall")
            defaults.set(custom.wind.rawValue, forKey: "wind")
            defaults.set(custom.snowColor, forKey: "snowColor")
            defaults.set(custom.flakeSize, forKey: "flakeSize")
            defaults.set(custom.pileDepth, forKey: "pileDepth")
        }
        defaults.set(preset.rawValue, forKey: "weatherPreset")
    }
}
