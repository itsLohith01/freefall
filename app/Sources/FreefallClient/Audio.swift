import AudioToolbox
import AVFoundation
import Combine
import Foundation

/// Converts any PCM buffer to 24 kHz mono 16-bit little-endian samples.
public final class PCMConverter {
    public static let outputFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000, channels: 1, interleaved: true)!
    let converter: AVAudioConverter

    public init?(from input: AVAudioFormat) {
        guard let c = AVAudioConverter(from: input, to: Self.outputFormat) else { return nil }
        // A discrete microphone layout has no speaker positions for a mono
        // downmix. Core Audio may return full buffers of zeros in that case.
        // Take the first input channel, leaving standard layouts unchanged.
        if input.channelCount > 1,
           input.channelLayout?.layoutTag == (kAudioChannelLayoutTag_DiscreteInOrder | input.channelCount) {
            c.channelMap = [0]
        }
        converter = c
    }

    public func convert(_ buffer: AVAudioPCMBuffer) -> [Int16] {
        let ratio = Self.outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 32)
        guard let out = AVAudioPCMBuffer(pcmFormat: Self.outputFormat, frameCapacity: capacity) else { return [] }
        var fed = false
        var err: NSError?
        converter.convert(to: out, error: &err) { _, status in
            if fed {
                status.pointee = .noDataNow
                return nil
            }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        guard err == nil, let p = out.int16ChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: p[0], count: Int(out.frameLength)))
    }
}

/// Collects samples and emits fixed-size chunks (default 40 ms at 24 kHz).
public struct PCMChunker {
    public let samplesPerChunk: Int
    var pending: [Int16] = []

    public init(chunkMs: Int = 40, sampleRate: Int = 24_000) {
        precondition((20...40).contains(chunkMs), "chunks are 20-40 ms")
        samplesPerChunk = sampleRate * chunkMs / 1000
    }

    /// Little-endian PCM16 chunks ready to send.
    public mutating func push(_ samples: [Int16]) -> [Data] {
        pending += samples
        var out: [Data] = []
        while pending.count >= samplesPerChunk {
            let chunk = pending.prefix(samplesPerChunk)
            pending.removeFirst(samplesPerChunk)
            out.append(Self.littleEndian(Array(chunk)))
        }
        return out
    }

    public mutating func flush() -> Data? {
        guard !pending.isEmpty else { return nil }
        defer { pending.removeAll() }
        return Self.littleEndian(pending)
    }

    public static func littleEndian(_ s: [Int16]) -> Data {
        var d = Data(capacity: s.count * 2)
        for v in s {
            let u = UInt16(bitPattern: v)
            d.append(UInt8(u & 0xFF))
            d.append(UInt8(u >> 8))
        }
        return d
    }
}

/// RMS level in 0...1 (dBFS -50...0 mapped linearly), drives the listening rings.
public enum AudioLevel {
    public static func rms(_ s: [Int16]) -> Double {
        guard !s.isEmpty else { return 0 }
        var sum = 0.0
        for v in s { let f = Double(v) / 32768; sum += f * f }
        return (sum / Double(s.count)).squareRoot()
    }

    public static func level(_ s: [Int16]) -> Double {
        let r = rms(s)
        guard r > 0 else { return 0 }
        let db = 20 * log10(r)
        return min(1, max(0, (db + 50) / 50))
    }
}

/// Request access without opening an audio stream.
@MainActor
public final class MicrophonePermission: ObservableObject {
    @Published public private(set) var status: AVAuthorizationStatus
    @Published public private(set) var requesting = false
    private let readStatus: () -> AVAuthorizationStatus
    private let request: () async -> Bool

    public convenience init() {
        self.init(readStatus: { MicStreamer.permission },
                  request: { await AVCaptureDevice.requestAccess(for: .audio) })
    }

    init(readStatus: @escaping () -> AVAuthorizationStatus, request: @escaping () async -> Bool) {
        self.readStatus = readStatus
        self.request = request
        status = readStatus()
    }

    public func refresh() {
        let current = readStatus()
        if current != status { status = current }
    }

    public func resolve(openSettings: () -> Void) async {
        guard !requesting else { return }
        refresh()
        guard status == .notDetermined else {
            openSettings()
            return
        }
        requesting = true
        defer { requesting = false }
        _ = await request()
        refresh()
    }
}

/// The microphone stream `AppState` drives. `MicStreamer` is the real one;
/// tests substitute a fake that records calls and feeds synthetic PCM.
public protocol MicrophoneStreaming: AnyObject {
    var onChunk: ((Data) -> Void)? { get set }
    var onLevel: ((Double) -> Void)? { get set }
    var deviceID: UInt32? { get set }
    func start() throws
    func stop()
}

