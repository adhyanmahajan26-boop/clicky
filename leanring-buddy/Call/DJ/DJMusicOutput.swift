//
//  DJMusicOutput.swift
//  leanring-buddy
//
//  DJ mode's sound into the Space: Spotify's own audio, taken with a process tap that mutes it on the Mac's speakers
//  (mutedWhenTapped), or a track from the owner's music folder, played on an engine of its own whose output is the bot's
//  virtual mic (BlackHole). Core Audio mixes it there with the bot's voice. The music is ducked while the bot speaks
//  (ClickyCore `DJDucking`). The Mac's default output is never changed.
//

import AVFoundation
import ClickyCore
import CoreAudio
import Foundation

/// A small single-producer, single-consumer buffer of mono samples, from the tap's queue to the engine's render thread.
final class DJSampleRing: @unchecked Sendable {
    private var samples: [Float]
    private var readIndex = 0
    private var writeIndex = 0
    private var count = 0
    private let lock = NSLock()

    init(capacity: Int) { samples = [Float](repeating: 0, count: capacity) }

    func write(_ source: UnsafePointer<Float>, frames: Int) {
        lock.lock(); defer { lock.unlock() }
        for index in 0..<frames {
            samples[writeIndex] = source[index]
            writeIndex = (writeIndex + 1) % samples.count
            if count == samples.count { readIndex = (readIndex + 1) % samples.count } else { count += 1 }
        }
    }

    /// Fills `frames` samples, with silence when there isn't enough.
    func read(into target: UnsafeMutablePointer<Float>, frames: Int, gain: Float) {
        lock.lock(); defer { lock.unlock() }
        for index in 0..<frames {
            if count > 0 {
                target[index] = samples[readIndex] * gain
                readIndex = (readIndex + 1) % samples.count
                count -= 1
            } else {
                target[index] = 0
            }
        }
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        readIndex = 0; writeIndex = 0; count = 0
    }
}

final class DJMusicOutput: @unchecked Sendable {
    enum Source: String { case spotify, folder }

    private let engine = AVAudioEngine()
    private var sourceNode: AVAudioSourceNode?
    private let filePlayer = AVAudioPlayerNode()
    private let ring = DJSampleRing(capacity: 48_000 * 2)
    private let tapQueue = DispatchQueue(label: "vello.dj.tap")
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var sampleRate: Double = 48_000
    private let duckLock = NSLock()
    private var ducking = DJDucking()
    private var botSpeaking = false
    private(set) var isRunning = false
    private(set) var lastError: String?
    var onTrackFinished: (() -> Void)?

    /// The bot's virtual mic: the X account's chosen output, BlackHole by default.
    private static func outputDeviceID(uid: String) -> AudioDeviceID? {
        AudioDevices.device(uid: uid)?.id
    }

    func setDucking(duckLevel: Float) {
        duckLock.lock(); ducking.duckLevel = duckLevel; duckLock.unlock()
    }

    func setBotSpeaking(_ speaking: Bool) {
        duckLock.lock(); botSpeaking = speaking; duckLock.unlock()
    }

    private func nextGain(frames: Int) -> Float {
        duckLock.lock(); defer { duckLock.unlock() }
        return ducking.step(botSpeaking: botSpeaking, seconds: Double(frames) / sampleRate)
    }

    // MARK: Start and stop

