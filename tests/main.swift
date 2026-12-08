import CoreAudio
import Foundation

var failures = 0

func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    guard !condition() else { return }
    failures += 1
    print("FAIL line \(line): \(message)")
}

func data1(code: Int, down: Bool, repeating: Bool = false) -> Int {
    (code << 16) | ((down ? 0x0A : 0x0B) << 8) | (repeating ? 1 : 0)
}

expect(mediaKeyEvent(subtype: 8, data1: data1(code: 0, down: true)) == MediaKeyEvent(key: .volumeUp, isDown: true), "volume up down-event")
expect(mediaKeyEvent(subtype: 8, data1: data1(code: 1, down: false)) == MediaKeyEvent(key: .volumeDown, isDown: false), "volume down up-event")
expect(mediaKeyEvent(subtype: 8, data1: data1(code: 7, down: true, repeating: true)) == MediaKeyEvent(key: .mute, isDown: true), "mute repeat")
expect(mediaKeyEvent(subtype: 8, data1: data1(code: 16, down: true)) == nil, "play key is ignored")
expect(mediaKeyEvent(subtype: 7, data1: data1(code: 0, down: true)) == nil, "other subtype is ignored")

var state = VolumeState(level: 0.5, muted: false)
state.press(.volumeUp, fine: false)
expect(state.level == 0.5625 && state.percent == 56, "one step up is 1/16")
state.press(.volumeDown, fine: true)
expect(state.level == 0.546875, "fine step is 1/64")
state = VolumeState(level: 0.97, muted: false)
state.press(.volumeUp, fine: false)
expect(state.level == 1, "up stops at 100%")
state = VolumeState(level: 0.03, muted: false)
state.press(.volumeDown, fine: false)
expect(state.level == 0 && state.gain == 0, "down stops at 0% and is silent")
state = VolumeState(level: 0.5, muted: false)
state.press(.mute, fine: false)
expect(state.muted && state.gain == 0, "mute silences")
state.press(.volumeDown, fine: false)
expect(state.muted, "volume down keeps mute")
state.press(.volumeUp, fine: false)
expect(!state.muted && state.level == 0.5, "volume up unmutes")
expect(VolumeState(level: 0.5, muted: false).gain == 0.25, "gain is level squared")
state.set(percent: 140)
expect(state.level == 1, "slider percent is clamped")

func bufferList(_ buffers: [[Float]], channels: [Int]) -> UnsafeMutableAudioBufferListPointer {
    let list = AudioBufferList.allocate(maximumBuffers: buffers.count)
    for (index, samples) in buffers.enumerated() {
        let memory = UnsafeMutablePointer<Float>.allocate(capacity: samples.count)
        memory.initialize(from: samples, count: samples.count)
        list[index] = AudioBuffer(mNumberChannels: UInt32(channels[index]), mDataByteSize: UInt32(samples.count * 4), mData: memory)
    }
    return list
}

func samples(_ list: UnsafeMutableAudioBufferListPointer, _ index: Int) -> [Float] {
    let buffer = list[index]
    return Array(UnsafeBufferPointer(start: buffer.mData!.assumingMemoryBound(to: Float.self), count: Int(buffer.mDataByteSize) / 4))
}

let stereoIn = bufferList([[1, -1, 0.5, -0.5]], channels: [2])
let stereoOut = bufferList([[9, 9, 9, 9]], channels: [2])
copyWithGain(from: stereoIn, to: stereoOut, from: 0.5, to: 0.5)
expect(samples(stereoOut, 0) == [0.5, -0.5, 0.25, -0.25], "interleaved stereo copy with gain")

copyWithGain(from: stereoIn, to: stereoOut, from: 0, to: 1)
expect(samples(stereoOut, 0) == [0, 0, 0.25, -0.25], "gain ramps across the buffer")

let splitOut = bufferList([[9, 9], [9, 9]], channels: [1, 1])
copyWithGain(from: stereoIn, to: splitOut, from: 1, to: 1)
expect(samples(splitOut, 0) == [1, 0.5] && samples(splitOut, 1) == [-1, -0.5], "interleaved input to split output")

let monoIn = bufferList([[0.2, 0.4]], channels: [1])
copyWithGain(from: monoIn, to: stereoOut, from: 1, to: 1)
expect(samples(stereoOut, 0) == [0.2, 0.2, 0.4, 0.4], "mono input fills both channels")

