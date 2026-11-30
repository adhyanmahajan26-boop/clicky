//
//  TheoCallAudio.swift
//  leanring-buddy
//
//  The sound of a call. One engine with echo cancelling carries the mic and Theo's voice (AudioEngineHub, the same one
//  hands-free uses), so Theo's own voice doesn't count as Addy talking. The mic comes out as 16 kHz mono blocks with their
//  level. Voices hand in samples, whatever format they came in, and CallAudio plays them in order.
//
//  In the test profile there's no mic: a sound file goes in through `feed` and the voice plays at zero volume.
//
//  A Space on Vello's own X account has no mic either: it hears only the bot's browser (`BotBrowserAudioTap`) and speaks
//  to the virtual mic (`DeviceVoicePlayer` on BlackHole), and to this Mac's speakers too when the owner wants to listen.
//

import AudioToolbox
import AVFoundation
import ClickyCore
import Foundation

/// 50 ms of mic audio.
struct CallAudioBlock {
    /// Mono 16-bit samples at 16 kHz.
    let pcm16: Data
    let levelDecibels: Double
    static let seconds = 0.05
    static let sampleRate = 16000
}

/// Turns any PCM into 16 kHz blocks. Fed from the audio thread, or the test file's.
final class CallMicConverter: @unchecked Sendable {
    private let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(CallAudioBlock.sampleRate), channels: 1, interleaved: true)!
    private var converter: AVAudioConverter?
    private var pending = Data()
    private let blockBytes = Int(Double(CallAudioBlock.sampleRate) * CallAudioBlock.seconds) * 2
    var onBlock: (@Sendable (CallAudioBlock) -> Void)?
    /// One caller at a time: a Space's process tap is made again when the browser's helpers change, and for a moment the
    /// old and new taps both deliver, from two threads. Unguarded, that crashed the app twice in a public Space (25 Nov).
    private let lock = NSLock()

    func append(_ input: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard let buffer = Self.firstChannel(of: input) else { return }
        if converter == nil || converter?.inputFormat != buffer.format { converter = AVAudioConverter(from: buffer.format, to: output) }
        guard let converter else { return }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * output.sampleRate / buffer.format.sampleRate) + 32
        guard let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return }
        var supplied = false
        var failure: NSError?
        converter.convert(to: converted, error: &failure) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        guard failure == nil, let channel = converted.int16ChannelData?[0], converted.frameLength > 0 else { return }
        pending.append(UnsafeBufferPointer(start: channel, count: Int(converted.frameLength)))
        while pending.count >= blockBytes {
            let block = pending.prefix(blockBytes)
            pending.removeFirst(blockBytes)
            onBlock?(CallAudioBlock(pcm16: Data(block), levelDecibels: Self.decibels(of: block)))
        }
    }

    /// Echo cancelling can hand over several channels; the voice is on the first.
    private static func firstChannel(of buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard buffer.format.channelCount > 1 else { return buffer }
        guard let source = buffer.floatChannelData?[0],
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: buffer.format.sampleRate, channels: 1, interleaved: false),
              let copy = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buffer.frameLength), let target = copy.floatChannelData?[0] else { return nil }
        target.update(from: source, count: Int(buffer.frameLength))
        copy.frameLength = buffer.frameLength
        return copy
    }

    static func decibels(of samples: Data) -> Double {
        let count = samples.count / 2
        guard count > 0 else { return -100 }
        let sum = samples.withUnsafeBytes { raw -> Double in
            var total = 0.0
            for value in raw.bindMemory(to: Int16.self) {
                let sample = Double(value) / 32768
                total += sample * sample
            }
            return total
        }
        return 20 * log10(max(sqrt(sum / Double(count)), 0.000_01))
    }
}

/// Whether the bot's browser's audio reaches the hearing, read from the tap's own thread.
final class HearingSwitch: @unchecked Sendable {
    private let lock = NSLock()
    private var on = true
    var isOn: Bool {
        get { lock.lock(); defer { lock.unlock() }; return on }
        set { lock.lock(); on = newValue; lock.unlock() }
    }
}

/// Pieces of a voice's audio, as they arrive, into samples for the speaker. Handles whole WAV headers, raw 16-bit samples
/// and MP3 frames split anywhere.
final class CallAudioDecoder {
    enum Format { case undecided, pcm16(sampleRate: Double), mp3 }