/// Microphone -> 24 kHz mono PCM16 chunks. Starting it opens the mic (and may
/// prompt for permission); nothing starts it until the user holds the talk key.
public final class MicStreamer: MicrophoneStreaming {
    let engine = AVAudioEngine()
    var converter: PCMConverter?
    var chunker = PCMChunker()
    public var onChunk: ((Data) -> Void)?
    public var onLevel: ((Double) -> Void)?
    public private(set) var running = false
    /// Core Audio device to open; nil = the system default input.
    public var deviceID: UInt32?

    public init() {}

    public static var permission: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .audio) }

    public func start() throws {
        guard !running else { return }
        let input = engine.inputNode
        if var id = deviceID, let unit = input.audioUnit {
            // A device that vanished since Settings listed it: keep the default.
            _ = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                     &id, UInt32(MemoryLayout<UInt32>.size))
        }
        let fmt = Self.tapFormat(hardware: input.inputFormat(forBus: 0), node: input.outputFormat(forBus: 0))
        converter = PCMConverter(from: fmt)
        input.installTap(onBus: 0, bufferSize: 1024, format: fmt) { [weak self] buf, _ in self?.handle(buf) }
        do {
            try engine.start()
        } catch {
            // Left in place, this tap makes the next start install a second
            // one on bus 0, and AVAudioEngine raises an uncaught exception.
            input.removeTap(onBus: 0)
            throw error
        }
        running = true
    }

    /// The format the microphone tap is installed with: the input hardware's
    /// own (public #1207). After a switch to the saved device, the node's
    /// output format can still carry the output device's rate (44.1 kHz with
    /// the input at 48 kHz), and installTap then raises "format mismatch" and
    /// the mic never starts. `PCMConverter` resamples either way. The node's
    /// format stays the fallback when the hardware reports none.
    static func tapFormat(hardware: AVAudioFormat, node: AVAudioFormat) -> AVAudioFormat {
        hardware.sampleRate > 0 && hardware.channelCount > 0 ? hardware : node
    }

    public func stop() {
        guard running else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        running = false
        if let tail = chunker.flush() { onChunk?(tail) }
    }

    /// Public so tests can feed generated buffers without a microphone.
    public func handle(_ buf: AVAudioPCMBuffer) {
        if converter == nil { converter = PCMConverter(from: buf.format) }
        guard let samples = converter?.convert(buf), !samples.isEmpty else { return }
        onLevel?(AudioLevel.level(samples))
        for c in chunker.push(samples) { onChunk?(c) }
    }
}

/// Watches whether PCM is still arriving while capture is active. Pure and
/// clock-injected so tests can drive stalls and recoveries without waiting.
/// Any PCM counts, including silence: only missing callbacks are a stall.
public struct MicrophoneAudioWatch: Equatable, Sendable {
    public static let defaultTimeout: TimeInterval = 2.0
    public let timeout: TimeInterval
    private var startedAt: TimeInterval?
    private var lastPCM: TimeInterval?
    private var warned = false

    public init(timeout: TimeInterval = Self.defaultTimeout) { self.timeout = timeout }

    public var isActive: Bool { startedAt != nil }

    public mutating func start(now: TimeInterval) {
        startedAt = now
        lastPCM = nil
        warned = false
    }

    public mutating func stop() {
        startedAt = nil
        lastPCM = nil
        warned = false
    }

    /// A PCM callback arrived. Returns true when this ends a stall that was
    /// already warned about, so the caller can clear the warning once.
    @discardableResult
    public mutating func pcm(now: TimeInterval) -> Bool {
        guard startedAt != nil else { return false }
        lastPCM = now
        let recovered = warned
        warned = false
        return recovered
    }

    /// While a warned stall goes on: seconds since the last PCM (or since
    /// capture started). nil when there is no warned stall.
    public func stalledFor(now: TimeInterval) -> TimeInterval? {
        guard let start = startedAt, warned else { return nil }
        return now - (lastPCM ?? start)
    }

    /// True once per stall, when no PCM arrived for `timeout` seconds since
    /// capture started or the last callback.
    public mutating func check(now: TimeInterval) -> Bool {
        guard let start = startedAt, !warned else { return false }
        guard now - (lastPCM ?? start) >= timeout else { return false }
        warned = true
        return true
    }
}

/// Local energy VAD with adaptive noise floor, pre-roll, hangover, and steady
/// noise escape. Mirrors `src/freefall/audio/vad.py` so silence is gated on
/// the Mac before any audio is sent to the brain or model provider.
public struct EnergyVAD: Sendable {
    public enum Event: Equatable, Sendable {
        case start(preRoll: Data)
        case speech(Data)
        case end
    }

    public let sampleRate: Int
    public let marginDb: Double
    public let minDb: Double
    public let startMs: Int
    public let hangoverMs: Int
    public let noiseEscapeMs: Int
    public let noiseEscapeDb: Double
    public let noiseSteadyDb: Double
    public let maxUtteranceSeconds: Double
    public private(set) var noiseDb: Double
    public private(set) var isActive = false

