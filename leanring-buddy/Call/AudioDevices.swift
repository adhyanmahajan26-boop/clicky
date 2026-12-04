//
//  AudioDevices.swift
//  leanring-buddy
//
//  The Mac's audio devices through Core Audio, and macOS's "System Audio Recording" permission, for Vello hearing a
//  bot's browser and speaking into a virtual mic (Google Meet and X Spaces on Vello's own accounts). The same
//  definitions are in feature/vello-x-account's XAccount.swift: keep one copy when the two meet.
//

import AudioToolbox
import CoreAudio
import Darwin
import Foundation

/// The Mac's audio devices, through Core Audio.
enum AudioDevices {
    struct Device: Equatable {
        let id: AudioDeviceID
        let uid: String
        let name: String
    }

    static func outputs() -> [Device] { all().filter { channelCount(of: $0.id, scope: kAudioObjectPropertyScopeOutput) > 0 } }
    static func inputs() -> [Device] { all().filter { channelCount(of: $0.id, scope: kAudioObjectPropertyScopeInput) > 0 } }

    static func device(uid: String) -> Device? { all().first { $0.uid == uid } }

    /// Outputs that are virtual devices (BlackHole, Loopback): sound sent there never reaches a speaker or headphones.
    static func virtualOutputs() -> [Device] { outputs().filter { isVirtual($0.id) } }

    static func isVirtual(_ id: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &transport) == noErr else { return false }
        return transport == kAudioDeviceTransportTypeVirtual
    }

    static func all() -> [Device] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            guard let uid = string(kAudioDevicePropertyDeviceUID, of: id), let name = string(kAudioObjectPropertyName, of: id) else { return nil }
            return Device(id: id, uid: uid, name: name)
        }
    }

    /// The system's default output device's UID, which a process tap's private device runs on.
    static var defaultOutputUID: String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr else { return nil }
        return string(kAudioDevicePropertyDeviceUID, of: id)
    }

    static func string(_ selector: AudioObjectPropertySelector, of id: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func channelCount(of id: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}

/// macOS's "System Audio Recording" permission, which hearing another app's sound needs. macOS has no public call for
/// whether it's granted, so this asks the privacy service the way the system's own sample apps for process taps do;
/// nil when that can't be read.
enum AudioCapturePermission {
    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void
    private static let service = "kTCCServiceAudioCapture" as CFString
    private static let framework = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)

    /// True granted, false refused, nil not asked yet or unknown.
    static var isGranted: Bool? {
        guard let framework, let symbol = dlsym(framework, "TCCAccessPreflight") else { return nil }
        switch unsafeBitCast(symbol, to: Preflight.self)(service, nil) {
        case 0: return true
        case 1: return false
        default: return nil
        }
    }

    /// Shows macOS's own question once; the answer comes on the main actor.
    static func request(_ done: @escaping @MainActor (Bool) -> Void) {
        guard let framework, let symbol = dlsym(framework, "TCCAccessRequest") else {
            DispatchQueue.main.async { MainActor.assumeIsolated { done(false) } }
            return
        }
        unsafeBitCast(symbol, to: Request.self)(service, nil) { granted in
            DispatchQueue.main.async { MainActor.assumeIsolated { done(granted) } }
        }
    }
}
