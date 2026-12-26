import Foundation

/// 울림 세션 1초 기록 한 줄.
struct RingRow: Sendable {
    let date: Date
    let state: String
    let meanBv: Double?
    let delta: Double?
    let significant: Bool
    let changesInWindow: Int
    let stillSeconds: Double
    let stepsTotal: Int
    let stepsInWindow: Int
    let movingSeconds: Double
    let graceLeft: Double?
    let appState: String
    let volume: Float
    /// GPS 판정. 좌표는 남기지 않는다.
    let gpsWalking: Bool
    let gpsSpeed: Double?
    let gpsDistance: Double?
    /// 지난 줄 이후 일어난 일(상태 전환·멈춤 버튼·앱 이탈). `|`로 잇는다.
    let events: [String]
}

/// 울림 세션 전체를 CSV 한 파일로 남긴다: `Documents/RingSessions/ring-날짜-시각.csv`.
///
/// 1초마다 한 줄. 상태 전환·멈춤 버튼 같은 사건은 그 뒤 첫 줄의 `events` 열에 붙는다.
/// 파일 쓰기는 전용 큐에서만 한다.
final class RingRecorder: @unchecked Sendable {

    private let queue = DispatchQueue(label: "com.geumdongyup.walkalarm.ring-recorder", qos: .utility)
    private var handle: FileHandle?
    private var startDate: Date?
    private var rows = 0

    static var directoryURL: URL {
        URL.documentsDirectory.appending(path: "RingSessions", directoryHint: .isDirectory)
    }

    /// 남아 있는 세션 CSV (최신이 먼저).
    static func allFiles() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil)) ?? []
        return urls
            .filter { $0.pathExtension == "csv" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    static func deleteAll() {
        for url in allFiles() {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// 새 세션 파일을 연다. 파일 경로를 돌려준다.
    func begin(at date: Date, reason: String) -> URL {
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let name = String(
            format: "ring-%04d%02d%02d-%02d%02d%02d.csv",
            c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0
        )
        let url = Self.directoryURL.appending(path: name)
        let header = "time,elapsed_s,state,bv_mean,delta_bv,significant,changes_in_window,still_s,steps_total,steps_in_window,moving_s,grace_left_s,app_state,volume,gps_walking,gps_speed_mps,gps_distance_m,events"
        queue.async { [self] in
            close()
            try? FileManager.default.createDirectory(at: Self.directoryURL, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: Data((header + "\n").utf8))
            handle = try? FileHandle(forWritingTo: url)
            _ = try? handle?.seekToEnd()
            startDate = date
            rows = 0
            write(Self.clean("# \(AppInfo.versionLine) · \(reason)"))
        }
        return url
    }

    func write(_ r: RingRow) {
        queue.async { [self] in
            guard handle != nil, let startDate else { return }
            let line = [
                AppLogger.stamp(r.date),
                Self.num(r.date.timeIntervalSince(startDate), 1),
                r.state,
                Self.num(r.meanBv, 3),
                Self.num(r.delta, 3),
                r.significant ? "1" : "0",
                String(r.changesInWindow),
                Self.num(r.stillSeconds, 0),
                String(r.stepsTotal),
                String(r.stepsInWindow),
                Self.num(r.movingSeconds, 1),
                Self.num(r.graceLeft, 0),
                r.appState,
                Self.num(Double(r.volume), 2),
                r.gpsWalking ? "1" : "0",
                Self.num(r.gpsSpeed, 2),
                Self.num(r.gpsDistance, 1),
                Self.clean(r.events.joined(separator: "|")),
            ].joined(separator: ",")
            write(line)
            rows += 1
        }
    }

    func end() {
        queue.async { [self] in
            if handle != nil {
                AppLogger.shared.info("울림 세션 CSV 저장 · \(rows)줄", category: "machine")
            }
            close()
        }
    }

    // MARK: - 내부

    private func write(_ line: String) {
        try? handle?.write(contentsOf: Data((line + "\n").utf8))
    }

    private func close() {
        try? handle?.close()
        handle = nil
        startDate = nil
    }

    /// CSV 칸을 깨뜨리지 않도록 쉼표·줄바꿈을 바꾼다.
    private static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: ",", with: ";")
            .replacingOccurrences(of: "\n", with: " ")
    }

    private static func num(_ value: Double?, _ digits: Int) -> String {
        guard let value, value.isFinite else { return "" }
        return String(format: "%.\(digits)f", value)
    }
}