    private var format = Format.undecided
    private let fallbackSampleRate: Double
    private var mp3: MP3StreamDecoder?
    private var leftover = Data()

    init(sampleRate: Double) {
        fallbackSampleRate = sampleRate
    }

    func decode(_ data: Data, contentType: String) -> [AVAudioPCMBuffer] {
        let type = contentType.lowercased()
        if data.starts(with: Array("RIFF".utf8)) {
            guard let parsed = PCMWavHeader(data) else { return [] }
            format = .pcm16(sampleRate: parsed.sampleRate)
            return pcmBuffers(data.dropFirst(parsed.dataOffset), sampleRate: parsed.sampleRate)
        }
        if case .undecided = format {
            format = type.contains("mp3") || type.contains("mpeg") ? .mp3 : .pcm16(sampleRate: Self.rate(in: type) ?? fallbackSampleRate)
        }
        switch format {
        case .pcm16(let sampleRate): return pcmBuffers(data, sampleRate: sampleRate)
        case .mp3:
            if mp3 == nil { mp3 = MP3StreamDecoder() }
            return mp3?.decode(data) ?? []
        case .undecided: return []
        }
    }

    /// "audio/l16;rate=24000".
    private static func rate(in contentType: String) -> Double? {
        guard let range = contentType.range(of: "rate=") else { return nil }
        return Double(contentType[range.upperBound...].prefix { $0.isNumber })
    }

    private func pcmBuffers(_ samples: Data, sampleRate: Double) -> [AVAudioPCMBuffer] {
        var bytes = leftover + samples
        leftover = bytes.count % 2 == 1 ? Data([bytes.removeLast()]) : Data()
        guard !bytes.isEmpty, let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(bytes.count / 2)), let channel = buffer.floatChannelData?[0] else { return [] }
        let frames = bytes.count / 2
        bytes.withUnsafeBytes { raw in
            let values = raw.bindMemory(to: Int16.self)
            for index in 0..<frames { channel[index] = Float(Int16(littleEndian: values[index])) / 32768 }
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        return [buffer]
    }
}

/// Where the samples start in a WAV, and at what rate.
struct PCMWavHeader {
    let sampleRate: Double
    let dataOffset: Int

    init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= 12, bytes.starts(with: Array("RIFF".utf8)) else { return nil }
        var offset = 12
        var rate: Double?
        while offset + 8 <= bytes.count {
            let id = String(decoding: bytes[offset..<offset + 4], as: UTF8.self)
            let size = Int(bytes[offset + 4]) | Int(bytes[offset + 5]) << 8 | Int(bytes[offset + 6]) << 16 | Int(bytes[offset + 7]) << 24
            if id == "fmt ", offset + 16 <= bytes.count {
                rate = Double(Int(bytes[offset + 12]) | Int(bytes[offset + 13]) << 8 | Int(bytes[offset + 14]) << 16 | Int(bytes[offset + 15]) << 24)
            }
            if id == "data" {
                guard let rate else { return nil }
                sampleRate = rate
                dataOffset = offset + 8
                return
            }
            offset += 8 + size
        }
        return nil
    }
}

