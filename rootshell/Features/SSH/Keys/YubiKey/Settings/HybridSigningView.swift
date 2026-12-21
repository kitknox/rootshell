import SwiftUI

extension YubiKeyAlgorithm.SigningRoles {
    var spokenDescription: String {
        String(localized: "The YubiKey signs with \(hardware) in hardware. rootshell signs with \(software) in software.")
    }
}

/// Lay out both signers together so they switch to stacked labels at the same width.
struct HybridSigningView: View {
    let roles: YubiKeyAlgorithm.SigningRoles?
    let detailed: Bool
    private let hardware: String

    init(roles: YubiKeyAlgorithm.SigningRoles, detailed: Bool = false) {
        self.roles = roles
        self.detailed = detailed
        self.hardware = roles.hardware
    }

    init(hardwareOnly: String) {
        roles = nil
        detailed = false
        hardware = hardwareOnly
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                signers(stacked: false)
                signers(stacked: true)
            }
            .font(detailed ? .subheadline : .footnote)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(roles?.spokenDescription ?? String(localized: "YubiKey hardware only, \(hardware)"))

            if detailed, let roles {
                Text("Both signatures are required. The \(roles.hardware) private key stays on your YubiKey. rootshell decrypts the PIN-protected \(roles.software) seed in memory to sign on this device.")
                    .font(.footnote)
                    .themedDetail()
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func signers(stacked: Bool) -> some View {
        VStack(alignment: .leading, spacing: stacked || detailed ? 9 : 5) {
            signer(roles == nil ? "YubiKey hardware only" : "YubiKey hardware",
                   icon: "key.viewfinder", algorithm: hardware, stacked: stacked)
            if let roles {
                signer("rootshell software", icon: "terminal", algorithm: roles.software, stacked: stacked)
            }
        }
    }

    private func signer(_ title: LocalizedStringKey, icon: String, algorithm: String, stacked: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon)
                .frame(width: 18)
                .foregroundStyle(.tint)
            if stacked {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    Text(algorithm).fontWeight(.semibold)
                }
            } else {
                Text(title).foregroundStyle(.primary).fixedSize()
                Spacer(minLength: 0)
                Text(algorithm).fontWeight(.semibold).fixedSize()
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