    private var voicedSamples = 0
    private var silentSamples = 0
    private var steadySamples = 0
    private var steadyLo = 0.0
    private var steadyHi = 0.0
    private var peakDb = -120.0
    private var utteranceSamples = 0
    private var preRoll: [Data] = []
    private let maxPreRollChunks = 10

    public init(
        sampleRate: Int = 24_000,
        marginDb: Double = 12.0,
        minDb: Double = -45.0,
        startMs: Int = 90,
        hangoverMs: Int = 500,
        noiseEscapeMs: Int = 750,
        noiseEscapeDb: Double = 10.0,
        noiseSteadyDb: Double = 6.0,
        maxUtteranceSeconds: Double = 20.0,
        noiseDb: Double = -60.0
    ) {
        self.sampleRate = sampleRate
        self.marginDb = marginDb
        self.minDb = minDb
        self.startMs = startMs
        self.hangoverMs = hangoverMs
        self.noiseEscapeMs = noiseEscapeMs
        self.noiseEscapeDb = noiseEscapeDb
        self.noiseSteadyDb = noiseSteadyDb
        self.maxUtteranceSeconds = maxUtteranceSeconds
        self.noiseDb = noiseDb
    }

    public static func rmsDbfs(_ pcm: Data) -> Double {
        let count = pcm.count / 2
        guard count > 0 else { return -120.0 }
        var sum = 0.0
        pcm.withUnsafeBytes { raw in
            for i in 0..<count {
                let lo = UInt16(raw[i * 2])
                let hi = UInt16(raw[i * 2 + 1])
                let sample = Int16(bitPattern: lo | (hi << 8))
                let d = Double(sample)
                sum += d * d
            }
        }
        let mean = sum / Double(count)
        guard mean > 0 else { return -120.0 }
        return 20.0 * log10(mean.squareRoot() / 32768.0)
    }

    public mutating func feed(_ pcm: Data) -> [Event] {
        let samples = pcm.count / 2
        guard samples > 0 else { return [] }
        let db = Self.rmsDbfs(pcm)
        let voiced = db > max(minDb, noiseDb + marginDb)
        if !voiced && !isActive {
            noiseDb = 0.95 * noiseDb + 0.05 * db
        }
        var out: [Event] = []
        if !isActive {
            preRoll.append(pcm)
            if preRoll.count > maxPreRollChunks { preRoll.removeFirst(preRoll.count - maxPreRollChunks) }
            voicedSamples = voiced ? voicedSamples + samples : 0
            peakDb = voiced ? max(peakDb, db) : -120.0
            if voicedSamples * 1000 >= startMs * sampleRate {
                isActive = true
                silentSamples = 0
                steadySamples = 0
                var buf = Data()
                for c in preRoll { buf.append(c) }
                utteranceSamples = buf.count / 2
                preRoll.removeAll(keepingCapacity: true)
                out.append(.start(preRoll: buf))
            }
            return out
        }

        utteranceSamples += samples
        if voiced { peakDb = max(peakDb, db) }
        silentSamples = voiced ? 0 : silentSamples + samples
        trackSteady(db: db, voiced: voiced, samples: samples)
        out.append(.speech(pcm))

        let escaped = noiseEscapeMs > 0 && steadySamples * 1000 >= noiseEscapeMs * sampleRate
        if escaped {
            noiseDb = max(noiseDb, steadyHi)
        }
        if silentSamples * 1000 >= hangoverMs * sampleRate
            || escaped
            || Double(utteranceSamples) / Double(sampleRate) >= maxUtteranceSeconds
        {
            out.append(.end)
            isActive = false
            voicedSamples = 0
            silentSamples = 0
            steadySamples = 0
            peakDb = -120.0
            utteranceSamples = 0
            preRoll.removeAll(keepingCapacity: true)
        }
        return out
    }

    public mutating func reset() {
        isActive = false
        voicedSamples = 0
        silentSamples = 0
        steadySamples = 0
        steadyLo = 0.0
        steadyHi = 0.0
        peakDb = -120.0
        utteranceSamples = 0
        preRoll.removeAll(keepingCapacity: true)
    }

    private mutating func trackSteady(db: Double, voiced: Bool, samples: Int) {
        guard voiced else { return }
        if db > peakDb - noiseEscapeDb {
            steadySamples = 0
            return
        }
        let lo = min(steadyLo, db)
        let hi = max(steadyHi, db)
        if steadySamples > 0 && hi - lo <= noiseSteadyDb {
            steadyLo = lo
            steadyHi = hi
            steadySamples += samples
        } else {
            steadyLo = db
            steadyHi = db
            steadySamples = samples
        }
    }
}
