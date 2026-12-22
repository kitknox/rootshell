//
//  KeyTypeBadge.swift
//  rootshell
//
//  The key type badge leading SSH key and known host rows, and the status
//  chips and action buttons shown with them.
//

import SwiftUI

/// Names a key's algorithm. A hybrid stacks one tier per half, post-quantum
/// first, so rows never need to spell the algorithms out again.
struct KeyTypeBadge: View {
    struct Part: Equatable {
        let label: String
        let tint: Color
    }

    let parts: [Part]

    init(parts: [Part]) { self.parts = parts }
    init(label: String, tint: Color) { self.init(parts: [Part(label: label, tint: tint)]) }
    init(key: SSHKey) { self.init(parts: key.badgeParts) }

    /// Fits "ED25519", so a column of badges lines up.
    static let width: CGFloat = 62

    var body: some View {
        let stacked = parts.count > 1
        VStack(spacing: 1) {
            ForEach(parts, id: \.label) { part in
                let fill = part.tint.opacity(0.18)
                Text(verbatim: part.label)
                    .font((stacked ? Font.caption2 : .caption).bold())
                    .themedForeground(part.tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)  // "RSA 16384"
                    .padding(.horizontal, 4)
                    .frame(width: Self.width)
                    .padding(.vertical, stacked ? 3 : 4)
                    .themedSurface(fill)
                    .background(fill)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        // The column is fixed, so stop growing before the names truncate.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: parts.map(\.label).joined(separator: " + ")))
    }
}

/// Marks where a hardware key lives, beside its name. The badge only says
/// the algorithm.
struct KeyLocationMark: View {
    let key: SSHKey

    var body: some View {
        if key.yubiKeyInfo != nil {
            Image(systemName: "key.viewfinder")
                .keyStatusBadge(.orange)
                .accessibilityLabel("YubiKey")
        } else if key.secureEnclaveInfo != nil || key.keyType.isSecureEnclave {
            Image(systemName: "lock.shield.fill")
                .keyStatusBadge(.indigo)
                .accessibilityLabel("Secure Enclave")
        }
    }
}

extension View {
    func keyStatusBadge(_ tint: Color) -> some View {
        let fill = tint.opacity(0.2)
        return self
            .font(.caption2)
            .themedForeground(tint)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .themedSurface(fill)
            .background(fill)
            .cornerRadius(4)
    }
}

/// A capsule for one fact about a key: where it lives, its slot, its state.
struct KeyStatusChip: View {
    let title: String
    let systemImage: String
    var tint: Color = .secondary

    var body: some View {
        let fill = tint.opacity(0.15)
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .imageScale(.small)
            Text(title)
        }
        .font(.caption.weight(.medium))
        .themedForeground(tint)
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .themedSurface(fill)
        .background(fill, in: Capsule())
    }
}

extension KeyStatusChip {
    static func slot(_ slot: PIVSlot) -> Self {
        .init(title: String(localized: "Slot \(slot.shortName)"), systemImage: "rectangle.stack")
    }

    static func serial(_ serial: UInt32) -> Self {
        .init(title: String(localized: "Serial \(String(serial))", comment: "YubiKey chip: serial number"), systemImage: "number")
    }
}

struct KeyActionButtonStyle: ButtonStyle {
    let tint: Color
    var minHeight: CGFloat = 50
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let fill = tint.opacity(configuration.isPressed ? 0.26 : 0.14)
        return configuration.label
            .font(.caption.weight(.medium))
            .themedForeground(tint)
            .frame(maxWidth: .infinity, minHeight: minHeight)
            .padding(.vertical, 4)
            .themedSurface(fill)
            .background(fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

extension YubiKeyAlgorithm {
    /// The software key type sharing this algorithm, for its badge name and color.
    private var badgeKeyType: SSHKey.KeyType {
        switch self {
        case .rsa2048, .rsa4096: .rsa
        case .ecdsaP256: .ecdsaP256
        case .ecdsaP384: .ecdsaP384
        case .ed25519: .ed25519
        case .hybrid87: .mldsa87P384
        case .hybrid44, .nativeHybrid44: .mldsa44Ed25519
        case .mldsa44: .mldsa44
        case .mldsa65: .mldsa65
        case .mldsa87: .mldsa87
        }
    }

    var badgeParts: [KeyTypeBadge.Part] {
        switch self {
        case .rsa2048: [.init(label: "RSA 2048", tint: badgeKeyType.badgeTint)]
        case .rsa4096: [.init(label: "RSA 4096", tint: badgeKeyType.badgeTint)]
        default: badgeKeyType.badgeParts
        }
    }
}

extension SSHKey {
    /// The key's own algorithm wherever it is known, so a hardware key reads
    /// like the same key in software.
    var badgeParts: [KeyTypeBadge.Part] {
        if let algorithm = yubiKeyInfo?.algorithm { return algorithm.badgeParts }
        if keyType == .rsa, let bits = keySizeBits {
            return [.init(label: "RSA \(bits)", tint: keyType.badgeTint)]
        }
        return keyType.badgeParts
    }

    /// The badge and location as text, for pickers and logs.
    var badgeLabel: String {
        let algorithm = badgeParts.map(\.label).joined(separator: " + ")
        if yubiKeyInfo != nil { return "YubiKey \(algorithm)" }
        return keyType.isSecureEnclave ? "SE \(algorithm)" : algorithm
    }

    /// Name for rows with a badge. Keys made as a set carry the algorithm in
    /// their name, which the badge already says.
    var badgedName: String {
        guard let algorithm = yubiKeyInfo?.algorithm else { return name }
        let suffix = " — \(algorithm.displayName)"
        guard name.hasSuffix(suffix), name.count > suffix.count else { return name }
        return String(name.dropLast(suffix.count))
    }
}

extension SSHKey.KeyType {
    var isSecureEnclave: Bool {
        switch self {
        case .secureEnclaveP256, .secureEnclaveP384, .secureEnclaveMLDSA87P384: true
        default: false
        }
    }

    var badgeParts: [KeyTypeBadge.Part] {
        switch self {
        case .mldsa44Ed25519: SSHKey.KeyType.mldsa44.badgeParts + SSHKey.KeyType.ed25519.badgeParts
        case .mldsa87P384: SSHKey.KeyType.mldsa87.badgeParts + SSHKey.KeyType.ecdsaP384.badgeParts
        case .secureEnclaveP256: SSHKey.KeyType.ecdsaP256.badgeParts
        case .secureEnclaveP384: SSHKey.KeyType.ecdsaP384.badgeParts
        case .secureEnclaveMLDSA87P384: SSHKey.KeyType.mldsa87P384.badgeParts
        default: [.init(label: shortName, tint: badgeTint)]
        }
    }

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
