import Accelerate
import AVFoundation
import CoreAudio
import os
#if os(iOS)
import UIKit
#endif

/// Sound on its way from an audio callback to the writer. The memory is set aside once, and the lock is held only for a copy,
/// because the system does not wait for a callback that is late.
nonisolated final class SampleQueue: @unchecked Sendable {
    private struct Position { var (start, count, rate) = (0, 0, 0.0) }

    /// More than two seconds at the highest rate in use.
    private let capacity = 1 << 19
    private let memory: UnsafeMutablePointer<Float>
    private let position = OSAllocatedUnfairLock(initialState: Position())

    init() { memory = .allocate(capacity: capacity) }
    deinit { memory.deallocate() }

    /// Keeps the mean of all channels. When nobody reads, the newest sound is dropped.
    func add(_ buffers: UnsafeMutableAudioBufferListPointer, rate: Double) {
        let channels = buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
        guard channels > 0, let first = buffers.first, first.mNumberChannels > 0 else { return }
        let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size / Int(first.mNumberChannels)
        position.withLockUnchecked { at in
            // What came from the last device cannot be mixed with the new rate.
            if at.rate != rate { at = Position(start: 0, count: 0, rate: rate) }
            for frame in 0..<min(frames, capacity - at.count) {
                var sum: Float = 0
                for buffer in buffers {
                    guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                    let width = Int(buffer.mNumberChannels)
                    guard (frame + 1) * width * MemoryLayout<Float>.size <= Int(buffer.mDataByteSize) else { continue }
                    for channel in 0..<width { sum += data[frame * width + channel] }
                }
                memory[(at.start + at.count) & (capacity - 1)] = sum / Float(channels)
                at.count += 1
            }
        }
    }

    func take() -> (samples: [Float], rate: Double) {
        // Made between the locks, so that a callback never waits for memory. Sound that comes meanwhile stays for the next time.
        var samples = [Float](repeating: 0, count: position.withLockUnchecked { $0.count })
        let rate = samples.withUnsafeMutableBufferPointer { target in
            nonisolated(unsafe) let target = target
            return position.withLockUnchecked { at in
                // Fewer when the device changed in between.
                let count = min(target.count, at.count)
                let head = min(count, capacity - at.start)
                if let to = target.baseAddress {
                    to.update(from: memory + at.start, count: head)
                    (to + head).update(from: memory, count: count - head)
                }
                at.start = (at.start + count) & (capacity - 1)
                at.count -= count
                return at.rate
            }
        }
        return (samples, rate)
    }
}

/// One side of a recording. Two devices have two clocks, and one of them may stop for a while,
/// so each side gives exactly as much sound as time has passed, with silence where it had none.
nonisolated struct RecordingTrack {
    /// Waits before it starts, so that a late callback does not leave a hole.
    static let cushion = 4_800
    /// A device whose clock runs fast must not fall behind the other side.
    static let limit = 24_000
    private var waiting: [Float] = []
    private var filling = true

    mutating func add(_ samples: [Float]) { waiting += samples }

    mutating func take(_ count: Int) -> [Float] {
        if waiting.count > count + Self.limit { waiting.removeFirst(waiting.count - count - Self.cushion) }
        if filling {
            guard waiting.count >= Self.cushion else { return [Float](repeating: 0, count: count) }
            filling = false
        }
        let given = min(count, waiting.count)
        let samples = waiting.prefix(given) + [Float](repeating: 0, count: count - given)
        waiting.removeFirst(given)
        if given < count { filling = true }
        return Array(samples)
    }

    /// The end of the sound, which would otherwise be cut off by the cushion.
    var rest: Int { waiting.count }
}

