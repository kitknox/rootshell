//
//  YubiKeyModels.swift
//  rootshell
//
//  Data models for YubiKey hardware security key support
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import YubiKit

// MARK: - FormFactor Display Names

nonisolated extension FormFactor {
    /// User-friendly display name for the YubiKey form factor
    var displayName: String {
        switch self {
        case .unknown: return "YubiKey"
        case .usbAKeychain: return "YubiKey 5 USB-A"
        case .usbANano: return "YubiKey 5 Nano"
        case .usbCKeychain: return "YubiKey 5C"
        case .usbCNano: return "YubiKey 5C Nano"
        case .usbCLightning: return "YubiKey 5Ci"
        case .usbABio: return "YubiKey Bio USB-A"
        case .usbCBio: return "YubiKey Bio USB-C"
        @unknown default: return "YubiKey"
        }
    }

    /// The body to draw. There is no model of the 5Ci or the Bio keys.
    var keyShape: SecurityKeyShape {
        switch self {
        case .usbAKeychain: .keychainA
        case .usbCKeychain: .keychainC
        case .usbANano: .nanoA
        case .usbCNano: .nanoC
        default: .generic
        }
    }

    /// Bio keys alone accept the fingerprint PIN policies.
    var isBio: Bool {
        self == .usbABio || self == .usbCBio
    }
}

/// The bodies HardwareKeyModel.metal can draw. Raw values match its Shape enum.
nonisolated enum SecurityKeyShape: Int, CaseIterable {
    case keychainC, keychainA, nanoC, nanoA
    /// A rootshell fob, for a key that is unknown or has no model of its own.
    case generic
}

/// What a FIDO security key says about itself, before any PIN or touch.
nonisolated struct SecurityKeyDetails: Equatable, Sendable {
    /// Nil unless it is a YubiKey that answered.
    var name: String?
    var formFactor = FormFactor.unknown
    var serial: UInt32?
    /// Whether it can check a fingerprint now. Assumed until the key says no.
    var verifiesUser = true
}

// MARK: - PIV Slot

/// PIV (Personal Identity Verification) slots on a YubiKey
/// Each slot serves a specific purpose in the PIV specification
nonisolated enum PIVSlot: String, Codable, CaseIterable, Sendable {
    /// Authentication slot (9a) - Primary slot for SSH authentication
    case authentication = "9a"
    /// Digital Signature slot (9c) - For document signing, always requires PIN
    case signature = "9c"
    /// Key Management slot (9d) - For encryption/decryption operations
    case keyManagement = "9d"
    /// Card Authentication slot (9e) - For physical access, may not require PIN
    case cardAuthentication = "9e"
    case retired1 = "82"
    case retired2 = "83"
    case retired3 = "84"
    case retired4 = "85"
    case retired5 = "86"
    case retired6 = "87"
    case retired7 = "88"
    case retired8 = "89"
    case retired9 = "8a"
    case retired10 = "8b"
    case retired11 = "8c"
    case retired12 = "8d"
    case retired13 = "8e"
    case retired14 = "8f"
    case retired15 = "90"
    case retired16 = "91"
    case retired17 = "92"
    case retired18 = "93"
    case retired19 = "94"
    case retired20 = "95"

    var displayName: String {
        switch self {
        case .authentication: return String(localized: "Authentication (9a)", comment: "PIV slot: authentication")
        case .signature: return String(localized: "Digital Signature (9c)", comment: "PIV slot: digital signature")
        case .keyManagement: return String(localized: "Key Management (9d)", comment: "PIV slot: key management")
        case .cardAuthentication: return String(localized: "Card Auth (9e)", comment: "PIV slot: card authentication")
        default: return "Retired (\(rawValue))"
        }
    }

    var shortName: String { rawValue }

    /// Agent 0.2 checks the issuer only in retired slots and accepts
    /// classical and hybrid SSH identities, but no standalone ML-DSA.
    func supportsAgentIssuer(for algorithm: YubiKeyAlgorithm) -> Bool {
        (0x82...0x95).contains(toYubiKitSlot.rawValue) && algorithm.mldsaParameterSet == nil
    }

    /// PIN policy a key in this slot gets when none is chosen.
    var defaultPINPolicy: YubiKeyPINPolicy {
        switch self {
        case .signature: return .always
        case .cardAuthentication: return .never
        default: return .once
        }
    }

    /// The default on a FIPS key that refuses "never" (5.7.1+): 9e asks once.
    func defaultPINPolicy(onFIPSKey: Bool) -> YubiKeyPINPolicy {
        onFIPSKey && self == .cardAuthentication ? .once : defaultPINPolicy
    }

    /// Whether a key with this slot's default PIN policy needs a PIN.
    var requiresPIN: Bool {
        defaultPINPolicy.requiresPIN
    }

    /// Convert to YubiKit PIV.Slot
    var toYubiKitSlot: PIV.Slot {
        // All cases are the hexadecimal PIV slot identifiers.
        PIV.Slot(rawValue: UInt8(rawValue, radix: 16)!)!
    }

    static func from(_ slot: PIV.Slot) -> PIVSlot? {
        PIVSlot(rawValue: String(slot.rawValue, radix: 16))
    }
}

