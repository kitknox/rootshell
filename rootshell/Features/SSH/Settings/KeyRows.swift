//
//  KeyRows.swift
//  rootshell
//
//  Rows and headers shared by the SSH, YubiKey and GPG key screens, so a key
//  looks the same wherever it is listed.
//

import SwiftUI
import enum YubiKit.FormFactor

/// Badge, name and details of a key.
struct KeyLabel<Name: View, Detail: View>: View {
    let badge: [KeyTypeBadge.Part]
    @ViewBuilder let name: Name
    @ViewBuilder let detail: Detail

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            KeyTypeBadge(parts: badge)

            VStack(alignment: .leading, spacing: 7) {
                name
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
                    // Otherwise the separator follows the centered badge text.
                    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                detail
            }
        }
        .padding(.vertical, 4)
    }
}

/// An SSH key with its fingerprint, for lists that pick or order keys.
struct SSHKeyLabel: View {
    let key: SSHKey

    var body: some View {
        KeyLabel(badge: key.badgeParts) {
            HStack(spacing: 6) {
                Text(key.badgedName)
                KeyLocationMark(key: key)
            }
        } detail: {
            Text(key.formattedFingerprint)
                .font(.caption)
                .themedDetail()
                .lineLimit(1)
        }
    }
}

/// Which YubiKey: its kind, drawn and named, over its serial number.
struct YubiKeyLabel: View {
    let name: String
    let formFactor: FormFactor
    let serial: UInt32

    init(name: String? = nil, formFactor: FormFactor, serial: UInt32) {
        self.name = name ?? formFactor.displayName
        self.formFactor = formFactor
        self.serial = serial
    }

    var body: some View {
        HStack(spacing: 12) {
            SecurityKeyModelView(shape: formFactor.keyShape, scale: 12)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                Text(verbatim: String(serial))
                    .font(.subheadline)
                    .themedDetail()
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct KeyChips: View {
    let chips: [KeyStatusChip]

    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(chips, id: \.title) { $0 }
        }
    }
}

/// A key to include or leave out, for the agent forwarding pickers.
struct KeySelectionRow: View {
    private let id: UUID
    private let name: String
    private let badge: [KeyTypeBadge.Part]
    private let sshKey: SSHKey?
    private let gpgKeyID: String?
    @Binding private var selection: Set<UUID>
    private let accent: Color

    init(key: SSHKey, selection: Binding<Set<UUID>>, accent: Color = .accentColor) {
        id = key.id
        name = key.badgedName
        badge = key.badgeParts
        sshKey = key
        gpgKeyID = nil
        _selection = selection
        self.accent = accent
    }

    init(gpgKey key: GPGKey, selection: Binding<Set<UUID>>, accent: Color = .accentColor) {
        id = key.id
        name = key.name
        badge = key.badgeParts
        sshKey = nil
        gpgKeyID = key.shortPrimaryFingerprint
        _selection = selection
        self.accent = accent
    }

    var body: some View {
        let isSelected = selection.contains(id)
        Button {
            if isSelected { selection.remove(id) } else { selection.insert(id) }
        } label: {
            HStack {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundColor(isSelected ? accent : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(name)
                        if let sshKey {
                            KeyLocationMark(key: sshKey)
                        } else {
                            Text(verbatim: "GPG").bold().keyStatusBadge(.purple)
                        }
                    }
                    if let gpgKeyID {
                        Text(gpgKeyID)
                            .font(.caption.monospaced())
                            .themedDetail()
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer()
                KeyTypeBadge(parts: badge)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Top of a key's detail screen: badge, name with rename, summary and chips.
struct KeyDetailHeader: View {
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    let badge: [KeyTypeBadge.Part]
    let name: String
    let summary: String
    let chips: [KeyStatusChip]
    let onRename: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            KeyTypeBadge(parts: badge)

            VStack(alignment: .leading, spacing: 2) {
                Button(action: onRename) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(name)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                        Image(systemName: "pencil")
                            .font(.subheadline)
                            .themedForeground(sheetThemeColors?.accentColor ?? .accentColor)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityHint(String(localized: "Renames the key", comment: "SSH key header: rename hint"))

                Text(summary)
                    .font(.subheadline)
                    .themedForeground(.secondary)
            }
        }

        KeyChips(chips: chips)
    }
}

// MARK: - GPG

extension GPGSubkeyInfo {
    /// Same names and colors as the SSH key with this algorithm.
    var badge: KeyTypeBadge.Part {
        switch algorithm {
        case .rsa:
            var label = SSHKey.KeyType.rsa.shortName
            if case .rsa(let n, _) = publicMaterial, let bits = SSHKey.modulusBits(n) { label += " \(bits)" }
            return .init(label: label, tint: SSHKey.KeyType.rsa.badgeTint)
        case .ecdsaP256, .ecdhP256:
            return .init(label: SSHKey.KeyType.ecdsaP256.shortName, tint: SSHKey.KeyType.ecdsaP256.badgeTint)
        case .eddsaEd25519, .ed25519Native:
            return .init(label: SSHKey.KeyType.ed25519.shortName, tint: SSHKey.KeyType.ed25519.badgeTint)
        case .ecdhCv25519, .x25519Native:
            return .init(label: "X25519", tint: .cyan)
        }
    }

    /// What the key may be used for. A certify-only primary is stored as able
    /// to sign, but its key flags say otherwise.
    var roleChips: [KeyStatusChip] {
        var chips: [KeyStatusChip] = []
        if let keyFlags, keyFlags & 0x03 == 0x01 {
            chips.append(KeyStatusChip(title: String(localized: "Certify", comment: "GPG key chip: certifies other keys"), systemImage: "checkmark.seal"))
        } else if capability.canSign {
            chips.append(KeyStatusChip(title: String(localized: "Sign", comment: "GPG key chip: can sign"), systemImage: "signature"))
        }
        if capability.canEncrypt {
            chips.append(KeyStatusChip(title: String(localized: "Encrypt", comment: "GPG key chip: can encrypt"), systemImage: "lock.doc"))
        }
        return chips
    }
}

extension GPGKey {
    /// The primary key's algorithm. Subkeys are separate keys, not halves of a
    /// hybrid, so they never add a tier.
    var badgeParts: [KeyTypeBadge.Part] {
        orderedSubkeys.first.map { [$0.info.badge] } ?? []
    }

    /// Everything the key and its subkeys can do between them.
    var roleChips: [KeyStatusChip] {
        var seen = Set<String>()
        return orderedSubkeys.flatMap(\.info.roleChips).filter { seen.insert($0.title).inserted }
    }
}
