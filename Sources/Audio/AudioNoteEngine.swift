import Foundation
import AVFoundation

enum AudioError: Error, LocalizedError {
    case permissionDenied, cannotRecord
    var errorDescription: String? {
        switch self {
        case .permissionDenied: return "沒有麥克風權限，請到 設定 > 隱私權 開啟"
        case .cannotRecord: return "無法開始錄音"
        }
    }
}

/// 錄音 / 播放引擎。
/// T0 = 錄音開始的牆上時間 (epoch 秒)。筆畫時間戳由筆畫自帶的 creationDate − T0 得出（見 PencilKitBridge）。
@MainActor
final class AudioNoteEngine: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var isRecording = false
    @Published private(set) var isPlaying = false
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0

    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var timer: Timer?

    /// 錄音進行中已錄秒數（寫入時用來更新 AudioTrack.duration）
    var recordingElapsed: Double { recorder?.currentTime ?? 0 }

    // MARK: 錄音
    /// 回傳 T0（epoch 秒）
    func startRecording(to url: URL) async throws -> Double {
        let session = AVAudioSession.sharedInstance()
        guard await Self.requestPermission() else { throw AudioError.permissionDenied }
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
        try session.setActive(true)
        pause()
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 96_000,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ]
        let rec = try AVAudioRecorder(url: url, settings: settings)
        rec.prepareToRecord()
        guard rec.record() else { throw AudioError.cannotRecord }
        recorder = rec
        isRecording = true
        return Date().timeIntervalSince1970 - rec.currentTime
    }

    /// 停止錄音，回傳總長度（秒）
    @discardableResult
    func stopRecording() -> Double {
        let d = recorder?.currentTime ?? 0
        recorder?.stop()
        recorder = nil
        isRecording = false
        return d
    }

    private static func requestPermission() async -> Bool {
        await withCheckedContinuation { cont in
            AVAudioSession.sharedInstance().requestRecordPermission { cont.resume(returning: $0) }
        }
    }

    // MARK: 播放 / Seek
    func load(url: URL) {
        pause()
        player = try? AVAudioPlayer(contentsOf: url)
        player?.delegate = self
        player?.enableRate = true
        player?.prepareToPlay()
        duration = player?.duration ?? 0
        currentTime = 0
    }

    func unload() {
        pause()
        player = nil
        duration = 0
        currentTime = 0
    }

    func play() {
        guard let p = player, !isRecording else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default,
                                                         options: [.defaultToSpeaker, .allowBluetooth])
        try? AVAudioSession.sharedInstance().setActive(true)
        p.play()
        isPlaying = true
        startTimer()
    }

    func pause() {
        player?.pause()
        isPlaying = false
        timer?.invalidate()
        timer = nil
    }

    /// 跳到指定秒數（保持目前播放/暫停狀態）
    func seek(to t: Double) {
        guard let p = player else { return }
        let clamped = max(0, min(t, p.duration))
        p.currentTime = clamped
        currentTime = clamped
    }

    func setRate(_ r: Float) { player?.rate = r }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let p = self.player else { return }
                self.currentTime = p.currentTime
            }
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.isPlaying = false
            self.timer?.invalidate()
            self.timer = nil
            self.currentTime = self.player?.duration ?? 0
        }
    }
}
