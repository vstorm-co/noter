import AVFoundation
import Observation

nonisolated extension TimeInterval {
    /// "0:07" or "1:02:03", as transcripts write it.
    var clock: String {
        let whole = Int(max(self, 0))
        let (hours, minutes, seconds) = (whole / 3600, whole / 60 % 60, String(format: "%02d", whole % 60))
        return hours > 0 ? "\(hours):\(String(format: "%02d", minutes)):\(seconds)" : "\(minutes):\(seconds)"
    }
}

/// Plays a recording of a note. Only one plays at a time.
@Observable
final class Playback {
    static let rates: [Float] = [1, 1.25, 1.5, 2]
    static let rateKey = "playbackRate"
    static func name(of rate: Float) -> String { rate.formatted(.number.locale(Language.current.locale)) + "×" }

    /// The file name, as notes link to it.
    private(set) var recording: String?
    private(set) var duration: TimeInterval = 0
    private(set) var time: TimeInterval = 0
    private(set) var isPlaying = false
    var rate: Float {
        didSet {
            pitch.rate = rate
            defaults.set(rate, forKey: Self.rateKey)
        }
    }

    @ObservationIgnored private let engine: AVAudioEngine
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let player = AVAudioPlayerNode()
    /// Faster speech at its own height.
    @ObservationIgnored private let pitch = AVAudioUnitTimePitch()
    /// A call is recorded with the user on the left and everyone else on the right. Both ears should hear both.
    @ObservationIgnored private let middle = AVAudioMixerNode()
    @ObservationIgnored private var file: AVAudioFile?
    /// Where the sound that was given to the player begins.
    @ObservationIgnored private var start: TimeInterval = 0
    /// The player also reports sound that was thrown away by a jump.
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var clock: Task<Void, Never>?

    init(engine: AVAudioEngine = AVAudioEngine(), defaults: UserDefaults = .standard) {
        (self.engine, self.defaults) = (engine, defaults)
        let kept = defaults.float(forKey: Self.rateKey)
        rate = Self.rates.contains(kept) ? kept : 1
        [player, pitch, middle].forEach(engine.attach)
        pitch.rate = rate
        // Headphones were taken off, or another app took the sound. It goes on when the user wants it to.
        // Every model has one player for as long as the app runs, so this is never taken back.
        _ = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pause() }
        }
    }

    func play(_ name: String, at url: URL, from moment: TimeInterval = 0) throws {
        if recording != name {
            let file = try AVAudioFile(forReading: url)
            close()
            let format = file.processingFormat
            let mono = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1)
            engine.connect(player, to: pitch, format: format)
            engine.connect(pitch, to: middle, format: format)
            engine.connect(middle, to: engine.mainMixerNode, format: mono)
            (self.file, recording, duration) = (file, name, Double(file.length) / format.sampleRate)
        }
        time = min(max(moment, 0), duration)
        try resume()
    }

    func toggle() throws { if isPlaying { pause() } else { try resume() } }

    func seek(to moment: TimeInterval) throws {
        guard file != nil else { return }
        time = min(max(moment, 0), duration)
        if isPlaying { try resume() }
    }

    func pause() {
        guard isPlaying else { return }
        update()
        halt()
    }

    func close() {
        halt()
        engine.stop()
        (file, recording, duration, time) = (nil, nil, 0, 0)
    }

    /// The place reached by now; called while playing.
    func update() {
        guard isPlaying, let last = player.lastRenderTime, let at = player.playerTime(forNodeTime: last) else { return }
        time = min(max(start + Double(at.sampleTime) / at.sampleRate, start), duration)
    }

    private func resume() throws {
        guard let file else { return }
        halt()
        // At the end, playing means playing again.
        if duration - time < 0.05 { time = 0 }
        let rate = file.processingFormat.sampleRate
        let first = AVAudioFramePosition(time * rate)
        guard file.length > first else { return }
        #if os(iOS)
        try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try AVAudioSession.sharedInstance().setActive(true)
        #endif
        if !engine.isRunning { try engine.start() }
        start = time
        let turn = turn
        player.scheduleSegment(file, startingFrame: first, frameCount: AVAudioFrameCount(file.length - first), at: nil, completionCallbackType: .dataPlayedBack) { @Sendable [weak self] _ in
            Task { @MainActor in self?.ended(turn) }
        }
        player.play()
        isPlaying = true
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let self else { return }
                update()
            }
        }
    }

    private func halt() {
        turn += 1
        clock?.cancel()
        isPlaying = false
        player.stop()
    }

    private func ended(_ finished: Int) {
        guard finished == turn, isPlaying else { return }
        halt()
        time = duration
    }
}
