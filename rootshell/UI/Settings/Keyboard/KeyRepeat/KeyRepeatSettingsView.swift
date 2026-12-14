//
//  KeyRepeatSettingsView.swift
//  rootshell
//
//  Settings → Key Repeat: how long a held key waits before it repeats and
//  how fast it repeats, for hardware keys and for on-screen ones, under a
//  desk where the settings can be tried.
//

import SwiftUI

struct KeyRepeatSettingsView: View {
    @Setting(Settings.Keyboard.keyRepeat) private var repeats
    @Setting(Settings.Keyboard.keyRepeatDelay) private var delay
    @Setting(Settings.Keyboard.keyRepeatInterval) private var interval
    @Setting(Settings.Keyboard.touchKeyRepeat) private var touchRepeats
    @Setting(Settings.Keyboard.touchKeyRepeatDelayScale) private var touchDelay
    @Setting(Settings.Keyboard.touchKeyRepeatSpeed) private var touchSpeed
    @State private var bench = KeyRepeatBench()

    /// Milliseconds a key is held before it repeats.
    private static let delays = Array(stride(from: 100, through: 1000, by: 25))
    /// Milliseconds between repeats, slowest first, so the slider runs slow to fast.
    private static let intervals = [500, 333, 250, 200, 150, 125, 100, 90, 80, 70, 60, 50, 45, 40, 35, 30, 25, 20, 15, 12, 10]

    private var timing: KeyRepeatTiming {
        .hardware(enabled: repeats, delayMilliseconds: delay, intervalMilliseconds: interval)
    }

    var body: some View {
        List {
            Section {
                KeyRepeatDeskCard(bench: bench, timing: timing)
                    .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 4, trailing: 12))
                    .themedRow()

                KeyRepeatStopSlider(title: "Delay Until Repeat", icon: "timer", stops: Self.delays, value: $delay,
                                    low: "hare", high: "tortoise") { value in
                    Text("\(value) ms", comment: "Key repeat delay in milliseconds")
                }
                .disabled(!repeats || SettingFileLock.isReadOnly(Settings.Keyboard.keyRepeatDelay.name))
                .settingRow(Settings.Keyboard.keyRepeatDelay)
                .themedRow()

                KeyRepeatStopSlider(title: "Repeat Rate", icon: "repeat", stops: Self.intervals, value: $interval,
                                    low: "tortoise", high: "hare") { value in
                    Text("\(Self.rate(value)) per second", comment: "Key repeat rate: characters per second")
                }
                .disabled(!repeats || SettingFileLock.isReadOnly(Settings.Keyboard.keyRepeatInterval.name))
                .settingRow(Settings.Keyboard.keyRepeatInterval)
                .themedRow()

                SettingToggle(Settings.Keyboard.keyRepeat, title: "Key Repeat", icon: "keyboard")
                    .themedRow()
            } footer: {
                Text("Hold a key on a hardware keyboard, or touch one on the desk, to try the timing. It applies to keys typed into the terminal and to arrow keys moving through lists.")
            }

            #if !targetEnvironment(macCatalyst) && !os(visionOS)
            Section {
                SettingToggle(Settings.Keyboard.touchKeyRepeat, title: "Key Repeat", icon: "hand.tap")
                    .themedRow()

                KeyRepeatScaleSlider(title: "Delay Until Repeat", icon: "timer", value: $touchDelay)
                    .disabled(!touchRepeats || SettingFileLock.isReadOnly(Settings.Keyboard.touchKeyRepeatDelayScale.name))
                    .settingRow(Settings.Keyboard.touchKeyRepeatDelayScale)
                    .themedRow()

                KeyRepeatScaleSlider(title: "Repeat Rate", icon: "repeat", value: $touchSpeed)
                    .disabled(!touchRepeats || SettingFileLock.isReadOnly(Settings.Keyboard.touchKeyRepeatSpeed.name))
                    .settingRow(Settings.Keyboard.touchKeyRepeatSpeed)
                    .themedRow()
            } header: {
                Text("On-Screen Keys")
            } footer: {
                Text("Toolbar keys, the arrow pad, and the Terminal Keyboard's delete and navigation keys each keep their own timing. These scale all of them together.")
            }
            #endif
        }
        .themedList()
        .navigationTitle("Key Repeat")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Repeats per second for an interval, without a trailing ".0".
    private static func rate(_ milliseconds: Int) -> String {
        let rate = 1000 / Double(milliseconds)
        return rate.formatted(.number.precision(.fractionLength(rate < 9.95 ? 0...1 : 0...0)))
    }
}

/// A slider over a fixed list of values, so every position is a round number.
private struct KeyRepeatStopSlider<Label: View>: View {
    let title: LocalizedStringKey
    let icon: String
    let stops: [Int]
    @Binding var value: Int
    let low: String
    let high: String
    @ViewBuilder let label: (Int) -> Label

    /// The stop nearest the stored value, which a config file may have set between stops.
    private var position: Binding<Double> {
        Binding(
            get: { Double(stops.indices.min { abs(stops[$0] - value) < abs(stops[$1] - value) } ?? 0) },
            set: { value = stops[min(max(Int($0.rounded()), 0), stops.count - 1)] }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                SettingsIcon(systemName: icon)
                Text(title)
                Spacer()
                label(value)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            Slider(value: position, in: 0...Double(stops.count - 1), step: 1) {
                Text(title)
            } minimumValueLabel: {
                Image(systemName: low).foregroundStyle(.secondary).imageScale(.small)
            } maximumValueLabel: {
                Image(systemName: high).foregroundStyle(.secondary).imageScale(.small)
            }
            .sensoryFeedback(.selection, trigger: value)
        }
    }
}

/// A slider for the on-screen multipliers, in quarter steps like Cursor Speed.
private struct KeyRepeatScaleSlider: View {
    let title: LocalizedStringKey
    let icon: String
    @Binding var value: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                SettingsIcon(systemName: icon)
                Text(title)
                Spacer()
                Text(value.formatted(.number.precision(.fractionLength(0...2))) + "×")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Slider(value: $value, in: 0.5...3, step: 0.25) {
                Text(title)
            }
        }
    }
}
