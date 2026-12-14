//
//  KeyTypeBadge.swift
//  rootshell
//
//  The key type badge leading SSH key and known host rows.
//

import SwiftUI

struct KeyTypeBadge: View {
    let label: String
    let tint: Color

    /// Fits "ED25519", so a column of badges lines up.
    static let width: CGFloat = 62

    var body: some View {
        let fill = tint.opacity(0.18)
        Text(verbatim: label)
            .font(.caption.bold())
            .themedForeground(tint)
            .lineLimit(1)
            .minimumScaleFactor(0.7)  // "RSA 16384"
            .frame(width: Self.width)
            .padding(.vertical, 4)
            .themedSurface(fill)
            .background(fill)
            .cornerRadius(6)
    }
}

extension SSHKey.KeyType {
    var badgeTint: Color {
        switch self {
        case .rsa: .red
        case .ed25519: .blue
        case .ecdsaP256: .green
        case .ecdsaP384: .orange
        case .ecdsaP521: .purple
        case .yubiKeyPIV: .yellow
        case .yubiKeyFIDO2: .cyan
        case .appleFIDO2, .nativeFIDO2: .teal
        case .applePasskey: .blue
        case .secureEnclaveP256, .secureEnclaveP384, .secureEnclaveMLDSA87P384: .indigo
        case .externalAgent: .mint
        case .mldsa44Ed25519, .mldsa87P384, .mldsa44, .mldsa65, .mldsa87: .pink
        }
    }

    /// The badge type for a server's host key algorithm, nil for ones keys can't be.
    nonisolated init?(hostKeyType: String) {
        let type = hostKeyType.lowercased()
        // ML-DSA first: the composites' names also contain "ed25519" and "p384".
        if type.contains("mldsa44-ed25519") { self = .mldsa44Ed25519 }
        else if type.contains("mldsa87-p384") { self = .mldsa87P384 }
        else if type.contains("mldsa44") { self = .mldsa44 }
        else if type.contains("mldsa65") { self = .mldsa65 }
        else if type.contains("mldsa87") { self = .mldsa87 }
        else if type.contains("ed25519") { self = .ed25519 }
        else if type.contains("nistp256") { self = .ecdsaP256 }
        else if type.contains("nistp384") { self = .ecdsaP384 }
        else if type.contains("nistp521") { self = .ecdsaP521 }
        else if type.contains("rsa") { self = .rsa }
        else { return nil }
    }

    /// Badge text for an algorithm with no badge type: the name without the
    /// "ssh-" prefix or "@vendor" suffix, short enough for the badge.
    nonisolated static func label(forUnknownHostKeyType hostKeyType: String) -> String {
        var name = Substring(hostKeyType)
        if name.lowercased().hasPrefix("ssh-") { name = name.dropFirst(4) }
        if let at = name.firstIndex(of: "@") { name = name[..<at] }
        return String(name.uppercased().prefix(8))
    }
}
