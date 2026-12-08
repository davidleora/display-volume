import AppKit
import CoreGraphics

struct ActiveDisplay {
    let id: CGDirectDisplayID
    let identity: DisplayIdentity
    let name: String
    let current: ModeSpec?
}

extension ModeSpec {
    init(_ mode: CGDisplayMode) {
        self.init(width: mode.width, height: mode.height, pixelWidth: mode.pixelWidth, pixelHeight: mode.pixelHeight, refreshRate: mode.refreshRate)
    }
}

private let displayReconfigured: CGDisplayReconfigurationCallBack = { _, flags, userInfo in
    guard let userInfo else { return }
    let changes = displayChanges(flags)
    guard !changes.isEmpty else { return }
    let keeper = Unmanaged<ModeKeeper>.fromOpaque(userInfo).takeUnretainedValue()
    DispatchQueue.main.async { keeper.noted(changes) }
}

final class ModeKeeper {
    private static let settleDelay: TimeInterval = 2

    private let defaults: UserDefaults
    private var pending: [DisplayChange] = []
    private var checkAfterSettle = false
    private var settleTimer: Timer?
    private(set) var problem: String?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var enabled: Bool {
        defaults.object(forKey: "keepModes") as? Bool ?? true
    }

    var kept: [KeptMode] {
        get {
            guard let data = defaults.data(forKey: "keptModes") else { return [] }
            return (try? JSONDecoder().decode([KeptMode].self, from: data)) ?? []
        }
        set {
            defaults.set(try? JSONEncoder().encode(newValue), forKey: "keptModes")
        }
    }

    func start() {
        CGDisplayRegisterReconfigurationCallback(displayReconfigured, Unmanaged.passUnretained(self).toOpaque())
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.checkWhenSettled() }
        }
        check()
    }

    func setEnabled(_ on: Bool) {
        defaults.set(on, forKey: "keepModes")
        problem = nil
        if on {
            check()
        }
    }

    func keepCurrentMode(of display: ActiveDisplay) {
        guard let current = display.current else { return }
        kept = keeping(current, for: display.identity, in: kept)
        problem = nil
    }

    func forget(_ display: ActiveDisplay) {
        kept = forgetting(display.identity, in: kept)
        problem = nil
    }

    fileprivate func noted(_ changes: [DisplayChange]) {
        pending += changes
        restartSettleTimer()
    }

    private func checkWhenSettled() {
        checkAfterSettle = true
        restartSettleTimer()
    }

    private func restartSettleTimer() {
        settleTimer?.invalidate()
        settleTimer = Timer.scheduledTimer(withTimeInterval: Self.settleDelay, repeats: false) { [weak self] _ in
            guard let self else { return }
            let needed = self.checkAfterSettle || changesNeedModeCheck(self.pending)
            self.pending = []
            self.checkAfterSettle = false
            if needed {
                self.check()
            }
        }
    }

    func check() {
        guard enabled else { return }
        var problems: [String] = []
        for display in activeDisplays() {
            guard let wanted = keptMode(for: display.identity, in: kept) else { continue }
            let modes = availableModes(of: display.id)
            switch modeAction(kept: wanted, current: display.current, available: modes.map(ModeSpec.init)) {
            case .keep:
                continue
            case .unavailable:
                problems.append("\(display.name) does not offer \(wanted.label)")
            case .switchTo(let index):
                if let error = apply(modes[index], to: display.id, wanted: wanted) {
                    problems.append("\(display.name): could not switch to \(wanted.label) (\(error))")
                } else {
                    NSLog("Display Volume: set %@ back to %@ (was %@)", display.name, wanted.label, display.current?.label ?? "unknown")
                }
            }
        }
        problem = problems.isEmpty ? nil : problems.joined(separator: "; ")
        if let problem {
            NSLog("Display Volume: %@", problem)
        }
    }

    func activeDisplays() -> [ActiveDisplay] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &count) == .success else { return [] }
        var names: [CGDirectDisplayID: String] = [:]
        for screen in NSScreen.screens {
            if let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                names[number.uint32Value] = screen.localizedName
            }
        }
        return ids.prefix(Int(count))
            .filter { CGDisplayIsBuiltin($0) == 0 && CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }
            .map { id in
                ActiveDisplay(
                    id: id,
                    identity: DisplayIdentity(vendor: CGDisplayVendorNumber(id), model: CGDisplayModelNumber(id), serial: CGDisplaySerialNumber(id)),
                    name: names[id] ?? "Display \(id)",
                    current: CGDisplayCopyDisplayMode(id).map(ModeSpec.init)
                )
            }
    }

    private func availableModes(of id: CGDirectDisplayID) -> [CGDisplayMode] {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        let modes = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []
        return modes.filter { $0.isUsableForDesktopGUI() }
    }

    private func apply(_ mode: CGDisplayMode, to id: CGDirectDisplayID, wanted: ModeSpec) -> String? {
        var config: CGDisplayConfigRef?
        let begin = CGBeginDisplayConfiguration(&config)
        guard begin == .success else { return "CGError \(begin.rawValue)" }
        let set = CGConfigureDisplayWithDisplayMode(config, id, mode, nil)
        guard set == .success else {
            CGCancelDisplayConfiguration(config)
            return "CGError \(set.rawValue)"
        }
        let complete = CGCompleteDisplayConfiguration(config, .permanently)
        guard complete == .success else { return "CGError \(complete.rawValue)" }
        guard let now = CGDisplayCopyDisplayMode(id).map(ModeSpec.init), now.matches(wanted) else {
            return "still \(CGDisplayCopyDisplayMode(id).map { ModeSpec($0).label } ?? "unknown") after switching"
        }
        return nil
    }
}