/// AAC in a stream of independent packets: whatever ends the app, everything written before stays readable.
/// An m4a file is unreadable until it is closed, so it is made at the end, by copying the packets.
nonisolated final class RecordingFile {
    static let rate = 24_000.0
    private let file: AVAudioFile
    private(set) var frames: Int64 = 0

    init(_ url: URL, channels: Int) throws {
        file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Self.rate, AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: channels * 32_000,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    func write(_ tracks: [[Float]]) throws {
        guard let count = tracks.first?.count, count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(count)) else { return }
        buffer.frameLength = buffer.frameCapacity
        for (channel, samples) in tracks.enumerated() {
            samples.withUnsafeBufferPointer { source in
                if let from = source.baseAddress { buffer.floatChannelData?[channel].update(from: from, count: count) }
            }
        }
        try file.write(from: buffer)
        frames += Int64(count)
    }

    struct Failure: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { tr("The recording could not be read (\(Int(status))).") }
    }

    /// Copies the packets of a finished or interrupted recording into an m4a file, without encoding them again.
    static func finish(_ source: URL, into target: URL) throws {
        func check(_ status: OSStatus) throws { if status != noErr { throw Failure(status: status) } }
        var (input, output): (AudioFileID?, AudioFileID?)
        try check(AudioFileOpenURL(source as CFURL, .readPermission, kAudioFileAAC_ADTSType, &input))
        guard let input else { return }
        defer { AudioFileClose(input) }
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: format))
        try check(AudioFileGetProperty(input, kAudioFilePropertyDataFormat, &size, &format))
        try check(AudioFileGetPropertyInfo(input, kAudioFilePropertyMagicCookieData, &size, nil))
        var cookie = [UInt8](repeating: 0, count: Int(size))
        try check(AudioFileGetProperty(input, kAudioFilePropertyMagicCookieData, &size, &cookie))

        try check(AudioFileCreateWithURL(target as CFURL, kAudioFileM4AType, &format, .eraseFile, &output))
        guard let output else { return }
        var packet: Int64 = 0
        do {
            try check(AudioFileSetProperty(output, kAudioFilePropertyMagicCookieData, size, &cookie))
            var bytes = [UInt8](repeating: 0, count: 1 << 18)
            var descriptions = [AudioStreamPacketDescription](repeating: AudioStreamPacketDescription(), count: 256)
            while true {
                var (length, count) = (UInt32(bytes.count), UInt32(descriptions.count))
                let status = AudioFileReadPacketData(input, false, &length, &descriptions, packet, &count, &bytes)
                // A crash can leave half a packet at the end. Everything before it is kept.
                if count == 0 { if packet == 0 { throw Failure(status: status) } else { break } }
                try check(AudioFileWritePackets(output, false, length, &descriptions, packet, &count, bytes))
                packet += Int64(count)
            }
        } catch {
            AudioFileClose(output)
            throw error
        }
        // The table of packets is written now, so a full disk shows here.
        try check(AudioFileClose(output))
    }
}

/// A microphone that runs until `stop`.
nonisolated protocol Microphone: AnyObject {
    var isRunning: Bool { get }
    func stop()
}

/// The chosen input, or the one of the system. `changed` comes after headphones were plugged in or taken away.
nonisolated final class SystemMicrophone: Microphone {
    private struct Missing: LocalizedError {
        var errorDescription: String? { tr("No microphone was found.") }
    }

    /// A new engine each time: an old one keeps the format of a device that may be gone.
    private let engine = AVAudioEngine()
    private let observer: any NSObjectProtocol
    var isRunning: Bool { engine.isRunning }

    init(_ samples: SampleQueue, device: String?, changed: @escaping @Sendable () -> Void) throws {
        #if os(iOS)
        try AVAudioSession.sharedInstance().setCategory(.record)
        try AVAudioSession.sharedInstance().setActive(true)
        #else
        // Before anything asks for the format. A device that is not connected leaves the choice to the system.
        if let device, var object = AudioDevice.object(device), let unit = engine.inputNode.audioUnit {
            let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &object, UInt32(MemoryLayout<AudioObjectID>.size))
            if status != noErr { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        }
        #endif
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, format.commonFormat == .pcmFormatFloat32 else { throw Missing() }
        let rate = format.sampleRate
        engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
            samples.add(UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList), rate: rate)
        }
        engine.prepare()
        try engine.start()
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in changed() }
    }

    func stop() {
        NotificationCenter.default.removeObserver(observer)
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}

