//
//  AgeSignalRequester.swift
//  rootshell
//
//  Laws such as California's Digital Age Assurance Act (Civil Code 1798.501)
//  make every App Store app request the system's age range signal, and bar
//  requesting it where no law requires it. No feature depends on age, so the
//  answer is discarded: never store, log or send it.
//

#if canImport(DeclaredAgeRange) && APPSTORE && !CHINA_BUILD
import DeclaredAgeRange
import UIKit
import os

@MainActor
enum AgeSignalRequester {
    private static let logger = Logger(subsystem: "com.rootshell", category: "AgeSignal")

    /// Runs every launch. The system remembers the person's answer, so this does
    /// not prompt each time, and a new Apple Account is still asked.
    static func requestIfRequired() async {
        guard #available(iOS 26.4, macCatalyst 26.4, *) else { return }
        do {
            let service = AgeRangeService.shared
            guard try await service.requiredRegulatoryFeatures.contains(.declaredAgeRangeRequired),
                  let presenter = await activePresenter() else { return }
            _ = try await service.requestAgeRange(ageGates: 13, 16, 18, in: presenter)
        } catch {
            logger.error("Age signal request failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The system may need to show its sheet, so wait for an active key window.
    /// A scene can activate before its key window is set, so observe both.
    private static func activePresenter() async -> UIViewController? {
        let (events, continuation) = AsyncStream.makeStream(of: Void.self)
        let observers = [UIScene.didActivateNotification, UIWindow.didBecomeKeyNotification].map {
            NotificationCenter.default.addObserver(forName: $0, object: nil, queue: .main) { _ in
                continuation.yield()
            }
        }
        defer { observers.forEach(NotificationCenter.default.removeObserver) }

        continuation.yield()
        for await _ in events {
            if let presenter = currentPresenter { return presenter }
        }
        return nil
    }

    private static var currentPresenter: UIViewController? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive && $0.keyWindow != nil }?
            .keyWindow?.rootViewController?.topmostPresented
    }
}
#endif
