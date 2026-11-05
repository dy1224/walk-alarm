import AVFoundation
import Foundation

/// 앱 안에서 울리는 알람 소리.
///
/// `.playback` 카테고리라 무음 스위치를 무시한다. 소리 파일 없이 경고음 WAV를 코드로 만들어 반복 재생한다.
///
/// 멈춤(MOVING·GRACE)은 재생을 멈추지 않고 볼륨만 0으로 내린다. 오디오가 계속 재생 중이어야
/// `UIBackgroundModes: audio`로 앱이 백그라운드에서 살아 있고, 앱을 벗어나는 순간 바로 다시 울릴 수 있다.
@MainActor
final class AlarmSound {

    /// 소리가 실제로 들리는 상태인지 (볼륨 1).
    private(set) var isAudible = false
    /// 울림 세션 중인지. 세션 중에는 재생이 끊기면 다시 튼다.
    private(set) var isActive = false

    private var player: AVAudioPlayer?
    private var observers: [any NSObjectProtocol] = []
    private var failureLogged = false

    init() {
        observe()
    }

    // MARK: - 조작

    func start() {
        guard !isActive else { return }
        isActive = true
        failureLogged = false
        play()
        AppLogger.shared.info("앱 내 울림 시작 · \(isAudible ? "소리 켬" : "소리 끔")", category: "sound")
    }

    func ring() {
        isAudible = true
        player?.volume = 1
        if isActive { ensurePlaying() }
    }

    func silence() {
        isAudible = false
        player?.volume = 0
    }

    func stop() {
        guard isActive else { return }
        isActive = false
        isAudible = false
        player?.stop()
        player = nil
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            AppLogger.shared.debug("오디오 세션 끄기 실패 · \(error.localizedDescription)", category: "sound")
        }
        AppLogger.shared.info("앱 내 울림 끝", category: "sound")
    }

    /// 1초마다 불린다. 전화·다른 앱 때문에 재생이 끊겼으면 다시 튼다.
    func ensurePlaying() {
        guard isActive else { return }
        if player?.isPlaying == true { return }
        play()
    }

    /// 시스템 볼륨 (0~1).
    var systemVolume: Float {
        AVAudioSession.sharedInstance().outputVolume
    }

    // MARK: - 내부

    private func play() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
        } catch {
            logFailure("오디오 세션 켜기 실패 · \(error.localizedDescription)")
            return
        }
        if player == nil {
            do {
                let p = try AVAudioPlayer(data: Self.tone, fileTypeHint: AVFileType.wav.rawValue)
                p.numberOfLoops = -1
                p.prepareToPlay()
                player = p
            } catch {
                logFailure("알람 소리 만들기 실패 · \(error.localizedDescription)")
                return
            }
        }
        player?.volume = isAudible ? 1 : 0
        if player?.play() == true {
            if failureLogged {
                AppLogger.shared.info("앱 내 울림 재생 다시 시작", category: "sound")
            }
            failureLogged = false
        } else {
            logFailure("알람 소리 재생 실패")
        }
    }

    /// 실패가 이어질 때 매초 로그가 쌓이지 않도록 한 번만 남긴다.
    private func logFailure(_ message: String) {
        guard !failureLogged else { return }
        failureLogged = true
        AppLogger.shared.error(message, category: "sound")
    }

    private func observe() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            MainActor.assumeIsolated {
                self?.handleInterruption(raw)
            }
        })
    }

    private func handleInterruption(_ raw: UInt?) {
        guard isActive, let raw, let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            AppLogger.shared.warn("앱 내 울림 중단됨 (전화·다른 소리)", category: "sound")
        case .ended:
            AppLogger.shared.info("앱 내 울림 중단 끝 · 다시 재생", category: "sound")
            play()
        @unknown default:
            break
        }
    }

    // MARK: - 경고음

    /// 1.2초 한 마디: 880Hz · 1175Hz · 880Hz 짧은 삐삐삐 + 쉼. 반복 재생한다.
    private static let tone: Data = makeTone()

    nonisolated private static func makeTone() -> Data {
        let rate = 44_100
        let length = 1.2
        let beep = 0.13
        let pattern: [(start: Double, frequency: Double)] = [(0.0, 880), (0.2, 1175), (0.4, 880)]

        var samples = [Int16](repeating: 0, count: Int(Double(rate) * length))
        for note in pattern {
            let first = Int(note.start * Double(rate))
            let count = Int(beep * Double(rate))
            for i in 0..<count where first + i < samples.count {
                let t = Double(i) / Double(rate)
                // 시작·끝 6ms를 부드럽게 해 딸깍 소리를 없앤다.
                let envelope = min(1, min(t, beep - t) / 0.006)
                let x = 2 * Double.pi * note.frequency * t
                let value = (0.7 * sin(x) + 0.2 * sin(3 * x)) * envelope
                samples[first + i] = Int16(value * Double(Int16.max))
            }
        }

        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        let dataBytes = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36) + dataBytes)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        append(UInt32(16))          // fmt 크기
        append(UInt16(1))           // PCM
        append(UInt16(1))           // 모노
        append(UInt32(rate))
        append(UInt32(rate * 2))    // byte rate
        append(UInt16(2))           // block align
        append(UInt16(16))          // bits
        data.append(contentsOf: Array("data".utf8))
        append(dataBytes)
        for s in samples { append(s) }
        return data
    }
}