/// MP3 in pieces to samples: AudioFileStream finds the frames (even split across pieces), AVAudioConverter decodes them.
final class MP3StreamDecoder {
    private var stream: AudioFileStreamID?
    private var format: AVAudioFormat?
    private var converter: AVAudioConverter?
    private let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24000, channels: 1, interleaved: false)!
    private var decoded: [AVAudioPCMBuffer] = []

    init() {
        let userData = Unmanaged.passUnretained(self).toOpaque()
        AudioFileStreamOpen(userData, { userData, stream, property, _ in
            let decoder = Unmanaged<MP3StreamDecoder>.fromOpaque(userData).takeUnretainedValue()
            if property == kAudioFileStreamProperty_DataFormat { decoder.readFormat(stream) }
        }, { userData, byteCount, packetCount, bytes, descriptions in
            let decoder = Unmanaged<MP3StreamDecoder>.fromOpaque(userData).takeUnretainedValue()
            decoder.handlePackets(byteCount: byteCount, packetCount: packetCount, bytes: bytes, descriptions: descriptions)
        }, kAudioFileMP3Type, &stream)
    }

    deinit {
        if let stream { AudioFileStreamClose(stream) }
    }

    func decode(_ data: Data) -> [AVAudioPCMBuffer] {
        guard let stream else { return [] }
        decoded = []
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            AudioFileStreamParseBytes(stream, UInt32(raw.count), base, [])
        }
        return decoded
    }

    private func readFormat(_ stream: AudioFileStreamID) {
        var description = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioFileStreamGetProperty(stream, kAudioFileStreamProperty_DataFormat, &size, &description) == noErr,
              let format = AVAudioFormat(streamDescription: &description) else { return }
        self.format = format
        converter = AVAudioConverter(from: format, to: output)
    }

    private func handlePackets(byteCount: UInt32, packetCount: UInt32, bytes: UnsafeRawPointer, descriptions: UnsafeMutablePointer<AudioStreamPacketDescription>?) {
        guard let format, let converter, packetCount > 0, let descriptions else { return }
        let compressed = AVAudioCompressedBuffer(format: format, packetCapacity: packetCount, maximumPacketSize: Int(byteCount))
        memcpy(compressed.data, bytes, Int(byteCount))
        compressed.byteLength = byteCount
        compressed.packetCount = packetCount
        if let target = compressed.packetDescriptions { target.update(from: descriptions, count: Int(packetCount)) }
        let framesPerPacket = max(format.streamDescription.pointee.mFramesPerPacket, 1152)
        let capacity = AVAudioFrameCount(Double(packetCount * framesPerPacket) * output.sampleRate / format.sampleRate) + 64
        guard let pcm = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return }
        var supplied = false
        var failure: NSError?
        converter.convert(to: pcm, error: &failure) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return compressed
        }
        if failure == nil, pcm.frameLength > 0 { decoded.append(pcm) }
    }
}

/// The call's sound: open or close it, get the mic's blocks, and play samples in order.
@MainActor
final class CallAudio {
    private let hub: AudioEngineHub
    private let isLive: Bool
    private let converter = CallMicConverter()
    private let channel: SharedEnginePlayerChannel
    /// Its own engine, for a test file or a Mac where echo cancelling won't start.
    private var plainEngine: AVAudioEngine?
    /// Echo cancelling is on. Without it Theo's own voice reaches the mic, so only a much louder voice counts as a cut-in.
    private(set) var isEchoCancelled = false
    private static var liveChannel: SharedEnginePlayerChannel?
    private var generation = 0
    private var scheduled = 0
    private var segmentOpen = false
    private(set) var isOpen = false
    /// A Space on Vello's own X account: what it hears and where its voice goes.
    private let ownAccount: XAccountSetup?
    private var browserTap: BotBrowserAudioTap?
    private var browserScreenAudio: BotBrowserScreenAudio?
    private var virtualMic: DeviceVoicePlayer?
    private var monitor: DeviceVoicePlayer?
    private var monitorSegmentOpen = false
    /// In own-account mode: why the voice can't reach the Space (no BlackHole), or the hearing can't start.
    private(set) var ownAccountProblem: String?
    var onOwnAccountProblem: ((String) -> Void)?

    /// Mic blocks, on the main actor.
    var onBlock: ((CallAudioBlock) -> Void)?
    /// Everything handed in so far has played.
    var onDrained: (() -> Void)?
    /// How loud the voice is right now, for the avatar.
    private(set) var voiceLevel: CGFloat = 0
    /// The loudest voice audio handed to the player (and taken) since `resetLoudness`, for telling a reply that made no
    /// sound in a Space.
    private(set) var loudestDecibelsSinceReset = -100.0

    func resetLoudness() { loudestDecibelsSinceReset = -100 }

    /// In a Space on its own account: the bot's own voice coming back through the Space (`SpaceEchoDetector`). What it
    /// played, by when it plays, and the Space's loudness as heard, on one clock.
    private var echo = SpaceEchoDetector()
    /// When what's queued now ends, on `clock`.
    private var playheadEnd = 0.0
    private static var clock: Double { ProcessInfo.processInfo.systemUptime }
    /// Whether the Space's audio just now is the bot's own voice coming back.
    var isOwnEchoNow: Bool { ownAccount != nil && echo.isEcho(at: Self.clock) }

