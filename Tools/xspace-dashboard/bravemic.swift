// Prints "open" when a Brave process has an audio input running (the Space's mic), else "closed". Read-only.
// Build: swiftc -O bravemic.swift -o bravemic
import CoreAudio
import Foundation

func property<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T) -> T {
    var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var value = initial
    var size = UInt32(MemoryLayout<T>.size)
    AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value)
    return value
}

let system = AudioObjectID(kAudioObjectSystemObject)
var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
var size: UInt32 = 0
AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size)
var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
AudioObjectGetPropertyData(system, &address, 0, nil, &size, &processes)
let open = processes.contains { process in
    let bundle = property(process, kAudioProcessPropertyBundleID, "" as CFString) as String
    let input: UInt32 = property(process, kAudioProcessPropertyIsRunningInput, 0)
    return bundle.hasPrefix("com.brave.Browser") && input == 1
}
print(open ? "open" : "closed")