// MARK: - YubiKey Algorithm

/// Cryptographic algorithms supported by YubiKey for SSH
nonisolated enum YubiKeyAlgorithm: String, Codable, CaseIterable, Sendable {
    case rsa2048 = "RSA-2048"
    case rsa4096 = "RSA-4096"
    case ecdsaP256 = "ECDSA-P256"
    case ecdsaP384 = "ECDSA-P384"
    case ed25519 = "Ed25519"
    case hybrid87 = "ML-DSA-87 + P-384"
    case hybrid44 = "ML-DSA-44 + Ed25519"
    case nativeHybrid44 = "ML-DSA-44 (hardware) + Ed25519"

    /// Two PIV layouts share the same SSH wire name. Use the slot model
    /// whenever we describe where each signature is produced.
    nonisolated struct SigningRoles: Equatable, Sendable {
        let hardware: String
        let software: String
    }

    var signingRoles: SigningRoles? {
        switch self {
        case .hybrid87: return SigningRoles(hardware: "ECDSA P-384", software: "ML-DSA-87")
        case .hybrid44: return SigningRoles(hardware: "Ed25519", software: "ML-DSA-44")
        case .nativeHybrid44: return SigningRoles(hardware: "ML-DSA-44", software: "Ed25519")
        default: return nil
        }
    }

    var isHybrid: Bool { signingRoles != nil }

    var selectionLabel: String {
        guard let roles = signingRoles else { return displayName }
        return String(localized: "\(roles.hardware) on YubiKey + \(roles.software) in rootshell")
    }

    // Pure ML-DSA (FIPS 204) in PIV; YubiKey firmware 6.0+.
    case mldsa44 = "ML-DSA-44"
    case mldsa65 = "ML-DSA-65"
    case mldsa87 = "ML-DSA-87"

    var displayName: String {
        rawValue
    }

    /// SSH key type string used in public key format
    var sshKeyTypeString: String {
        switch self {
        case .rsa2048, .rsa4096:
            return "ssh-rsa"
        case .ecdsaP256:
            return "ecdsa-sha2-nistp256"
        case .ecdsaP384:
            return "ecdsa-sha2-nistp384"
        case .ed25519:
            return "ssh-ed25519"
        case .hybrid87: return "ssh-mldsa87-p384"
        case .hybrid44, .nativeHybrid44: return "ssh-mldsa44-ed25519"
        case .mldsa44:
            return "ssh-mldsa44"
        case .mldsa65:
            return "ssh-mldsa65"
        case .mldsa87:
            return "ssh-mldsa87"
        }
    }

    /// X.509 AlgorithmIdentifier OID TLV for an ML-DSA parameter set (RFC 9881).
    nonisolated static func mldsaOID(_ parameterSet: YubiKit.MLDSA.ParameterSet) -> Data {
        let suffix: UInt8
        switch parameterSet {
        case .mlDSA44: suffix = 0x11
        case .mlDSA65: suffix = 0x12
        case .mlDSA87: suffix = 0x13
        }
        return Data([0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x03, suffix])
    }

    var mldsaParameterSet: YubiKit.MLDSA.ParameterSet? {
        switch self {
        case .mldsa44: return .mlDSA44
        case .mldsa65: return .mlDSA65
        case .mldsa87: return .mlDSA87
        case .rsa2048, .rsa4096, .ecdsaP256, .ecdsaP384, .ed25519, .hybrid87, .hybrid44, .nativeHybrid44: return nil
        }
    }

    var isPostQuantum: Bool { isHybrid || mldsaParameterSet != nil }

    /// Before 5.4.3, changing a PIV object stored ahead of one over 2805 bytes
    /// crashes the applet and loses data. The hybrid87 certificate is that large.
    static func supportsHybrid87(_ firmware: Version) -> Bool {
        firmware >= Version("5.4.3")!
    }

    static func recommendedSet(firmware: String) -> [(slot: PIVSlot, algorithm: Self)] {
        guard let version = Version(firmware), supportsHybrid87(version) else {
            return [(.retired1, .ecdsaP384)]
        }
        if version.major >= 6 {
            return [(.retired1, .nativeHybrid44), (.retired2, .ecdsaP384)]
        }
        if version >= Version("5.7.0")! {
            return [(.retired1, .hybrid44), (.retired2, .hybrid87), (.retired3, .ecdsaP384)]
        }
        return [(.retired1, .hybrid87), (.retired2, .ecdsaP384)]
    }

    /// Convert to YubiKit PIV.KeyType
    var toYubiKitKeyType: PIV.KeyType {
        switch self {
        case .rsa2048: return .rsa(.bits2048)
        case .rsa4096: return .rsa(.bits4096)
        case .ecdsaP256: return .ec(.secp256r1)
        case .ecdsaP384, .hybrid87: return .ec(.secp384r1)
        case .ed25519, .hybrid44: return .ed25519
        case .mldsa44, .nativeHybrid44: return .mlDSA(.mlDSA44)
        case .mldsa65: return .mlDSA(.mlDSA65)
        case .mldsa87: return .mlDSA(.mlDSA87)
        }
    }

    /// Convert from YubiKit PIV.KeyType
    static func from(_ keyType: PIV.KeyType) -> YubiKeyAlgorithm? {
        switch keyType {
        case .rsa(.bits2048): return .rsa2048
        case .rsa(.bits4096): return .rsa4096
        case .ec(.secp256r1): return .ecdsaP256
        case .ec(.secp384r1): return .ecdsaP384
        case .ed25519: return .ed25519
        case .mlDSA(.mlDSA44): return .mldsa44
        case .mlDSA(.mlDSA65): return .mldsa65
        case .mlDSA(.mlDSA87): return .mldsa87
        default: return nil
        }
    }
}

