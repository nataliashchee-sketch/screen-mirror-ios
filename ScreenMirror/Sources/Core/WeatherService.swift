import CoreLocation
import Foundation

/// Current weather from Open-Meteo (free, no key). Location is used once and never stored.
@MainActor
final class WeatherService: NSObject, CLLocationManagerDelegate {
    struct Weather: Equatable {
        var temperature: Double
        var code: Int

        var symbol: String {
            switch code {
            case 0: return "sun.max.fill"
            case 1, 2: return "cloud.sun.fill"
            case 3: return "cloud.fill"
            case 45, 48: return "cloud.fog.fill"
            case 51...57: return "cloud.drizzle.fill"
            case 61...67, 80...82: return "cloud.rain.fill"
            case 71...77, 85, 86: return "cloud.snow.fill"
            case 95...99: return "cloud.bolt.rain.fill"
            default: return "thermometer.medium"
            }
        }

        func text(celsius: Bool) -> String {
            let value = celsius ? temperature : temperature * 9 / 5 + 32
            return "\(Int(value.rounded()))°"
        }
    }

    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocation?, Never>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    func current() async -> Weather? {
        guard let location = await requestLocation() else { return nil }
        let lat = String(format: "%.2f", location.coordinate.latitude)
        let lon = String(format: "%.2f", location.coordinate.longitude)
        guard let url = URL(string: "https://api.open-meteo.com/v1/forecast?latitude=\(lat)&longitude=\(lon)&current=temperature_2m,weather_code"),
              let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
        return WeatherService.parse(data)
    }

    nonisolated static func parse(_ data: Data) -> Weather? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let current = json["current"] as? [String: Any],
              let temperature = (current["temperature_2m"] as? NSNumber)?.doubleValue,
              let code = (current["weather_code"] as? NSNumber)?.intValue else { return nil }
        return Weather(temperature: temperature, code: code)
    }

    private func requestLocation() async -> CLLocation? {
        switch manager.authorizationStatus {
        case .denied, .restricted: return nil
        case .notDetermined: manager.requestWhenInUseAuthorization()
        default: break
        }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            manager.requestLocation()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            self.continuation?.resume(returning: locations.last)
            self.continuation = nil
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            self.continuation?.resume(returning: nil)
            self.continuation = nil
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            if manager.authorizationStatus == .denied {
                self.continuation?.resume(returning: nil)
                self.continuation = nil
            }
        }
    }
}
