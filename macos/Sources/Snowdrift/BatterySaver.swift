import Foundation
import IOKit.ps
import notify

/// A snapshot taken on power changes, never from the render loop. Only the active power
/// source counts: a Mac plugged in with charging on hold is still on external power.
struct PowerState: Equatable {
    enum Source: Equatable {
        case external, battery(percent: Int?), unknown

        static func read() -> Source {
            guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
                  let provider = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return .unknown }
            let type: String
            switch provider as String {
            case kIOPMACPowerKey: return .external
            case kIOPMBatteryPowerKey: type = kIOPSInternalBatteryType
            case kIOPMUPSPowerKey: type = kIOPSUPSType
            default: return .unknown
            }
            if let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
                for source in sources {
                    guard let data = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                          data[kIOPSTypeKey] as? String == type,
                          let current = data[kIOPSCurrentCapacityKey] as? Int,
                          let maximum = data[kIOPSMaxCapacityKey] as? Int,
                          maximum > 0, current >= 0, current <= maximum else { continue }
                    return .battery(percent: Int((100 * Double(current) / Double(maximum)).rounded()))
                }
            }
            // Some sources don't publish a charge estimate, especially just after wake.
            return .battery(percent: nil)
        }

        var description: String {
            switch self {
            case .external: "External power"
            case .battery(let percent): percent.map { "Battery \($0)%" } ?? "Battery power"
            case .unknown: "Power source unknown"
            }
        }
    }

    /// macOS Low Power Mode and the ordinary battery cap use the same pacing.
    enum Mode {
        case normal, saving, lowBattery

        var desktopLimit: Int? {
            switch self {
            case .normal: nil
            case .saving: 30
            case .lowBattery: 20
            }
        }

        var previewFPS: Int {
            switch self {
            case .normal: 30
            case .saving: 15
            case .lowBattery: 0
            }
        }
    }

    let source: Source
    let lowPowerMode: Bool
    let saverEnabled: Bool

    var mode: Mode {
        if saverEnabled, case .battery(let percent) = source {
            if let percent, percent <= 20 { return .lowBattery }
            return .saving
        }
        return lowPowerMode ? .saving : .normal
    }

    static func read(saverEnabled: Bool) -> PowerState {
        PowerState(source: .read(), lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled, saverEnabled: saverEnabled)
    }
}

/// IOKit's time-remaining notification covers source and charge changes, including unplugging
/// before there is a time estimate. Use the main queue instead of another repeating timer.
final class PowerNotifications {
    private var token: Int32 = -1

    init(onChange: @escaping @MainActor @Sendable () -> Void) {
        let result = notify_register_dispatch(kIOPSNotifyTimeRemaining, &token, .main) { _ in
            MainActor.assumeIsolated { onChange() }
        }
        if result != NOTIFY_STATUS_OK { token = -1 }
    }

    deinit { if token != -1 { notify_cancel(token) } }
}