nonisolated enum PIVPIN {
    static func isValid(_ pin: String) -> Bool {
        (6...8).contains(pin.count) && pin.utf8.count <= 8
    }
}

/// A missing policy is unknown, distinct from a deliberate slot default.
/// Require fresh entry until metadata or provisioning establishes the policy.
nonisolated extension Optional where Wrapped == YubiKeyPINPolicy {
    var requiresPIN: Bool { self != .never }
    var verifiesEachUse: Bool { self?.verifiesEachUse ?? true }
}

/// The PIV PIN the signer may send without asking. A slot that wants the PIN for
/// every use only gets one typed for the operation in progress.
nonisolated struct PIVPINMemory {
    /// Reused by later operations.
    private var kept: String?
    /// Typed for the operation in progress. For an every-use slot this is the
    /// only copy, dropped once the YubiKey accepts it or the operation ends.
    private var entered: String?

    func pin(for policy: YubiKeyPINPolicy?) -> String? {
        entered ?? (policy.verifiesEachUse ? nil : kept)
    }

    mutating func enter(_ pin: String, for policy: YubiKeyPINPolicy?) {
        entered = pin
        if !policy.verifiesEachUse { kept = pin }
    }

    /// The slot turned out to want the PIN for every use after one was typed
    /// under a laxer saved policy.
    mutating func stopKeepingEnteredPIN() {
        if entered != nil { kept = nil }
    }

    mutating func dropEnteredPIN() {
        entered = nil
    }

    mutating func forget() {
        entered = nil
        kept = nil
    }
}

