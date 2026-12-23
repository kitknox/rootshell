// DimFlashingLights.swift
// rootshell

import MediaAccessibility
import SwiftUI

public extension View {
    /// Keeps `isOn` matching the system's Dim Flashing Lights setting, for effects with lightning.
    func followsDimFlashingLights(_ isOn: Binding<Bool>) -> some View {
        task {
            isOn.wrappedValue = MADimFlashingLightsEnabled()
            let name = Notification.Name(kMADimFlashingLightsChangedNotification as String)
            for await _ in NotificationCenter.default.notifications(named: name) {
                isOn.wrappedValue = MADimFlashingLightsEnabled()
            }
        }
    }
}
