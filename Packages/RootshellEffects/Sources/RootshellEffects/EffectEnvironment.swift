import SwiftUI

private struct TerminalEffectBottomInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

private struct TerminalEffectRetainsStateKey: EnvironmentKey {
    static let defaultValue = false
}

public extension EnvironmentValues {
    /// Keyboard effects keep their presentation while UIKit reparents the input
    /// hierarchy. Reappearance should resume an existing animation, not respawn it.
    ///
    /// The keyboard also removes its effect when the app resigns. Don't check the
    /// scene there: UIKit's keyboard scene can report background while it is on
    /// screen, and posts nothing when that changes.
    var terminalEffectRetainsState: Bool {
        get { self[TerminalEffectRetainsStateKey.self] }
        set { self[TerminalEffectRetainsStateKey.self] = newValue }
    }

    /// Points at the bottom of the effect covered by the docked keyboard and
    /// toolbar. Scenes fit above it but keep drawing beneath, so no gap opens.
    var terminalEffectBottomInset: CGFloat {
        get { self[TerminalEffectBottomInsetKey.self] }
        set { self[TerminalEffectBottomInsetKey.self] = newValue }
    }
}

/// The share of a Metal effect's height its scene fills, eased so the scene
/// follows the keyboard instead of jumping.
public nonisolated struct EffectSceneFraction {
    public init() {}

    public static let duration: CFTimeInterval = 0.25
    private var from = 1.0
    public private(set) var target = 1.0
    private var start = -CFTimeInterval.infinity
    private var hasTarget = false

    public static func visible(height: CGFloat, bottomInset: CGFloat) -> Double {
        guard height > 0, bottomInset.isFinite else { return 1 }
        return min(max(Double((height - bottomInset) / height), 0.2), 1)
    }

    public mutating func retarget(_ fraction: Double, at now: CFTimeInterval, animated: Bool) {
        if hasTarget && abs(fraction - target) <= 0.001 {
            // A paused or motion-reduced scene must not keep a part-way frame.
            if !animated { from = target }
            return
        }
        from = hasTarget && animated ? value(at: now) : fraction
        target = fraction
        start = now
        hasTarget = true
    }

    public func value(at now: CFTimeInterval) -> Double {
        let t = min(max((now - start) / Self.duration, 0), 1)
        return from + (target - from) * (1 - pow(1 - t, 3))
    }

    public func isAnimating(at now: CFTimeInterval) -> Bool { from != target && now - start < Self.duration }
}

/// The app reads Ghostty surfaces. Simulations only consume canvas geometry.
@MainActor
public protocol EffectTextTracking: AnyObject {
    var field: TextAvoidanceField { get }
    var canvasFrameInGlobal: CGRect { get set }
    func tick(now: TimeInterval)
    func scanForSpawn(now: TimeInterval)
}

/// Read observable host state during view evaluation so changes invalidate views.
@MainActor
public enum EffectEnvironment {
    private(set) static var intervalScale: () -> Double = { 1 }
    private(set) static var makeTextTracker: () -> (any EffectTextTracking)? = { nil }
    private(set) static var isScrolling: () -> Bool = { false }
    /// Weather in a city, or at the device for nil, when the host has any.
    private(set) static var solarWeather: (WeatherCity?) -> SolarWeatherSource? = { _ in nil }
    /// Keeps that weather current until the calling task is cancelled.
    private(set) static var followSolarWeather: (WeatherCity?) async -> Void = { _ in }

    public static func configure(
        intervalScale: @escaping () -> Double,
        isScrolling: @escaping () -> Bool,
        makeTextTracker: @escaping () -> any EffectTextTracking
    ) {
        self.intervalScale = intervalScale
        self.isScrolling = isScrolling
        self.makeTextTracker = makeTextTracker
    }

    /// Hosts without a weather source leave this out; Solar then makes up its own skies.
    public static func configureSolarWeather(source: @escaping (WeatherCity?) -> SolarWeatherSource?,
                                             follow: @escaping (WeatherCity?) async -> Void) {
        solarWeather = source
        followSolarWeather = follow
    }

    public static let scrollActivityChanged = Notification.Name("TerminalScrollActivityDidChange")
}