/// The microphone and the sound of the Mac, written to one file by a timer on a queue of its own.
/// Everything but the queues of samples is touched only on `queue`.
nonisolated final class SystemAudioCapture: AudioCapture, @unchecked Sendable {
    private let queue = DispatchQueue(label: "co.vstorm.noter.recording", qos: .userInitiated)
    private let latest = OSAllocatedUnfairLock(initialState: AudioMeter())

    private final class Side {
        let samples = SampleQueue()
        var track = RecordingTrack()
        var resampler: (rate: Double, change: Resampler)?

        func collect() throws {
            let (new, rate) = samples.take()
            guard !new.isEmpty else { return }
            if resampler?.rate != rate { resampler = Resampler(from: rate, to: RecordingFile.rate).map { (rate, $0) } }
            if let change = resampler?.change { track.add(try change.convert(new)) }
        }
    }

    private var file: RecordingFile?
    private var microphone = Side()
    private var mac: Side?
    private var source: (any Microphone)?
    private var sources = AudioSources()
    private let open: OpenMicrophone
    private var tap: (any Sendable)?
    #if os(macOS)
    private var speakersBlock: AudioObjectPropertyListenerBlock?
    #else
    private var observers: [any NSObjectProtocol] = []
    #endif
    /// Something of the system took the microphone, and Noter takes it back as soon as it can.
    private var isInterrupted = false { didSet { latest.withLock { [isInterrupted] in $0.interrupted = isInterrupted } } }
    private var timer: (any DispatchSourceTimer)?
    /// When the running part began and how much of the file was written before it.
    private var running: (since: SuspendingClock.Instant, frames: Int64)?
    private var lastAttempt = SuspendingClock.now

    typealias OpenMicrophone = @Sendable (SampleQueue, _ device: String?, _ changed: @escaping @Sendable () -> Void) throws -> any Microphone

    /// `open` is replaced in tests, which have no microphone.
    init(open: @escaping OpenMicrophone = { try SystemMicrophone($0, device: $1, changed: $2) }) { self.open = open }

    // MARK: Contract

    func isAllowed() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .audio)
        default: false
        }
    }

    func start(into url: URL, from sources: AudioSources) async throws -> String? {
        try await onQueue {
            self.latest.withLock { $0 = AudioMeter() }
            (self.microphone, self.mac, self.sources) = (Side(), nil, sources)
            try self.startMicrophone()
            var failure: String?
            if sources.mac {
                let side = Side()
                do {
                    try self.startMac(into: side.samples)
                    self.mac = side
                } catch { failure = error.localizedDescription }
            }
            do {
                self.file = try RecordingFile(url, channels: self.mac == nil ? 1 : 2)
            } catch {
                self.stopSources()
                throw error
            }
            self.watchSystem()
            self.run()
            return failure
        }
    }

    func pause() async {
        try? await onQueue {
            self.halt()
            self.isInterrupted = false
        }
    }

    func resume() async throws {
        try await onQueue {
            guard self.file != nil, self.running == nil else { return }
            try self.startMicrophone()
            self.run()
            self.isInterrupted = false
            if self.mac != nil { self.restartMac() }
        }
    }

    func stop() async {
        try? await onQueue {
            self.halt()
            self.forgetSystem()
            // Closing the file writes its last packets.
            self.file = nil
        }
    }

    func meter() -> AudioMeter {
        latest.withLock { meter in
            defer {
                meter.microphone = 0
                if meter.mac != nil { meter.mac = 0 }
            }
            return meter
        }
    }

    private func onQueue<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in queue.async { continuation.resume(with: Result(catching: work)) } }
    }

    // MARK: Writing

    private func run() {
        running = (.now, file?.frames ?? 0)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.05, repeating: 0.05)
        timer.setEventHandler { [weak self] in self?.write() }
        timer.resume()
        self.timer = timer
    }

    private func halt() {
        guard running != nil else { return }
        stopSources()
        write(isLast: true)
        timer?.cancel()
        (timer, running) = (nil, nil)
    }

    private func write(isLast: Bool = false) {
        guard let file, let running else { return }
        do {
            try microphone.collect()
            try mac?.collect()
            let passed = SuspendingClock.now - running.since
            let due = Int64((Double(passed.components.seconds) + Double(passed.components.attoseconds) / 1e18) * RecordingFile.rate)
            let rest = isLast ? max(microphone.track.rest, mac?.track.rest ?? 0) : 0
            let count = max(Int(due - (file.frames - running.frames)), rest)
            guard count > 0 else { return }
            let own = microphone.track.take(count)
            let others = mac?.track.take(count)
            try file.write([own, others].compactMap(\.self))
            let (level, macLevel, seconds) = (Self.peak(own), others.map(Self.peak), Double(file.frames) / RecordingFile.rate)
            latest.withLock { meter in
                meter.seconds = seconds
                meter.microphone = max(meter.microphone, level)
                if let macLevel { meter.mac = max(meter.mac ?? 0, macLevel) }
            }
        } catch {
            // Keeps what is in the file; the user is told and decides when to stop.
            let reason = error.localizedDescription
            latest.withLock { $0.failure = reason }
            timer?.cancel()
        }
        guard !isLast, .now - lastAttempt > .seconds(2) else { return }
        if source == nil { restartMicrophone() }
        if mac != nil, tap == nil { restartMac() }
    }

    private static func peak(_ samples: [Float]) -> Float { vDSP.maximumMagnitude(samples) }

    // MARK: Sources

    private func startMicrophone() throws {
        source = try open(microphone.samples, sources.input) { [weak self] in
            // The engine must not be released inside its own notification.
            guard let self else { return }
            queue.async { if self.source?.isRunning == false { self.restartMicrophone() } }
        }
    }

    private func stopMicrophone() {
        source?.stop()
        source = nil
    }

    /// After headphones were plugged in or taken away. Until it works, the recording goes on with silence on this side.
    private func restartMicrophone() {
        guard running != nil else { return }
        stopMicrophone()
        lastAttempt = .now
        try? startMicrophone()
        let lost = source == nil
        latest.withLock { $0.microphoneLost = lost }
    }

    private func startMac(into samples: SampleQueue) throws {
        #if os(macOS)
        if #available(macOS 14.4, *) { tap = try MacAudioTap(samples, output: sources.output) }
        #endif
    }

    /// The tap has the sample rate of the speakers, so it is made again for new ones.
    private func restartMac() {
        guard running != nil, let mac else { return }
        tap = nil
        lastAttempt = .now
        try? startMac(into: mac.samples)
        let lost = tap == nil
        latest.withLock { $0.macLost = lost }
    }

    private func stopSources() {
        stopMicrophone()
        tap = nil
    }

    #if os(macOS)
    private static let speakers = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)

    /// New speakers need a new tap.
    private func watchSystem() {
        guard mac != nil else { return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.restartMac() }
        var address = Self.speakers
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, block) == noErr { speakersBlock = block }
    }

    private func forgetSystem() {
        guard let block = speakersBlock else { return }
        var address = Self.speakers
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, block)
        speakersBlock = nil
    }
    #else
    // MARK: Phone calls

    private func watchSystem() {
        let center = NotificationCenter.default
        func watch(_ name: Notification.Name, _ react: @escaping @Sendable (SystemAudioCapture, UInt?) -> Void) {
            observers.append(center.addObserver(forName: name, object: nil, queue: nil) { [weak self] notification in
                let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                guard let self else { return }
                queue.async { react(self, type) }
            })
        }
        watch(AVAudioSession.interruptionNotification) { capture, type in
            if type == AVAudioSession.InterruptionType.began.rawValue { capture.interrupt() } else { capture.goOn() }
        }
        // The system does not promise to tell about the end of a call, and it may refuse the microphone in the background.
        watch(UIApplication.didBecomeActiveNotification) { capture, _ in capture.goOn() }
        watch(AVAudioSession.mediaServicesWereResetNotification) { capture, _ in
            capture.interrupt()
            capture.goOn()
        }
    }

    private func forgetSystem() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        isInterrupted = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Time does not count until the microphone is back: iOS may stop Noter for the whole call.
    private func interrupt() {
        guard running != nil else { return }
        halt()
        isInterrupted = true
    }

    private func goOn() {
        guard isInterrupted, file != nil, (try? startMicrophone()) != nil else { return }
        run()
        isInterrupted = false
    }
    #endif
}

