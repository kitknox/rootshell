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
    #if targetEnvironment(macCatalyst)
    @Environment(\.scenePhase) private var scenePhase
    @State private var systemTiming = KeyRepeatTiming.macSystem
    @Setting(Settings.Keyboard.useSystemKeyRepeat) private var system
    private enum Mode { case system, custom, off }
    private var mode: Binding<Mode> {
        Binding(get: { repeats ? (system ? .system : .custom) : .off }, set: { value in
            if value != .off { system = value == .system }
            repeats = value != .off
        })
    }
    #endif
    @Setting(Settings.Keyboard.keyRepeatDelay) private var delay
    @Setting(Settings.Keyboard.keyRepeatInterval) private var interval
    @Setting(Settings.Keyboard.touchKeyRepeat) private var touchRepeats
    @Setting(Settings.Keyboard.touchKeyRepeatDelayScale) private var touchDelay
    @Setting(Settings.Keyboard.touchKeyRepeatSpeed) private var touchSpeed
    @State private var bench = KeyRepeatBench()

    /// Milliseconds a key is held before it repeats.
    private static let delays = Array(stride(from: 100, through: 1000, by: 25))
        + Array(stride(from: 1100, through: 2000, by: 100))
    /// Milliseconds between repeats, slowest first, so the slider runs slow to fast.
    private static let intervals = [2000, 1500, 1250, 1000, 750, 600, 500, 333, 250, 200, 150, 125, 100, 90, 80, 70, 60, 50, 45, 40, 35, 30, 25, 20, 15, 12, 10]

    private var timing: KeyRepeatTiming {
        #if targetEnvironment(macCatalyst)
        if repeats && system { return systemTiming ?? .defaultHardware }
        #endif
        return .hardware(enabled: repeats, delayMilliseconds: delay, intervalMilliseconds: interval)
    }

    private var systemLabel: LocalizedStringKey? {
        #if targetEnvironment(macCatalyst)
        if repeats && system {
            guard let systemTiming else { return "Unavailable" }
            if !systemTiming.isEnabled { return "Off" }
        }
        #endif
        return nil
    }

    private var displayedRate: Double? {
        #if targetEnvironment(macCatalyst)
        if repeats && system { return systemTiming?.rate }
        #endif
        return nil
    }

    private var slidersEnabled: Bool {
        #if targetEnvironment(macCatalyst)
        repeats && (!system || !SettingFileLock.isReadOnly(Settings.Keyboard.useSystemKeyRepeat.name))
        #else
        repeats
        #endif
    }

    // Keep the Mac's exact millisecond positions available after switching
    // to Custom, including values between the standard stops.
    private func stops(_ values: [Int], component: KeyPath<KeyRepeatTiming, TimeInterval>) -> [Int] {
        #if targetEnvironment(macCatalyst)
        if let systemTiming, systemTiming.isEnabled {
            let ms = Int((systemTiming[keyPath: component] * 1000).rounded())
            if let first = values.first, let last = values.last,
               ms > min(first, last), ms < max(first, last), !values.contains(ms) {
                return (values + [ms]).sorted(by: first < last ? (<) : (>))
            }
        }
        #endif
        return values
    }

    /// Moving either slider in System mode starts with both current Mac
    /// values so the untouched slider stays put. Never write to macOS.
    private func slider(_ value: Binding<Int>, component: KeyPath<KeyRepeatTiming, TimeInterval>) -> Binding<Int> {
        #if targetEnvironment(macCatalyst)
        return Binding(get: {
            if repeats && system { return Int((timing[keyPath: component] * 1000).rounded()) }
            return value.wrappedValue
        }, set: { newValue in
            guard slidersEnabled else { return }
            if system {
                let current = timing
                if component == \.delay, !SettingFileLock.isReadOnly(Settings.Keyboard.keyRepeatInterval.name) {
                    interval = min(2000, max(10, Int((current.interval * 1000).rounded())))
                } else if component == \.interval, !SettingFileLock.isReadOnly(Settings.Keyboard.keyRepeatDelay.name) {
                    delay = min(2000, max(100, Int((current.delay * 1000).rounded())))
                }
                system = false
            }
            value.wrappedValue = newValue
        })
        #else
        return value
        #endif
    }

    private var resets: [() -> Void] {
        var actions: [() -> Void] = []
        func include<V: SettingValue>(_ setting: Setting<V>, _ key: SettingKey<V>) {
            guard setting.isUserSet, !SettingFileLock.isReadOnly(key.name) else { return }
            actions.append { setting.reset() }
        }
        include(_repeats, Settings.Keyboard.keyRepeat)
        include(_delay, Settings.Keyboard.keyRepeatDelay)
        include(_interval, Settings.Keyboard.keyRepeatInterval)
        #if targetEnvironment(macCatalyst)
        include(_system, Settings.Keyboard.useSystemKeyRepeat)
        #elseif !os(visionOS)
        include(_touchRepeats, Settings.Keyboard.touchKeyRepeat)
        include(_touchDelay, Settings.Keyboard.touchKeyRepeatDelayScale)
        include(_touchSpeed, Settings.Keyboard.touchKeyRepeatSpeed)
        #endif
        return actions
    }

    var body: some View {
        List {
            Section {
                KeyRepeatDeskCard(bench: bench, timing: timing)
                    .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 4, trailing: 12))
                    .themedRow()

                #if targetEnvironment(macCatalyst)
                Picker("Key Repeat", selection: mode) {
                    Text("System").tag(Mode.system)
                    Text("Custom").tag(Mode.custom)
                    Text("Off").tag(Mode.off)
                }
                .disabled(SettingFileLock.isReadOnly(Settings.Keyboard.keyRepeat.name)
                          || SettingFileLock.isReadOnly(Settings.Keyboard.useSystemKeyRepeat.name))
                .settingRow(SettingFileLock.isReadOnly(Settings.Keyboard.useSystemKeyRepeat.name)
                            ? Settings.Keyboard.useSystemKeyRepeat : Settings.Keyboard.keyRepeat)
                .themedRow()
                #endif

                KeyRepeatStopSlider(title: "Delay Until Repeat", icon: "timer", stops: stops(Self.delays, component: \.delay),
                                    value: slider($delay, component: \.delay),
                                    low: "hare", high: "tortoise") { value in
                    if let systemLabel {
                        Text(systemLabel)
                    } else {
                        Text("\(value) ms", comment: "Key repeat delay in milliseconds")
                    }
                }
                .disabled(!slidersEnabled || SettingFileLock.isReadOnly(Settings.Keyboard.keyRepeatDelay.name))
                .settingRow(Settings.Keyboard.keyRepeatDelay)
                .themedRow()

                KeyRepeatStopSlider(title: "Repeat Rate", icon: "repeat", stops: stops(Self.intervals, component: \.interval),
                                    value: slider($interval, component: \.interval),
                                    low: "tortoise", high: "hare") { value in
                    if let systemLabel {
                        Text(systemLabel)
                    } else {
                        Text("\(Self.rate(displayedRate ?? (1000 / Double(value)))) per second", comment: "Key repeat rate: characters per second")
                    }
                }
                .disabled(!slidersEnabled || SettingFileLock.isReadOnly(Settings.Keyboard.keyRepeatInterval.name))
                .settingRow(Settings.Keyboard.keyRepeatInterval)
                .themedRow()

                #if !targetEnvironment(macCatalyst)
                SettingToggle(Settings.Keyboard.keyRepeat, title: "Key Repeat", icon: "keyboard")
                    .themedRow()
                #endif
            } header: {
                Text("Hardware Keyboard")
            } footer: {
                #if targetEnvironment(macCatalyst)
                Text("System follows your Mac’s keyboard settings. Moving either slider switches to Custom for rootshell only.")
                #else
                Text("Hold a key on a hardware keyboard, or touch one on the desk, to try the timing. It applies to keys typed into the terminal and to arrow keys moving through lists.")
                #endif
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
                Text("Terminal Keyboard and Toolbar")
            } footer: {
                Text("Applies to the toolbar, arrow pad, and Terminal Keyboard’s Delete and navigation keys. Each uses its usual timing at 1×. Higher values mean a longer delay or a faster repeat rate. The system keyboard is unaffected.")
            }
            #endif

            Section {
                Button {
                    for reset in resets { reset() }
                } label: {
                    Label("Reset to Defaults", systemImage: "arrow.counterclockwise")
                }
                .disabled(resets.isEmpty)
                .themedRow()
            }
        }
        .themedList()
        #if targetEnvironment(macCatalyst)
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { systemTiming = .macSystem }
        }
        #endif
        .navigationTitle("Key Repeat")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Repeats per second without a trailing ".0".
    private static func rate(_ rate: Double) -> String {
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
