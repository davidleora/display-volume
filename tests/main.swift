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

expect(DDC.setRequest(vcp: 0x10, value: 70) == [0x84, 0x03, 0x10, 0x00, 0x46, 0x6E ^ 0x51 ^ 0x84 ^ 0x03 ^ 0x10 ^ 0x46], "DDC set brightness packet")
expect(DDC.getRequest(vcp: 0x10) == [0x82, 0x01, 0x10, 0x6E ^ 0x51 ^ 0x82 ^ 0x01 ^ 0x10], "DDC get brightness packet")

func ddcReply(vcp: UInt8, max: UInt16, current: UInt16, result: UInt8 = 0) -> [UInt8] {
    let body: [UInt8] = [0x6E, 0x88, 0x02, result, vcp, 0x00, UInt8(max >> 8), UInt8(max & 0xFF), UInt8(current >> 8), UInt8(current & 0xFF)]
    return body + [body.reduce(0x50, ^), 0x00]
}

let reply = ddcReply(vcp: 0x10, max: 100, current: 63)
expect(DDC.parseReply(reply, vcp: 0x10).map { [$0.current, $0.max] } == [63, 100], "DDC reply gives current and max")
var corrupt = reply
corrupt[9] ^= 0x01
expect(DDC.parseReply(corrupt, vcp: 0x10) == nil, "DDC reply with a bad checksum is rejected")
expect(DDC.parseReply(ddcReply(vcp: 0x62, max: 100, current: 63), vcp: 0x10) == nil, "DDC reply for another code is rejected")
expect(DDC.parseReply(ddcReply(vcp: 0x10, max: 100, current: 63, result: 1), vcp: 0x10) == nil, "DDC unsupported-code reply is rejected")
expect(DDC.parseReply(ddcReply(vcp: 0x10, max: 0, current: 0), vcp: 0x10) == nil, "DDC reply with max 0 is rejected")
expect(DDC.parseReply([0, 0, 0], vcp: 0x10) == nil, "short DDC reply is rejected")

var brightness = BrightnessLevel(value: 63, max: 100)
expect(brightness.percent == 63, "brightness percent with max 100")
brightness.set(percent: 120)
expect(brightness.value == 100, "brightness percent is clamped")
brightness = BrightnessLevel(value: 0, max: 255)
brightness.set(percent: 50)
expect(brightness.value == 128 && brightness.percent == 50, "brightness percent scales to the monitor's max")

if failures > 0 {
    print("\(failures) failed")
    exit(1)
}
print("all core tests passed")
