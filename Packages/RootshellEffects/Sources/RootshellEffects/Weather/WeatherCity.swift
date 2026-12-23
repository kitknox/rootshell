// WeatherCity.swift
// rootshell

import Foundation

/// A city whose sky an effect shows in place of the device's.
public nonisolated struct WeatherCity: Codable, Hashable, Sendable {
    public var name: String
    public var latitude: Double
    public var longitude: Double

    public init(name: String, latitude: Double, longitude: Double) {
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
    }

    /// Nil when the position isn't on the map.
    public var sanitized: Self? {
        guard latitude.isFinite, longitude.isFinite, abs(latitude) <= 90, abs(longitude) <= 180 else { return nil }
        return Self(name: String(name.prefix(120)), latitude: latitude, longitude: longitude)
    }

    /// The keys an effect saves among its other settings.
    public var configuration: [String: Any] {
        ["cityName": name, "cityLatitude": latitude, "cityLongitude": longitude]
    }

    public init?(configuration: [String: Any]) {
        guard let name = configuration["cityName"] as? String,
              let latitude = configuration["cityLatitude"] as? NSNumber,
              let longitude = configuration["cityLongitude"] as? NSNumber,
              let city = Self(name: name, latitude: latitude.doubleValue, longitude: longitude.doubleValue).sanitized else { return nil }
        self = city
    }
}
