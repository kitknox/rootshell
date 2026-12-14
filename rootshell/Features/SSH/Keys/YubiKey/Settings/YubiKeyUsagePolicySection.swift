//
//  YubiKeyUsagePolicySection.swift
//  rootshell
//
//  PIN and touch policy pickers for generating or importing a PIV key
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI

/// PIN and touch policies are written with the key and can't be changed later,
/// so both the generate and import sheets offer them.
struct YubiKeyUsagePolicySection: View {
    let slot: PIVSlot
    @Binding var pinPolicy: YubiKeyPINPolicy
    @Binding var touchPolicy: YubiKeyTouchPolicy
    var connectionManager = YubiKeyConnectionManager.shared

    /// FIPS keys from 5.7.1 refuse "never" and default 9e to once.
    private var onFIPSKey: Bool {
        connectionManager.lastReadDevice?.requiresPIVPIN == true
    }

    /// Fingerprint policies stay hidden unless the last key read was a Bio;
    /// "never" is hidden on a FIPS key that refuses it.
    private var pinChoices: [YubiKeyPINPolicy] {
        let isBio = connectionManager.lastReadDevice?.formFactor.isBio == true
        return YubiKeyPINPolicy.allCases.filter {
            (!$0.isBiometric || isBio) && !($0 == .never && onFIPSKey)
        }
    }

    var body: some View {
        Section {
            Picker("PIN", selection: $pinPolicy) {
                ForEach(pinChoices, id: \.self) { policy in
                    Text(label(for: policy)).tag(policy)
                }
            }
            .themedRow()

            Picker("Touch", selection: $touchPolicy) {
                ForEach(YubiKeyTouchPolicy.allCases, id: \.self) { policy in
                    Text(label(for: policy)).tag(policy)
                }
            }
            .themedRow()
        } header: {
            Text("Usage Policy")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("PIN and touch policies are set when the key is written to the YubiKey and can't be changed afterwards without replacing the key.")
                switch pinPolicy.resolved(for: slot, onFIPSKey: onFIPSKey) {
                case .never:
                    Text("Anyone holding this YubiKey can use the key without its PIN.")
                        .themedForeground(.orange)
                case .always, .matchAlways:
                    Text("The YubiKey checks the PIN before every signature. The PIN you enter is reused for the rest of the session.")
                case .matchOnce, .once, .slotDefault:
                    EmptyView()
                }
                switch touchPolicy.resolved {
                case .always:
                    Text("Touch the YubiKey for every signature, including each one a connection makes.")
                case .cached:
                    Text("One touch covers signatures for the next 15 seconds.")
                case .never, .slotDefault:
                    EmptyView()
                }
            }
        }
        .onChange(of: connectionManager.lastReadDevice) { _, _ in
            if !pinChoices.contains(pinPolicy) { pinPolicy = .slotDefault }
        }
    }

    /// The default choice names what it means for the selected slot.
    private func label(for policy: YubiKeyPINPolicy) -> String {
        guard policy == .slotDefault else { return policy.displayName }
        return String(localized: "Slot Default (\(slot.defaultPINPolicy(onFIPSKey: onFIPSKey).displayName))", comment: "YubiKey PIN policy: the slot's default, naming what it resolves to")
    }

    private func label(for policy: YubiKeyTouchPolicy) -> String {
        guard policy == .slotDefault else { return policy.displayName }
        return String(localized: "Slot Default (\(YubiKeyTouchPolicy.never.displayName))", comment: "YubiKey touch policy: the slot's default, naming what it resolves to")
    }
}