    /// TEST ONLY (`ownAccountEchoTest`): the Space's audio is replaced by the bot's own voice, `delay` later and `down`
    /// dB quieter, as a phone in the Space playing it back would, plus room noise. Nothing else reaches the hearing.
    private var echoTest: (delay: Double, down: Double)?
    private var echoTestFuture: [Float] = []
    private var echoTestEmitted = 0.0
    private var echoTestStarted = 0.0
    private var echoTestTimer: Timer?
    private let tapSwitch = HearingSwitch()

    func echoTestForTest(delaySeconds: Double?, downDecibels: Double) {
        echoTestTimer?.invalidate()
        echoTestTimer = nil
        echoTestFuture = []
        guard let delaySeconds else {
            echoTest = nil
            tapSwitch.isOn = true
            return
        }
        echoTest = (delaySeconds, downDecibels)
        tapSwitch.isOn = false
        echoTestStarted = Self.clock
        echoTestEmitted = 0
        echoTestTimer = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.emitEchoTest() }
        }
    }

    private static let echoTestRate = Double(CallAudioBlock.sampleRate)

    /// TEST ONLY (`ownAccountEchoTest` with `talk`): someone else talking in the Space from now, for `seconds`: noise
    /// shaped into syllables, about as loud as a voice in a Space.
    func echoTestTalk(seconds: Double) {
        guard echoTest != nil else { return }
        let count = Int(seconds * Self.echoTestRate)
        if echoTestFuture.count < count { echoTestFuture += Array(repeating: 0, count: count - echoTestFuture.count) }
        var index = 0
        while index < count {
            let syllable = Int(Double.random(in: 0.12...0.25) * Self.echoTestRate)
            let gap = Int(Double.random(in: 0.03...0.08) * Self.echoTestRate)
            let loud = Float(pow(10, Double.random(in: -26 ... -16) / 20)) * 1.7
            for offset in 0..<syllable where index + offset < count {
                let shape = sin(Float.pi * Float(offset) / Float(syllable))
                echoTestFuture[index + offset] += Float.random(in: -1...1) * loud * shape
            }
            index += syllable + gap
        }
    }

    private func emitEchoTest() {
        let due = Self.clock - echoTestStarted
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.echoTestRate, channels: 1, interleaved: false)!
        let blockFrames = Int(Self.echoTestRate * CallAudioBlock.seconds)
        while echoTestEmitted + CallAudioBlock.seconds <= due {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(blockFrames)), let out = buffer.floatChannelData?[0] else { return }
            for index in 0..<blockFrames {
                let echoed: Float = index < echoTestFuture.count ? echoTestFuture[index] : 0
                out[index] = max(-1, min(1, echoed + Float.random(in: -0.0005...0.0005)))
            }
            buffer.frameLength = AVAudioFrameCount(blockFrames)
            echoTestFuture.removeFirst(min(blockFrames, echoTestFuture.count))
            echoTestEmitted += CallAudioBlock.seconds
            converter.append(buffer)
        }
    }

    /// The bot's voice as the echo test will hear it come back: at `start + delay`, quieter, at the hearing's rate.
    private func echoTestSchedule(_ buffer: AVAudioPCMBuffer, start: Double) {
        guard let echoTest, let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        let gain = Float(pow(10, -echoTest.down / 20))
        let step = buffer.format.sampleRate / Self.echoTestRate
        let count = Int(Double(buffer.frameLength) / step)
        let offset = max(0, Int(((start + echoTest.delay) - (echoTestStarted + echoTestEmitted)) * Self.echoTestRate))
        if echoTestFuture.count < offset + count { echoTestFuture += Array(repeating: 0, count: offset + count - echoTestFuture.count) }
        for index in 0..<count {
            let position = Double(index) * step
            let low = Int(position), high = min(low + 1, Int(buffer.frameLength) - 1), fraction = Float(position - Double(low))
            echoTestFuture[offset + index] += (samples[low] * (1 - fraction) + samples[high] * fraction) * gain
        }
    }

    /// The bot's voice handed to the player: its loudness per 50 ms, by when it will play.
    private func notePlayed(_ buffer: AVAudioPCMBuffer) {
        guard ownAccount != nil, let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        let now = Self.clock
        let start = max(now, playheadEnd)
        let slotFrames = max(1, Int(buffer.format.sampleRate * SpaceEchoDetector.slotSeconds))
        var levels: [Double] = []
        var index = 0
        while index < Int(buffer.frameLength) {
            let end = min(index + slotFrames, Int(buffer.frameLength))
            var sum: Float = 0
            for frame in index..<end { sum += samples[frame] * samples[frame] }
            levels.append(20 * log10(Double(max(sqrt(sum / Float(end - index)), 0.000_01))))
            index = end
        }
        echo.played(levels: levels, startingAt: start)
        echoTestSchedule(buffer, start: start)
        playheadEnd = start + Double(buffer.frameLength) / buffer.format.sampleRate
    }

    /// Test only (`ownAccountTee`): every buffer of the voice handed to the player, also written to this file, to hear and
    /// measure exactly what the voice produced without touching a live device.
    private var teeFile: AVAudioFile?
    private var teeURL: URL?
    func teeVoice(to url: URL?) {
        teeURL = url
        teeFile = nil
    }

    private func writeTee(_ buffer: AVAudioPCMBuffer) {
        guard let teeURL else { return }
        if teeFile == nil { teeFile = try? AVAudioFile(forWriting: teeURL, settings: buffer.format.settings, commonFormat: buffer.format.commonFormat, interleaved: buffer.format.isInterleaved) }
        try? teeFile?.write(from: buffer)
    }

    init(hub: AudioEngineHub, isLive: Bool, ownAccount: XAccountSetup? = nil) {
        self.hub = hub
        self.isLive = isLive
        self.ownAccount = ownAccount
        if ownAccount != nil {
            // Its own player on its own engine: the hub's echo-cancelling engine and the Mac's speakers stay out of it.
            channel = SharedEnginePlayerChannel()
        } else if isLive {
            // One player for every call: the hub keeps each channel it makes.
            let shared = Self.liveChannel ?? hub.makePlayerChannel()
            Self.liveChannel = shared
            channel = shared
        } else {
            channel = SharedEnginePlayerChannel()
        }
        converter.onBlock = { [weak self] block in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.ownAccount != nil { self.echo.heard(level: block.levelDecibels, at: Self.clock) }
                    self.onBlock?(block)
                }
            }
        }
    }

    var isVoicePlaying: Bool { scheduled > 0 }

    func open() throws {
        guard !isOpen else { return }
        if let ownAccount {
            openOwnAccount(ownAccount)
        } else if isLive {
            let converter = self.converter
            do {
                _ = try hub.startVoiceProcessingCapture(keepsDistanceInLoudness: true) { buffer, _ in converter.append(buffer) }
                isEchoCancelled = true
            } catch {
                callLog("📞 Echo cancelling didn't start (\(error.localizedDescription)); the call goes on without it")
                try openPlain(withMicrophone: true)
            }
        } else {
            try openPlain(withMicrophone: false)
        }
        isOpen = true
    }

    private func openPlain(withMicrophone: Bool) throws {
        let engine = AVAudioEngine()
        engine.attach(channel.playerNode)
        engine.attach(channel.timePitchUnit)
        engine.connect(channel.playerNode, to: channel.timePitchUnit, format: SharedEnginePlayerChannel.playbackFormat)
        engine.connect(channel.timePitchUnit, to: engine.mainMixerNode, format: SharedEnginePlayerChannel.playbackFormat)
        if withMicrophone {
            guard engine.inputNode.hasUsableMicFormat else {
                throw HandsFreeListeningSessionError(message: "This Mac has no usable microphone right now.")
            }
            let converter = self.converter
            engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: engine.inputNode.outputFormat(forBus: 0)) { buffer, _ in converter.append(buffer) }
        }
        engine.prepare()
        try engine.start()
        plainEngine = engine
    }

    /// Hearing the bot's browser and speaking to the virtual mic. Either can fail on its own (no BlackHole yet): the call
    /// still runs, and says why.
    private func openOwnAccount(_ setup: XAccountSetup) {
        if let deviceUID = setup.outputDeviceUID {
            let player = DeviceVoicePlayer(channel: channel)
            do {
                try player.start(deviceUID: deviceUID, fullVolume: true)
                virtualMic = player
                callLog("📞 Space: Vello's voice goes to \(player.deviceName)")
            } catch {
                reportOwnAccountProblem("Vello's voice can't reach the Space: \(error.localizedDescription)")
            }
        } else {
            reportOwnAccountProblem("BlackHole isn't installed, so the Space can't hear Vello. Install BlackHole 2ch and pick it in Settings › Voice › Vello's X account.")
        }
        if setup.monitors {
            let player = DeviceVoicePlayer(channel: SharedEnginePlayerChannel())
            do {
                try player.start(deviceUID: nil, fullVolume: false)
                monitor = player
            } catch {
                callLog("📞 Space: couldn't also play Vello on this Mac: \(error.localizedDescription)")
            }
        }
        guard let browser = setup.browser else {
            reportOwnAccountProblem("No bot's browser is picked, so Vello can't hear the Space.")
            return
        }
        let converter = self.converter
        switch BotBrowserHearing.method {
        case .processTap:
            let tap = BotBrowserAudioTap(browserBundleID: browser.bundleID, browserAppPath: setup.browserAppURL?.path)
            let tapSwitch = self.tapSwitch
            tap.onSamples = { buffer in if tapSwitch.isOn { converter.append(buffer) } }
            tap.onProblem = { [weak self] message in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.reportOwnAccountProblem(message) } }
            }
            tap.start()
            browserTap = tap
        case .screenCapture:
            let screenAudio = BotBrowserScreenAudio(browserBundleID: browser.bundleID, browserAppPath: setup.browserAppURL?.path)
            let tapSwitch = self.tapSwitch
            screenAudio.onSamples = { buffer in if tapSwitch.isOn { converter.append(buffer) } }
            screenAudio.onProblem = { [weak self] message in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.reportOwnAccountProblem(message) } }
            }
            browserScreenAudio = screenAudio
            Task { await screenAudio.start() }
            callLog("📞 Space: hearing the bot's browser through screen capture audio")
        }
    }

    private func reportOwnAccountProblem(_ message: String) {
        ownAccountProblem = message
        callLog("📞 Space: \(message)")
        onOwnAccountProblem?(message)
    }

    /// What the own-account sound is doing, for `ownAccountStatus`.
    var ownAccountReport: [String: Any] {
        ["hearingMethod": BotBrowserHearing.method.rawValue,
         "hearing": browserTap?.tappedProcessNames ?? browserScreenAudio?.capturedAppNames ?? [],
         "buffersHeard": browserTap?.buffersHeard ?? browserScreenAudio?.buffersHeard ?? 0,
         "loudestHeardDecibels": browserTap?.loudestDecibels ?? browserScreenAudio?.loudestDecibels ?? -100,
         "hearingProblem": browserTap?.lastError ?? browserScreenAudio?.lastError ?? "",
         "voiceDevice": virtualMic?.deviceName ?? "", "monitor": monitor != nil, "problem": ownAccountProblem ?? "",
         "voiceEngineRunning": channel.isEngineRunning, "loudestVoiceDecibels": loudestDecibelsSinceReset]
    }

    func close() {
        stopVoice()
        echoTestTimer?.invalidate()
        echoTestTimer = nil
        browserTap?.stop()
        browserTap = nil
        browserScreenAudio?.stop()
        browserScreenAudio = nil
        virtualMic?.stop()
        virtualMic = nil
        monitor?.stop()
        monitor = nil
        if isEchoCancelled { hub.stopVoiceProcessingCapture() }
        plainEngine?.inputNode.removeTap(onBus: 0)
        plainEngine?.stop()
        if let plainEngine {
            plainEngine.detach(channel.playerNode)
            plainEngine.detach(channel.timePitchUnit)
        }
        plainEngine = nil
        isEchoCancelled = false
        isOpen = false
    }

    /// A test file in place of the mic.
    func feed(_ buffer: AVAudioPCMBuffer) { converter.append(buffer) }

    /// Plays this after what's already queued.
    func play(_ buffer: AVAudioPCMBuffer) {
        // A Space's virtual mic engine can stop under a device change: started again before anything is lost.
        virtualMic?.ensureRunning()
        writeTee(buffer)
        monitor?.ensureRunning()
        if !segmentOpen {
            channel.startSegment(rate: 1)
            segmentOpen = true
        }
        let turn = generation
        scheduled += 1
        voiceLevel = Self.level(of: buffer)
        // The owner listening along on this Mac: the same voice, on its own player, not counted for when the turn ends.
        if let monitor {
            if !monitorSegmentOpen {
                monitor.channel.startSegment(rate: 1)
                monitorSegmentOpen = true
            }
            _ = monitor.channel.schedule(buffer) {}
        }
        let accepted = channel.schedule(buffer) { [weak self] in
            guard let self, self.generation == turn else { return }
            self.scheduled -= 1
            if self.scheduled == 0 {
                self.voiceLevel = 0
                self.onDrained?()
            }
        }
        if accepted {
            notePlayed(buffer)
            loudestDecibelsSinceReset = max(loudestDecibelsSinceReset, Self.decibels(of: buffer))
        } else {
            scheduled -= 1
            if scheduled == 0 { onDrained?() }
        }
    }

    /// The owner's clip, once, into the Space's virtual mic only (never the monitor or this Mac's speakers), `gainDecibels`
    /// down, as one mono buffer. Its length in seconds, or nil when it couldn't be read or played.
    @discardableResult
    func playClip(_ url: URL, gainDecibels: Double) -> TimeInterval? {
        guard let virtualMic else { return nil }
        virtualMic.ensureRunning()
        guard let file = try? AVAudioFile(forReading: url),
              let read = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: read)) != nil, read.frameLength > 0, let channels = read.floatChannelData,
              let mono = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: file.processingFormat.sampleRate, channels: 1)!,
                                          frameCapacity: read.frameLength),
              let out = mono.floatChannelData?[0] else {
            callLog("📞 Space: couldn't read the clip \(url.lastPathComponent)")
            return nil
        }
        let gain = Float(pow(10, gainDecibels / 20))
        let channelCount = Int(read.format.channelCount)
        for frame in 0..<Int(read.frameLength) {
            var sum: Float = 0
            for channel in 0..<channelCount { sum += channels[channel][frame] }
            out[frame] = max(-1, min(1, sum / Float(channelCount) * gain))
        }
        mono.frameLength = read.frameLength
        writeTee(mono)
        if !segmentOpen {
            channel.startSegment(rate: 1)
            segmentOpen = true
        }
        let turn = generation
        scheduled += 1
        let accepted = channel.schedule(mono) { [weak self] in
            guard let self, self.generation == turn else { return }
            self.scheduled -= 1
            if self.scheduled == 0 {
                self.voiceLevel = 0
                self.onDrained?()
            }
        }
        guard accepted else {
            scheduled -= 1
            return nil
        }
        notePlayed(mono)
        loudestDecibelsSinceReset = max(loudestDecibelsSinceReset, Self.decibels(of: mono))
        return Double(mono.frameLength) / file.processingFormat.sampleRate
    }

    /// Silence, now. What was queued is dropped.
    func stopVoice() {
        let now = Self.clock
        echo.stopped(at: now)
        if let echoTest {
            // What already played still comes back; what was queued never plays.
            let keep = max(0, Int(((now + echoTest.delay) - (echoTestStarted + echoTestEmitted)) * Self.echoTestRate))
            if echoTestFuture.count > keep { echoTestFuture.removeLast(echoTestFuture.count - keep) }
        }
        playheadEnd = now
        generation += 1
        scheduled = 0
        segmentOpen = false
        voiceLevel = 0
        channel.stop()
        monitorSegmentOpen = false
        monitor?.channel.stop()
    }

    private static func decibels(of buffer: AVAudioPCMBuffer) -> Double {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return -100 }
        var sum: Float = 0
        for index in 0..<Int(buffer.frameLength) { sum += samples[index] * samples[index] }
        return 20 * log10(Double(max(sqrt(sum / Float(buffer.frameLength)), 0.000_01)))
    }

    private static func level(of buffer: AVAudioPCMBuffer) -> CGFloat {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0.4 }
        var sum: Float = 0
        for index in 0..<Int(buffer.frameLength) { sum += samples[index] * samples[index] }
        let rms = sqrt(sum / Float(buffer.frameLength))
        return CGFloat(min(max((20 * log10(max(rms, 0.000_01)) + 50) / 40, 0), 1))
    }
}
