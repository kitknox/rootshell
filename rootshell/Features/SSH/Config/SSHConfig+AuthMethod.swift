import Foundation

extension SSHConfig {
    /// Authentication method for SSH
    enum AuthMethod: Codable, Hashable {
        case password(String)  // Password authentication (password provided inline)
        case savedPassword     // Password stored in Keychain (lookup by connection key)
        case key(UUID)         // SSH key authentication (key ID)
        case none              // No authentication (Tailscale/WireGuard pre-authenticated)
        case keyboardInteractive   // Keyboard-interactive (RFC 4256): server-driven prompts (OTP/2FA/PAM)
        /// An auth method written by a newer app version that this build does not
        /// recognise. Preserved verbatim so a synced profile is neither dropped nor
        /// lossily rewritten. Not connectable on this version.
        case unknown(rawType: String)

        private enum CodingKeys: String, CodingKey {
            case type
            case keyID
        }

        private enum MethodType: String, Codable {
            case password
            case savedPassword
            case key
            case none
            case keyboardInteractive
        }

        private enum LegacyCodingKeys: String, CodingKey {
            case password
            case savedPassword
            case key
            case none
        }

        private enum LegacyAssociatedValueKeys: String, CodingKey {
            case _0
        }

        var isPassword: Bool {
            if case .password = self { return true }
            return false
        }

        var isSavedPassword: Bool {
            if case .savedPassword = self { return true }
            return false
        }

        var isKey: Bool {
            if case .key = self { return true }
            return false
        }

        var isNone: Bool {
            if case .none = self { return true }
            return false
        }

        var isKeyboardInteractive: Bool {
            if case .keyboardInteractive = self { return true }
            return false
        }

        /// True for an auth method written by a newer app version that this build
        /// cannot use. Such connections should not be attempted.
        var isUnknown: Bool {
            if case .unknown = self { return true }
            return false
        }

        /// Returns true if this auth method uses password (either inline or saved)
        var usesPassword: Bool {
            switch self {
            case .password, .savedPassword:
                return true
            default:
                return false
            }
        }

        var keyID: UUID? {
            if case .key(let id) = self { return id }
            return nil
        }

        var password: String? {
            if case .password(let pwd) = self { return pwd }
            return nil
        }

        init(from decoder: Decoder) throws {
            if let container = try? decoder.container(keyedBy: CodingKeys.self),
               let typeString = try? container.decode(String.self, forKey: .type) {
                // Decode the discriminator as a raw string (not MethodType) so an
                // auth type written by a newer app version maps to `.unknown`
                // instead of throwing — which would otherwise drop the whole
                // synced profile on this (older) build. See AuthMethod.unknown.
                guard let method = MethodType(rawValue: typeString) else {
                    self = .unknown(rawType: typeString)
                    return
                }
                switch method {
                case .password:
                    self = .password("")
                case .savedPassword:
                    self = .savedPassword
                case .key:
                    let keyID = try container.decode(UUID.self, forKey: .keyID)
                    self = .key(keyID)
                case .none:
                    self = .none
                case .keyboardInteractive:
                    self = .keyboardInteractive
                }
                return
            }

            let container = try decoder.container(keyedBy: LegacyCodingKeys.self)
            if container.contains(.password) {
                if let nested = try? container.nestedContainer(keyedBy: LegacyAssociatedValueKeys.self, forKey: .password),
                   let password = try? nested.decode(String.self, forKey: ._0) {
                    self = .password(password)
                } else {
                    self = .password("")
                }
                return
            }
            if container.contains(.savedPassword) {
                self = .savedPassword
                return
            }
            if container.contains(.key) {
                let nested = try container.nestedContainer(keyedBy: LegacyAssociatedValueKeys.self, forKey: .key)
                let keyID = try nested.decode(UUID.self, forKey: ._0)
                self = .key(keyID)
                return
            }
            if container.contains(.none) {
                self = .none
                return
            }

            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Unsupported SSH auth method payload")
            )
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .password:
                // Password values are never persisted to JSON.
                try container.encode(MethodType.password, forKey: .type)
            case .savedPassword:
                try container.encode(MethodType.savedPassword, forKey: .type)
            case .key(let keyID):
                try container.encode(MethodType.key, forKey: .type)
                try container.encode(keyID, forKey: .keyID)
            case .none:
                try container.encode(MethodType.none, forKey: .type)
            case .keyboardInteractive:
                try container.encode(MethodType.keyboardInteractive, forKey: .type)
            case .unknown(let rawType):
                // Re-emit the original discriminator verbatim so round-tripping
                // through this version does not corrupt the synced value.
                try container.encode(rawType, forKey: .type)
            }
        }
    }
}

extension SSHConfig.AuthMethod {
    /// A legacy profile or resolved connection can still contain a deleted
    /// secret. Profile persistence may reference an entry, never recreate it.
    func forProfile(hasSavedPassword: @autoclosure () -> Bool) -> Self {
        guard case .password(let value) = self, !value.isEmpty else { return self }
        return hasSavedPassword() ? .savedPassword : .password("")
    }
}
