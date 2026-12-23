import CoreLocation
import JinnianCore
import SwiftUI

private extension CampusSky {
  var symbol: String {
    switch self {
    case .sun: "sun.max.fill"
    case .mixed: "cloud.sun.fill"
    case .cloudy: "cloud.fill"
    case .rain: "cloud.rain.fill"
    case .snow: "cloud.snow.fill"
    case .storm: "cloud.bolt.rain.fill"
    case .fog: "cloud.fog.fill"
    }
  }
  var glow: Color {
    switch self {
    case .sun, .mixed: .orange
    case .storm: .indigo
    case .snow, .rain: .cyan
    case .cloudy, .fog: .gray
    }
  }
}

@MainActor private final class CampusWeather: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
  @Published var sky: CampusSky?
  @Published var local = false
  private var manager: CLLocationManager?
  private var timestamp = Date.distantPast
  private var lastAttempt = Date.distantPast
  private var fetch: Task<Void, Never>?
  private var wantsLocal = false

  func update(local requested: Bool, demo: Bool, force: Bool) {
    if demo { sky = .mixed; return }
    if wantsLocal != requested || Date().timeIntervalSince(timestamp) > 3600 { sky = nil }
    guard force || wantsLocal != requested || Date().timeIntervalSince(lastAttempt) >= 1200 else { return }
    lastAttempt = Date()
    wantsLocal = requested
    fetch?.cancel()
    manager?.delegate = nil
    manager = nil
    if requested {
      let location = CLLocationManager()
      manager = location
      location.desiredAccuracy = kCLLocationAccuracyThreeKilometers
      location.delegate = self
      if location.authorizationStatus == .notDetermined { location.requestWhenInUseAuthorization() }
    } else { campus() }
  }

  private func campus() { request(latitude: 29.07, longitude: 119.63, local: false) }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    guard manager === self.manager else { return }
    switch manager.authorizationStatus {
    case .authorizedAlways, .authorizedWhenInUse: manager.requestLocation()
    case .notDetermined: break
    default: campus()
    }
  }
  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    if manager === self.manager { campus() }
  }
  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    guard manager === self.manager else { return }
    guard let point = locations.last, point.horizontalAccuracy >= 0,
          abs(point.timestamp.timeIntervalSinceNow) < 900 else { campus(); return }
    // 天气只需要附近网格，发送前约到 0.1 度，不与学校账号关联。
    request(latitude: (point.coordinate.latitude * 10).rounded() / 10,
            longitude: (point.coordinate.longitude * 10).rounded() / 10, local: true)
  }

  private func request(latitude: Double, longitude: Double, local: Bool) {
    fetch?.cancel()
    if local != self.local { sky = nil }
    fetch = Task { [weak self] in
      guard let url = URL(string: "https://api.open-meteo.com/v1/forecast?latitude=\(latitude)&longitude=\(longitude)&current=weather_code&timeformat=unixtime") else { return }
      let session = URLSession(configuration: .ephemeral)
      defer { session.invalidateAndCancel() }
      guard let (bytes, response) = try? await session.data(for: URLRequest(url: url, timeoutInterval: 10)),
            (response as? HTTPURLResponse)?.statusCode == 200,
            let data = try? JSONDecoder().decode(Value.self, from: bytes),
            let code = Int(data["current"].field("weather_code")),
            let seconds = Double(data["current"].field("time")),
            !Task.isCancelled, let self else { return }
      let date = Date(timeIntervalSince1970: seconds)
      guard (-300...3600).contains(Date().timeIntervalSince(date)) else { return }
      self.local = local
      self.timestamp = date
      self.sky = CampusSky(code: code)
    }
  }
}

struct CampusHeader: View {
  @EnvironmentObject private var session: Session
  @Environment(\.scenePhase) private var phase
  @Environment(\.dynamicTypeSize) private var type
  @AppStorage("localWeather") private var local = false
  @StateObject private var weather = CampusWeather()
  let refresh: Int
  var body: some View {
    TimelineView(.everyMinute) { time in
      let sky = weather.sky
      VStack(alignment: .leading, spacing: 3) {
        Text(CampusTime.format(time.date, "M月d日")).font(.system(size: 29, weight: .light, design: .rounded))
          .accessibilityIdentifier("home.date")
        Text(CampusTime.format(time.date, "EEEE")).font(.headline).foregroundStyle(.secondary)
      }
      .padding(.leading, type.isAccessibilitySize ? 0 : 8)
      .padding(.vertical, 8)
      .frame(maxWidth: .infinity, alignment: .leading)
      .offset(x: -10, y: -10)
      .background(alignment: .topLeading) {
        if let sky {
          ZStack {
            Ellipse().fill(sky.glow.opacity(0.19)).frame(width: 112, height: 76).blur(radius: 20)
            Image(systemName: sky.symbol).symbolRenderingMode(.multicolor)
              .font(.system(size: 71, weight: .medium)).shadow(color: .black.opacity(0.10), radius: 5, y: 3)
              .opacity(type > .large ? 0.16 : 0.50)
          }.offset(x: -0.2, y: -0.2).accessibilityHidden(true)
        }
      }
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("home.header")
      .accessibilityValue(sky.map { (weather.local ? "附近" : "金华校区") + "，" + $0.rawValue } ?? "天气暂不可用")
      .onChange(of: time.date, initial: true) { _, _ in update() }
    }
    .onChange(of: local) { _, _ in update() }
    .onChange(of: phase) { _, _ in update() }
    .onChange(of: refresh) { _, _ in update(force: true) }
  }

  private func update(force: Bool = false) {
    if phase == .active { weather.update(local: local, demo: session.isDemo, force: force) }
  }
}
