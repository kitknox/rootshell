// Run with swift scripts/wasm/TestCatalogCompatibility.swift from the repo root.
import CryptoKit
import Foundation

// Keep the shipped Decodable contract frozen, including the shapes of unknown packages.
struct Package: Decodable, Equatable {
    struct Entry: Decodable, Equatable {
        let offset, length, size: Int
        let digest: String
    }
    let version, digest: String
    let size: Int
    let entries: [String: Entry]
}

let base = URL.homeDirectory.appending(path: "Library/Caches/rootshell/wasm-tools/public/wasm")
let catalog = try Data(contentsOf: base.appending(path: "catalog.json"))
let signature = try Data(contentsOf: base.appending(path: "catalog.sig"))
let key = try Curve25519.Signing.PublicKey(rawRepresentation:
    Data(contentsOf: URL(filePath: "Resources/Wasm/devtools-catalog.pub")))
precondition(catalog.count <= 256_000 && key.isValidSignature(signature, for: catalog))
let decoder = JSONDecoder()
let shipped = try decoder.decode([String: Package].self,
    from: Data(contentsOf: URL(filePath: "scripts/wasm/shipped-catalog.json")))
let packages = try decoder.decode([String: Package].self, from: catalog)
precondition(Set(shipped.keys) == ["esbuild", "typescript", "llvm", "python", "go", "swift", "rust"])
precondition(packages["editor"] != nil)
for (name, original) in shipped {
    precondition(packages[name] == original, "Changed shipped package: \(name)")
}
for (name, package) in packages {
    let archive = try Data(contentsOf: base.appending(path: "\(name)/\(package.version)/package.zip"), options: .mappedIfSafe)
    precondition(archive.count == package.size)
    let digest = SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
    precondition(digest == package.digest, "Invalid archive: \(name)")
}
print("PASS signed catalog, unchanged shipped packages and all archives")
print(packages.values.reduce(0) { $0 + $1.size }, "bytes")