/// The hardware reference has already been saved. A retry only touches the
/// original Keychain item, even when the two keys share a fingerprint.
nonisolated enum YubiKeyImportSoftwareCopy: Sendable, Equatable {
    case kept
    case deleted
    case deletionFailed(keyID: UUID, message: String)

    static func delete(keyID: UUID, using deleteKey: (UUID) throws -> Void) -> Self {
        do {
            try deleteKey(keyID)
            return .deleted
        } catch {
            return .deletionFailed(keyID: keyID, message: error.localizedDescription)
        }
    }
}

// MARK: - Usage Policies

/// PIN policy fixed on a PIV key when it is generated or imported. Changing it
/// means replacing the key.
nonisolated enum YubiKeyPINPolicy: String, Codable, CaseIterable, Sendable {
    /// The slot's own default. Resolved before it is recorded on a key.
    case slotDefault = "default"
    case never
    case once
    case always
    /// PIN or fingerprint once per session; YubiKey Bio only.
    case matchOnce = "match-once"
    /// PIN or fingerprint before every use; YubiKey Bio only.
    case matchAlways = "match-always"

    init(_ policy: PIV.PinPolicy) {
        switch policy {
        case .defaultPolicy: self = .slotDefault
        case .never: self = .never
        case .once: self = .once
        case .always: self = .always
        case .matchOnce: self = .matchOnce
        case .matchAlways: self = .matchAlways
        }
    }

    /// The PIN policy that `slot` gives this choice.
    func resolved(for slot: PIVSlot, onFIPSKey: Bool) -> YubiKeyPINPolicy {
        self == .slotDefault ? slot.defaultPINPolicy(onFIPSKey: onFIPSKey) : self
    }

    var requiresPIN: Bool { self != .never }

    /// The key forgets a verified PIN after each use.
    var verifiesEachUse: Bool { self == .always || self == .matchAlways }

    var isBiometric: Bool { self == .matchOnce || self == .matchAlways }

    var displayName: String {
        switch self {
        case .slotDefault: return String(localized: "Slot Default", comment: "YubiKey PIN policy: the slot's default")
        case .never: return String(localized: "Never", comment: "YubiKey PIN policy: no PIN")
        case .once: return String(localized: "Once per Session", comment: "YubiKey PIN policy: PIN once per session")
        case .always: return String(localized: "Every Use", comment: "YubiKey PIN policy: PIN before every use")
        case .matchOnce: return String(localized: "PIN or Fingerprint, Once", comment: "YubiKey Bio PIN policy: PIN or fingerprint once per session")
        case .matchAlways: return String(localized: "PIN or Fingerprint, Every Use", comment: "YubiKey Bio PIN policy: PIN or fingerprint before every use")
        }
    }

    var toYubiKit: PIV.PinPolicy {
        switch self {
        case .slotDefault: return .defaultPolicy
        case .never: return .never
        case .once: return .once
        case .always: return .always
        case .matchOnce: return .matchOnce
        case .matchAlways: return .matchAlways
        }
    }
}

/// Touch policy fixed on a PIV key when it is generated or imported. Changing
/// it means replacing the key.
nonisolated enum YubiKeyTouchPolicy: String, Codable, CaseIterable, Sendable {
    /// The slot's own default, which is never for every slot.
    case slotDefault = "default"
    case never
    case always
    /// A touch covers further uses for 15 seconds.
    case cached

    init(_ policy: PIV.TouchPolicy) {
        switch policy {
        case .defaultPolicy: self = .slotDefault
        case .never: self = .never
        case .always: self = .always
        case .cached: self = .cached
        }
    }

    var resolved: YubiKeyTouchPolicy {
        self == .slotDefault ? .never : self
    }

    var displayName: String {
        switch self {
        case .slotDefault: return String(localized: "Slot Default", comment: "YubiKey touch policy: the slot's default")
        case .never: return String(localized: "Never", comment: "YubiKey touch policy: no touch")
        case .always: return String(localized: "Every Use", comment: "YubiKey touch policy: touch for every use")
        case .cached: return String(localized: "Cached for 15 Seconds", comment: "YubiKey touch policy: one touch covers 15 seconds")
        }
    }

    var toYubiKit: PIV.TouchPolicy {
        switch self {
        case .slotDefault: return .defaultPolicy
        case .never: return .never
        case .always: return .always
        case .cached: return .cached
        }
    }
}

