// Prints the processes capturing audio input right now, one "<pid> <bundle id or -> <executable path>" per line (#208).
// Built and run by factory/bin/real-use-ready.sh --speech. Reads Core Audio's process objects (macOS 14.2+); changes nothing.
// exit 0 (the list may be empty) · 2 Core Audio could not be read
import CoreAudio
import Foundation

func address(_ sel: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
}
func number<T: FixedWidthInteger>(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> T? {
    var addr = address(sel), value: T = 0, size = UInt32(MemoryLayout<T>.size)
    return AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &value) == noErr ? value : nil
}
func bundleID(_ obj: AudioObjectID) -> String {
    var addr = address(kAudioProcessPropertyBundleID), ref: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &ref) == noErr, let s = ref?.takeRetainedValue() as String?, !s.isEmpty else { return "-" }
    return s
}

var addr = address(kAudioHardwarePropertyProcessObjectList)
let system = AudioObjectID(kAudioObjectSystemObject)
var size: UInt32 = 0
guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr else { print("cannot read the audio process list"); exit(2) }
var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { print("cannot read the audio process list"); exit(2) }
for id in ids {
    guard let running: UInt32 = number(id, kAudioProcessPropertyIsRunningInput), running != 0,
          let pid: pid_t = number(id, kAudioProcessPropertyPID) else { continue }
    var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    print("\(pid) \(bundleID(id)) \(proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : "?")")
}