#if os(macOS)
/// Everything the Mac plays, or what it plays on one device, through a tap that only Noter sees. The system asks for permission when it starts for the first time,
/// and without permission it gives silence instead of an error.
@available(macOS 14.4, *)
nonisolated private final class MacAudioTap: @unchecked Sendable {
    private struct Failure: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { tr("Core Audio error \(Int(status))") }
    }

    private let queue = DispatchQueue(label: "co.vstorm.noter.mac-audio", qos: .userInteractive)
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var callback: AudioDeviceIOProcID?

    init(_ samples: SampleQueue, output: String?) throws {
        do { try start(samples, output) } catch {
            stop()
            throw error
        }
    }

    deinit { stop() }

    private func check(_ status: OSStatus) throws { if status != noErr { throw Failure(status: status) } }

    private func start(_ samples: SampleQueue, _ output: String?) throws {
        // Without the chosen device there would be nothing to hear on it, so then everything is recorded.
        let description = if let output, AudioDevice.object(output) != nil {
            CATapDescription(excludingProcesses: [], deviceUID: output, stream: 0)
        } else {
            CATapDescription(monoGlobalTapButExcludeProcesses: [])
        }
        description.name = "Noter"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try check(AudioHardwareCreateProcessTap(description, &tap))

        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: format))
        try check(AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format))
        guard format.mSampleRate > 0, format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mBitsPerChannel == 32 else { throw Failure(status: kAudioDeviceUnsupportedFormatError) }

        // The device holds only the tap. With a speaker inside, the microphone of a headset would be mixed in.
        let settings: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Noter", kAudioAggregateDeviceUIDKey: UUID().uuidString, kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
        ]
        try check(AudioHardwareCreateAggregateDevice(settings as CFDictionary, &device))
        let rate = format.mSampleRate
        try check(AudioDeviceCreateIOProcIDWithBlock(&callback, device, queue) { _, input, _, _, _ in
            samples.add(UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)), rate: rate)
        })
        try check(AudioDeviceStart(device, callback))
    }

    private func stop() {
        if let callback {
            AudioDeviceStop(device, callback)
            AudioDeviceDestroyIOProcID(device, callback)
        }
        if device != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(device) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
    }
}
#endif