// MARK: - Connection Method

/// Physical connection method for YubiKey
nonisolated enum YubiKeyConnectionMethod: String, Codable, CaseIterable, Sendable {
    /// Lightning connector (YubiKey 5Ci)
    case lightning = "lightning"
    /// NFC (YubiKey 5 NFC, Security Key NFC)
    case nfc = "nfc"
    /// USB-C Smart Card (iPad with USB-C, iOS 16+)
    case usbc = "usb-c"

    var displayName: String {
        switch self {
        case .lightning: return "Lightning"
        case .nfc: return "NFC"
        case .usbc: return "USB-C"
        }
    }

    var iconName: String {
        switch self {
        case .lightning: return "cable.connector"
        case .nfc: return "wave.3.right"
        case .usbc: return "cable.connector.horizontal"
        }
    }
}

// MARK: - Device Snapshot

/// Identity of a YubiKey as last read, independent of whether it is still connected.
struct YubiKeyDeviceSnapshot: Equatable, Sendable {
    let serial: UInt32
    let firmwareVersion: String
    let formFactor: FormFactor
    let method: YubiKeyConnectionMethod
    /// FIPS key that refuses a PIN policy of never and defaults 9e to once.
    let requiresPIVPIN: Bool

    var firmwareMajor: Int? {
        firmwareVersion.split(separator: ".").first.flatMap { Int($0) }
    }
}

// MARK: - Write Target

/// The YubiKey and slot an overwrite confirmation named. The write that follows
/// is bound to both, so a different key that answers the reconnect is refused.
struct YubiKeyWriteTarget: Equatable, Sendable {
    let serial: UInt32
    let slot: PIVSlot

    /// Finish a started slot, including its data and certificate, even if the
    /// sheet closes. Only the parent task can decide to start the next slot.
    @MainActor
    static func writeEach<Result: Sendable>(
        serial: UInt32,
        entries: [(slot: PIVSlot, algorithm: YubiKeyAlgorithm)],
        write: @escaping @MainActor (Self, YubiKeyAlgorithm) async throws -> Result
    ) async throws -> [Result] {
        var results: [Result] = []
        for entry in entries {
            try Task.checkCancellation()
            let target = Self(serial: serial, slot: entry.slot)
            do {
                let result = try await Task { try await write(target, entry.algorithm) }.value
                results.append(result)
            } catch {
                guard !results.isEmpty else { throw error }
                throw YubiKeyError.keyGenerationFailed(
                    "Stopped at slot \(entry.slot.shortName). Scan your YubiKey to import the completed keys. \(error.localizedDescription)"
                )
            }
        }
        return results
    }
}

// MARK: - YubiKey Info

