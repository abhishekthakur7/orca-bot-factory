// Sets the macOS default input and output audio device by name (factory QA guest: BlackHole 2ch,
// so `afplay` of a WAV is what Puff hears on its microphone).
// Build on the host: swiftc -O -o audio-default factory/vm/audio-default.swift
// Use in the guest:  audio-default "BlackHole 2ch"      (exit 1 when no device has that name)
import CoreAudio
import Foundation

func devices() -> [AudioDeviceID] {
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                          mScope: kAudioObjectPropertyScopeGlobal,
                                          mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size)
    var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids)
    return ids
}

func name(_ id: AudioDeviceID) -> String {
    var addr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                          mScope: kAudioObjectPropertyScopeGlobal,
                                          mElement: kAudioObjectPropertyElementMain)
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr, let v = value else { return "" }
    return v.takeRetainedValue() as String
}

func setDefault(_ selector: AudioObjectPropertySelector, _ id: AudioDeviceID) -> OSStatus {
    var addr = AudioObjectPropertyAddress(mSelector: selector,
                                          mScope: kAudioObjectPropertyScopeGlobal,
                                          mElement: kAudioObjectPropertyElementMain)
    var dev = id
    return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil,
                                      UInt32(MemoryLayout<AudioDeviceID>.size), &dev)
}

let wanted = CommandLine.arguments.dropFirst().first ?? "BlackHole 2ch"
guard let id = devices().first(where: { name($0) == wanted }) else {
    FileHandle.standardError.write("no audio device named \(wanted)\n".data(using: .utf8)!)
    exit(1)
}
let a = setDefault(kAudioHardwarePropertyDefaultInputDevice, id)
let b = setDefault(kAudioHardwarePropertyDefaultOutputDevice, id)
let c = setDefault(kAudioHardwarePropertyDefaultSystemOutputDevice, id)
guard a == noErr, b == noErr, c == noErr else {
    FileHandle.standardError.write("could not set \(wanted) as default (\(a) \(b) \(c))\n".data(using: .utf8)!)
    exit(1)
}
print("default input and output: \(wanted)")