let shortIn = bufferList([[1, 1]], channels: [2])
copyWithGain(from: shortIn, to: stereoOut, from: 1, to: 1)
expect(samples(stereoOut, 0) == [1, 1, 0, 0], "missing input frames become silence")

let emptyIn = bufferList([[]], channels: [0])
copyWithGain(from: emptyIn, to: stereoOut, from: 1, to: 1)
expect(samples(stereoOut, 0) == [0, 0, 0, 0], "no input gives silence")

let hidpi120 = ModeSpec(width: 3008, height: 1692, pixelWidth: 6016, pixelHeight: 3384, refreshRate: 120)
let lowRes120 = ModeSpec(width: 3008, height: 1692, pixelWidth: 3008, pixelHeight: 1692, refreshRate: 120)
let hidpi60 = ModeSpec(width: 3008, height: 1692, pixelWidth: 6016, pixelHeight: 3384, refreshRate: 60)
let native120 = ModeSpec(width: 3840, height: 2160, pixelWidth: 3840, pixelHeight: 2160, refreshRate: 120)
let nameless = ModeSpec(width: 800, height: 600, pixelWidth: 800, pixelHeight: 600, refreshRate: 60)
let monitorModes = [native120, lowRes120, hidpi60, hidpi120]

expect(modeAction(kept: hidpi120, current: hidpi120, available: monitorModes) == .keep, "no switch when the kept mode is already on")
expect(modeAction(kept: hidpi120, current: native120, available: monitorModes) == .switchTo(3), "3840x2160 goes back to 3008x1692 HiDPI at 120 Hz")
expect(modeAction(kept: hidpi120, current: lowRes120, available: monitorModes) == .switchTo(3), "the low-resolution 3008x1692 is not the kept mode")
expect(modeAction(kept: hidpi120, current: hidpi60, available: monitorModes) == .switchTo(3), "the 60 Hz 3008x1692 is not the kept mode")
expect(modeAction(kept: hidpi120, current: nil, available: monitorModes) == .switchTo(3), "unknown current mode switches to the kept one")
expect(modeAction(kept: hidpi120, current: native120, available: [native120, lowRes120, hidpi60]) == .unavailable, "kept mode missing from the list is reported")
expect(modeAction(kept: hidpi120, current: nameless, available: [nameless]) == .unavailable, "a display without its EDID offers no kept mode")
expect(hidpi120.label == "3008×1692 HiDPI @120 Hz" && native120.label == "3840×2160 @120 Hz", "mode labels")

expect(displayChanges([.beginConfigurationFlag, .setModeFlag]) == [], "begin-configuration callbacks are skipped")
expect(displayChanges([.addFlag, .setModeFlag]) == [.added, .modeSet], "add and mode flags")
expect(displayChanges([.mirrorFlag]) == [.other], "other flags")
expect(changesNeedModeCheck([.removed, .modeSet, .moved]), "built-in display removed (10:08 case) needs a check")
expect(changesNeedModeCheck([.added, .modeSet]), "32M2V added after wake (11:30 case) needs a check")
expect(!changesNeedModeCheck([.modeSet, .moved]), "a mode change on its own (System Settings) is left alone")
expect(!changesNeedModeCheck([]), "nothing changed needs no check")

let monitor32M2V = DisplayIdentity(vendor: 9699, model: 36906, serial: 0)
let monitorH24T7 = DisplayIdentity(vendor: 19815, model: 9256, serial: 1)
var keptList = keeping(native120, for: monitor32M2V, in: [])
keptList = keeping(ModeSpec(width: 2560, height: 1440, pixelWidth: 2560, pixelHeight: 1440, refreshRate: 60), for: monitorH24T7, in: keptList)
keptList = keeping(hidpi120, for: monitor32M2V, in: keptList)
expect(keptList.count == 2 && keptMode(for: monitor32M2V, in: keptList) == hidpi120, "keeping a new mode replaces the old one for that display")
expect(keptMode(for: DisplayIdentity(vendor: 9699, model: 36906, serial: 1), in: keptList) == nil, "another serial is another display")
expect(keptMode(for: monitor32M2V, in: forgetting(monitor32M2V, in: keptList)) == nil && forgetting(monitor32M2V, in: keptList).count == 1, "forgetting removes only that display")
let stored = try! JSONEncoder().encode(keptList)
expect((try? JSONDecoder().decode([KeptMode].self, from: stored)) == keptList, "kept modes survive a save and load")

if failures > 0 {
    print("\(failures) failed")
    exit(1)
}
print("all core tests passed")