/// Metadata about a PIV key stored on a YubiKey
/// This is stored alongside SSHKey metadata (no private key material is stored)
/// Note: FIDO2 keys are handled via Apple AuthenticationServices, not YubiKit
nonisolated struct YubiKeyInfo: Codable, Hashable, Sendable {
    /// Serial number of the YubiKey (for identification)
    let serialNumber: UInt32

    /// PIV slot where the key is stored
    let pivSlot: PIVSlot?

    /// Key algorithm
    let algorithm: YubiKeyAlgorithm

    /// Last connection method used successfully
    var lastConnectionMethod: YubiKeyConnectionMethod?

    /// Display name of the YubiKey device (e.g., "YubiKey 5 NFC")
    var deviceName: String?

    /// Resolved PIN and touch policies set when the key was made. Nil for keys
    /// recorded before they were kept or read from firmware that can't report them.
    var pinPolicy: YubiKeyPINPolicy? = nil
    var touchPolicy: YubiKeyTouchPolicy? = nil

    /// Raw `FormFactor`, so the right key can be shown before it is plugged in.
    /// Nil until the YubiKey has been read by a version that records it.
    var formFactorCode: UInt8? = nil

    var formFactor: FormFactor { formFactorCode.flatMap(FormFactor.init(rawValue:)) ?? .unknown }

    /// Human-readable description of where the key is stored
    var locationDescription: String {
        if let slot = pivSlot {
            return "PIV \(slot.displayName)"
        } else {
            return "YubiKey"
        }
    }

    /// Canonical hardware identifier for cross-device matching
    /// This allows the same physical YubiKey to be recognized across multiple iOS devices
    /// even when each device creates its own SSHKey record with a different UUID.
    /// Format: "piv:{serial}:{slot}" or "yubikey:{serial}"
    var hardwareIdentifier: String {
        if let slot = pivSlot {
            return "piv:\(serialNumber):\(slot.rawValue)"
        } else {
            return "yubikey:\(serialNumber)"
        }
    }
}

// MARK: - YubiKey Reference

/// Reference to a PIV key on a YubiKey for use in SSHPrivateKeyVariant
/// Contains only the information needed to locate and use the key - no key material
/// Note: FIDO2 keys are handled via Apple AuthenticationServices (AppleFIDO2Reference)
struct YubiKeyReference: Sendable, Hashable {
    /// SSHKey.id for looking up metadata
    let keyID: UUID

    /// YubiKey serial number for device matching
    let serialNumber: UInt32

    /// PIV slot where the key is stored
    let pivSlot: PIVSlot?

    /// Cached public key blob in SSH wire format
    let publicKeyBlob: Data

    /// Algorithm for signature formatting
    let algorithm: YubiKeyAlgorithm

    /// Nil means the policy is unknown and requires fresh PIN entry.
    let pinPolicy: YubiKeyPINPolicy?
}

// MARK: - Connection State

/// Connection state for YubiKey interactions
enum YubiKeyConnectionState: Equatable, Sendable {
    case disconnected
    case connecting(method: YubiKeyConnectionMethod)
    /// Blocking on a wired (USB-C / Lightning) key to be inserted. Distinct
    /// from `.connecting` so the UI can show an indefinite "Insert your YubiKey"
    /// prompt instead of a generic spinner.
    case waitingForDevice(transport: YubiKeyConnectionMethod)
    case connected(serial: UInt32, method: YubiKeyConnectionMethod)
    case authenticating  // PIN entry in progress
    case signing         // Signing operation in progress
    case error(String)

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    var isBusy: Bool {
        switch self {
        case .connecting, .waitingForDevice, .authenticating, .signing:
            return true
        default:
            return false
        }
    }

    /// The transport we're actively trying to connect on, if any. True for both
    /// the brief `.connecting` window and the indefinite `.waitingForDevice`
    /// wait, so callers can treat "establishing a connection" uniformly.
    var connectingTransport: YubiKeyConnectionMethod? {
        switch self {
        case .connecting(let method): return method
        case .waitingForDevice(let transport): return transport
        default: return nil
        }
    }
}

// MARK: - PIN Request

/// Model for PIN entry requests shown to the user
struct YubiKeyPINRequest: Identifiable, Equatable, Sendable {
    /// Names this request to the prompt that shows it; a completion must quote it.
    let id: UUID
    let sceneSessionID: String
    let subSheetID: UUID?
    let serial: UInt32
    let slot: PIVSlot
    /// The saved SSH key in the slot, if there is one.
    let keyName: String?
    let formFactor: FormFactor
    let signingRoles: YubiKeyAlgorithm.SigningRoles?
    /// Set only when the last PIN entered for this operation was wrong.
    let attemptsRemaining: Int?
    let completion: @Sendable (String?) -> Void  // nil = cancelled

