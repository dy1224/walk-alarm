import CoreLocation
import Foundation
import Observation

/// 울림 세션 동안에만 GPS를 켠다. 권한은 "앱을 사용하는 동안"만 쓴다.
///
/// 위치는 판정에만 쓰고 저장하지 않는다. 로그·CSV에도 좌표는 남기지 않는다.
@MainActor
@Observable
final class LocationTracker: NSObject, CLLocationManagerDelegate {

    static let shared = LocationTracker()

    enum Status: Equatable {
        case notDetermined, authorized, reduced, denied

        var text: String {
            switch self {
            case .notDetermined: "아직 묻지 않음"
            case .authorized: "허용됨"
            case .reduced: "정확한 위치 꺼짐"
            case .denied: "꺼져 있음"
            }
        }
    }

    private(set) var status: Status = .notDetermined
    private(set) var isTracking = false
    /// 마지막으로 받은 속력 (m/s).
    private(set) var speed: Double?

    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private var detector = GpsWalkDetector()

    private override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.activityType = .fitness
        manager.pausesLocationUpdatesAutomatically = false
        refreshStatus()
    }

    var isUsable: Bool { status == .authorized }

    func isWalking(now: Date) -> Bool { isUsable && detector.isWalking(now: now) }
    func hasSignal(now: Date) -> Bool { isUsable && detector.hasSignal(now: now) }
    func distance(now: Date) -> Double { detector.distance(now: now) }

    func refreshStatus() {
        let next: Status = switch manager.authorizationStatus {
        case .notDetermined: .notDetermined
        case .authorizedAlways, .authorizedWhenInUse:
            manager.accuracyAuthorization == .fullAccuracy ? .authorized : .reduced
        case .denied, .restricted: .denied
        @unknown default: .denied
        }
        guard next != status else { return }
        status = next
        AppLogger.shared.info("위치 권한 · \(next.text)", category: "gps")
    }

    /// 알람이 울릴 때 권한 창이 뜨지 않도록, 앱을 켤 때 미리 묻는다.
    func requestAuthorizationIfNeeded() {
        refreshStatus()
        guard status == .notDetermined else { return }
        manager.requestWhenInUseAuthorization()
    }

    func start() {
        refreshStatus()
        resetWindow()
        guard !isTracking else { return }
        isTracking = true
        manager.startUpdatingLocation()
        AppLogger.shared.info("GPS 켬 · 권한 \(status.text)", category: "gps")
    }

    func stop() {
        guard isTracking else { return }
        isTracking = false
        manager.stopUpdatingLocation()
        resetWindow()
        AppLogger.shared.info("GPS 끔", category: "gps")
    }

    /// 다시 울리거나 잠깐 멈추면 그 뒤의 새 움직임만 본다.
    func resetWindow() {
        detector.reset()
        speed = nil
    }

    // MARK: - CLLocationManagerDelegate (메인 스레드에서 만든 manager라 메인으로 온다)

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            LocationTracker.shared.refreshStatus()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let samples = locations.map {
            GpsSample(
                date: $0.timestamp,
                latitude: $0.coordinate.latitude,
                longitude: $0.coordinate.longitude,
                accuracy: $0.horizontalAccuracy,
                speed: $0.speed
            )
        }
        Task { @MainActor in
            LocationTracker.shared.receive(samples)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        let code = (error as NSError).code
        // 0은 "아직 위치를 못 찾음"이라 계속 기다리면 된다.
        guard code != 0 else { return }
        Task { @MainActor in
            AppLogger.shared.warn("GPS 오류 · \(code)", category: "gps")
        }
    }

    private func receive(_ samples: [GpsSample]) {
        guard isTracking else { return }
        for sample in samples {
            detector.add(sample)
        }
        if let last = samples.last {
            speed = last.speed >= 0 ? last.speed : nil
        }
    }
}
