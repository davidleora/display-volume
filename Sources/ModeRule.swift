import CoreGraphics
import Foundation

struct DisplayIdentity: Codable, Equatable {
    let vendor: UInt32
    let model: UInt32
    let serial: UInt32
}

struct ModeSpec: Codable, Equatable {
    let width: Int
    let height: Int
    let pixelWidth: Int
    let pixelHeight: Int
    let refreshRate: Double

    var isHiDPI: Bool { pixelWidth > width }

    var label: String {
        let hz = refreshRate.rounded() == refreshRate ? String(Int(refreshRate)) : String(format: "%.2f", refreshRate)
        return "\(width)×\(height)\(isHiDPI ? " HiDPI" : "") @\(hz) Hz"
    }

    func matches(_ other: ModeSpec) -> Bool {
        width == other.width && height == other.height
            && pixelWidth == other.pixelWidth && pixelHeight == other.pixelHeight
            && abs(refreshRate - other.refreshRate) < 0.5
    }
}

struct KeptMode: Codable, Equatable {
    let display: DisplayIdentity
    let mode: ModeSpec
}

enum ModeAction: Equatable {
    case keep
    case switchTo(Int)
    case unavailable
}

func modeAction(kept: ModeSpec, current: ModeSpec?, available: [ModeSpec]) -> ModeAction {
    if let current, current.matches(kept) {
        return .keep
    }
    guard let index = available.firstIndex(where: { $0.matches(kept) }) else {
        return .unavailable
    }
    return .switchTo(index)
}

enum DisplayChange: Equatable {
    case added, removed, enabled, disabled, modeSet, moved, other
}

func displayChanges(_ flags: CGDisplayChangeSummaryFlags) -> [DisplayChange] {
    if flags.contains(.beginConfigurationFlag) {
        return []
    }
    let known: [(CGDisplayChangeSummaryFlags, DisplayChange)] = [
        (.addFlag, .added), (.removeFlag, .removed), (.enabledFlag, .enabled),
        (.disabledFlag, .disabled), (.setModeFlag, .modeSet), (.movedFlag, .moved),
    ]
    let changes = known.filter { flags.contains($0.0) }.map(\.1)
    return changes.isEmpty ? [.other] : changes
}

func changesNeedModeCheck(_ changes: [DisplayChange]) -> Bool {
    changes.contains { [.added, .removed, .enabled, .disabled].contains($0) }
}

func keptMode(for display: DisplayIdentity, in list: [KeptMode]) -> ModeSpec? {
    list.first { $0.display == display }?.mode
}

func keeping(_ mode: ModeSpec, for display: DisplayIdentity, in list: [KeptMode]) -> [KeptMode] {
    list.filter { $0.display != display } + [KeptMode(display: display, mode: mode)]
}

func forgetting(_ display: DisplayIdentity, in list: [KeptMode]) -> [KeptMode] {
    list.filter { $0.display != display }
}