    // Sendable conformance requires nonisolated init
    nonisolated init(
        id: UUID = UUID(),
        sceneSessionID: String,
        subSheetID: UUID? = nil,
        serial: UInt32,
        slot: PIVSlot,
        keyName: String? = nil,
        formFactor: FormFactor = .unknown,
        signingRoles: YubiKeyAlgorithm.SigningRoles? = nil,
        attemptsRemaining: Int? = nil,
        completion: @escaping @Sendable (String?) -> Void
    ) {
        self.id = id
        self.sceneSessionID = sceneSessionID
        self.subSheetID = subSheetID
        self.serial = serial
        self.slot = slot
        self.keyName = keyName
        self.formFactor = formFactor
        self.signingRoles = signingRoles
        self.attemptsRemaining = attemptsRemaining
        self.completion = completion
    }

    // Equatable conformance - compare by ID only (closure can't be compared)
    static func == (lhs: YubiKeyPINRequest, rhs: YubiKeyPINRequest) -> Bool {
        lhs.id == rhs.id
    }
}

// MARK: - Discovered Key

/// A PIV key discovered on a YubiKey during enumeration
/// Note: FIDO2 keys are handled via Apple AuthenticationServices
struct DiscoveredYubiKeyKey: Identifiable, Sendable {
    let id = UUID()

    /// Serial number of the YubiKey this key was discovered on
    let yubiKeySerial: UInt32

    /// PIV slot where the key is stored
    let slot: PIVSlot?

    /// Key algorithm
    let algorithm: YubiKeyAlgorithm

    /// Public key in SSH wire format
    let publicKeyData: Data

    /// SHA256 fingerprint (hex string without colons)
    let fingerprint: String

    /// Hardware identity from the certificate or the just-written key.
    let hardwareSPKI: Data?

    enum SlotState: Sendable {
        case unverified
        case available
        case needsCleanup
        case inconsistent
    }

    var state: SlotState = .unverified

    /// Only policies belonging to the public key represented by this row.
    var pinPolicy: YubiKeyPINPolicy?
    var touchPolicy: YubiKeyTouchPolicy?

    /// The firmware capability is known before reading the slot. A failed
    /// read on a capable key must never enable certificate-only import.
    @MainActor
    mutating func verifySlot(
        supportsMetadata: Bool, supportsDeletion: Bool, onFIPSKey: Bool,
        read: (PIV.Slot) async throws -> PIV.SlotMetadata
    ) async {
        state = .unverified
        pinPolicy = nil
        touchPolicy = nil
        guard let slot else { return }
        guard supportsMetadata else {
            state = .available
            return
        }
        do {
            let metadata = try await read(slot.toYubiKitSlot)
            applyMetadata(
                liveSPKI: metadata.publicKey.spki,
                pin: YubiKeyPINPolicy(metadata.pinPolicy).resolved(for: slot, onFIPSKey: onFIPSKey),
                touch: YubiKeyTouchPolicy(metadata.touchPolicy).resolved
            )
        } catch let error as PIVSessionError where error.responseStatus?.status == .referencedDataNotFound {
            state = supportsDeletion ? .needsCleanup : .inconsistent
        } catch {
            state = .unverified
        }
    }

    mutating func applyMetadata(liveSPKI: Data, pin: YubiKeyPINPolicy, touch: YubiKeyTouchPolicy) {
        guard hardwareSPKI == liveSPKI else {
            state = .inconsistent
            pinPolicy = nil
            touchPolicy = nil
            return
        }
        state = .available
        pinPolicy = pin
        touchPolicy = touch
    }

    func validateForImport() throws {
        if state == .unverified {
            throw YubiKeyError.importFailed("The private key could not be verified. Refresh PIV Keys and try again.")
        }
        guard state == .available else {
            throw YubiKeyError.importFailed("The slot has no private key matching this certificate.")
        }
    }

    /// The alert must still describe the same row and operation after a rescan.
    func canConfirmRemoval(in rows: [Self]) -> Bool {
        guard state == .available || state == .needsCleanup else { return false }
        return rows.contains { $0.id == id && $0.state == state }
    }

    /// Whether the key requires PIN for signing
    var requiresPIN: Bool {
        pinPolicy.requiresPIN
    }

    /// Suggested name for import
    var suggestedName: String {
        if let slot = slot {
            return "YubiKey \(slot.displayName)"
        } else {
            return "YubiKey"
        }
    }
}