    /// Starts the engine on the virtual mic and, for Spotify, the muted tap on Spotify's processes.
    func start(source: Source, outputUID: String) {
        stop()
        guard let deviceID = Self.outputDeviceID(uid: outputUID) else {
            lastError = "The bot's virtual mic (\(outputUID)) isn't there."
            return
        }
        do {
            if source == .spotify { try startTap() }
            let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
            let node = AVAudioSourceNode(format: format) { [weak self] _, _, frameCount, audioBufferList -> OSStatus in
                guard let self else { return noErr }
                let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
                let gain = self.nextGain(frames: Int(frameCount))
                if let data = buffers.first?.mData?.assumingMemoryBound(to: Float.self) {
                    self.ring.read(into: data, frames: Int(frameCount), gain: gain)
                }
                return noErr
            }
            sourceNode = node
            engine.attach(node)
            engine.attach(filePlayer)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            engine.connect(filePlayer, to: engine.mainMixerNode, format: nil)
            var device = deviceID
            if let unit = engine.outputNode.audioUnit {
                let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device,
                                                  UInt32(MemoryLayout<AudioDeviceID>.size))
                guard status == noErr else { throw NSError(domain: "DJ", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Couldn't use the virtual mic (\(status))"]) }
            }
            engine.prepare()
            try engine.start()
            isRunning = true
            lastError = nil
            callLog("📞 DJ: music output on the bot's mic (\(source.rawValue))")
        } catch {
            lastError = error.localizedDescription
            callLog("📞 DJ: couldn't start the music output: \(error.localizedDescription)")
            stop()
        }
    }

    func stop() {
        if engine.isRunning { engine.stop() }
        filePlayer.stop()
        if let sourceNode { engine.detach(sourceNode) }
        sourceNode = nil
        if engine.attachedNodes.contains(filePlayer) { engine.detach(filePlayer) }
        tapQueue.sync { self.tearDownTap() }
        ring.clear()
        isRunning = false
    }

    // MARK: The music folder

    /// Plays one file from the owner's folder into the mic, ducked with the rest; `onTrackFinished` when it ends.
    func playFile(_ url: URL) -> Bool {
        guard isRunning, let file = try? AVAudioFile(forReading: url) else { return false }
        filePlayer.stop()
        engine.disconnectNodeOutput(filePlayer)
        engine.connect(filePlayer, to: engine.mainMixerNode, format: file.processingFormat)
        filePlayer.scheduleFile(file, at: nil) { [weak self] in
            DispatchQueue.main.async { self?.onTrackFinished?() }
        }
        filePlayer.play()
        return true
    }

    func pauseFile() { filePlayer.pause() }
    func resumeFile() { filePlayer.play() }
    func stopFile() { filePlayer.stop() }
    func setFileVolume(_ volume: Float) { filePlayer.volume = volume }
    var fileIsPlaying: Bool { filePlayer.isPlaying }

    /// The file player follows the same ducking as the tap, a step per call (the controller calls it a few times a second).
    func applyFileDucking(seconds: Double) {
        duckLock.lock()
        let gain = ducking.step(botSpeaking: botSpeaking, seconds: seconds)
        duckLock.unlock()
        engine.mainMixerNode.outputVolume = 1
        filePlayer.volume = gain
    }

    // MARK: Spotify's tap

    private struct TapError: LocalizedError {
        let errorDescription: String?
        init(_ what: String, _ status: OSStatus) { errorDescription = "\(what) failed (\(status))" }
    }

    private func spotifyProcesses() -> [AudioObjectID] {
        BotBrowserAudioTap.audioProcesses().filter { ($0.bundleID ?? "").hasPrefix(SpotifyControl.bundleID) }.map(\.object)
    }

    private func startTap() throws {
        let processes = spotifyProcesses()
        guard !processes.isEmpty else { throw TapError("Finding Spotify's audio (is Spotify open?)", -1) }
        try tapQueue.sync {
            let description = CATapDescription(stereoMixdownOfProcesses: processes)
            description.uuid = UUID()
            description.name = "Vello DJ takes Spotify"
            // Spotify goes only into the Space, never out of the Mac's speakers.
            description.muteBehavior = .mutedWhenTapped
            description.isPrivate = true
            var newTap = AudioObjectID(kAudioObjectUnknown)
            var status = AudioHardwareCreateProcessTap(description, &newTap)
            guard status == noErr else { throw TapError("Making Spotify's tap", status) }
            tapID = newTap

            var formatAddress = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var streamDescription = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            status = AudioObjectGetPropertyData(tapID, &formatAddress, 0, nil, &size, &streamDescription)
            guard status == noErr, let format = AVAudioFormat(streamDescription: &streamDescription) else { throw TapError("Reading Spotify's tap format", status) }
            sampleRate = format.sampleRate

            let outputUID = AudioDevices.defaultOutputUID ?? ""
            var aggregate: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Vello DJ",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: description.uuid.uuidString]],
            ]
            if !outputUID.isEmpty {
                aggregate[kAudioAggregateDeviceMainSubDeviceKey] = outputUID
                aggregate[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: outputUID]]
            }
            var newAggregate = AudioObjectID(kAudioObjectUnknown)
            status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &newAggregate)
            guard status == noErr else { throw TapError("Making Spotify's tap device", status) }
            aggregateID = newAggregate

            let ring = self.ring
            status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, tapQueue) { _, inputData, _, _, _ in
                guard let input = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: inputData, deallocator: nil), input.frameLength > 0,
                      let source = input.floatChannelData else { return }
                let frames = Int(input.frameLength)
                let channels = Int(format.channelCount)
                var mono = [Float](repeating: 0, count: frames)
                if format.isInterleaved {
                    for frame in 0..<frames { var sum: Float = 0; for c in 0..<channels { sum += source[0][frame * channels + c] }; mono[frame] = sum / Float(channels) }
                } else {
                    for frame in 0..<frames { var sum: Float = 0; for c in 0..<channels { sum += source[c][frame] }; mono[frame] = sum / Float(channels) }
                }
                mono.withUnsafeBufferPointer { ring.write($0.baseAddress!, frames: frames) }
            }
            guard status == noErr, procID != nil else { throw TapError("Listening to Spotify's tap", status) }
            status = AudioDeviceStart(aggregateID, procID)
            guard status == noErr else { throw TapError("Starting Spotify's tap", status) }
        }
    }

    /// On the tap's queue.
    private func tearDownTap() {
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }
}
