#!/usr/bin/env swift
// Local test-catalog signer for EdgeMind.
//
// Generates an ephemeral Ed25519 keypair, hashes a GGUF model file, signs the
// manifest exactly the way `SecurityManager.verifyManifestSignature` checks it
// (Ed25519 over the UTF-8 bytes of the lowercase-hex SHA-256), and writes a
// `catalog.json`. Prints the base64 public key to pin in the host's DEBUG
// `AppShell.Configuration`.
//
// Usage:
//   swift Scripts/make-test-catalog.swift <model.gguf> <baseURL> [modelID] [version]
//   e.g. swift Scripts/make-test-catalog.swift /tmp/serve/model.gguf http://127.0.0.1:8080
//
// Output: writes <dir-of-model>/catalog.json and prints TRUSTED_PUBLIC_KEY_BASE64.

import Foundation
import CryptoKit

guard CommandLine.arguments.count >= 3 else {
    FileHandle.standardError.write(Data("usage: make-test-catalog.swift <model.gguf> <baseURL> [modelID] [version]\n".utf8))
    exit(2)
}
let modelPath = CommandLine.arguments[1]
let baseURL = CommandLine.arguments[2].hasSuffix("/") ? String(CommandLine.arguments[2].dropLast()) : CommandLine.arguments[2]
let modelID = CommandLine.arguments.count > 3 ? CommandLine.arguments[3] : "smollm2-135m"
let version = CommandLine.arguments.count > 4 ? CommandLine.arguments[4] : "1.0.0"

let modelURL = URL(fileURLWithPath: modelPath)
let fileName = modelURL.lastPathComponent
let attrs = try FileManager.default.attributesOfItem(atPath: modelPath)
let sizeBytes = (attrs[.size] as? NSNumber)?.uint64Value ?? 0

// Streaming SHA-256 (same approach as SecurityManager).
let handle = try FileHandle(forReadingFrom: modelURL)
var hasher = SHA256()
while case let chunk = handle.readData(ofLength: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
try? handle.close()
let checksumHex = hasher.finalize().map { String(format: "%02x", $0) }.joined()

// Ephemeral signing key. Sign the UTF-8 bytes of the lowercase hex checksum.
let priv = Curve25519.Signing.PrivateKey()
let signature = try priv.signature(for: Data(checksumHex.lowercased().utf8))
let pubB64 = priv.publicKey.rawRepresentation.base64EncodedString()

// Build the catalog. Fields mirror ModelManifest / ModelCatalog.
struct Manifest: Encodable {
    let modelID, version, displayName: String
    let sizeBytes: UInt64
    let backend, quantization: String
    let parameterCount: UInt64
    let minDeviceScore: Int
    let checksumSHA256, signatureBase64: String
    let downloadURL: String
    let rollbackVersion: String?
}
struct Catalog: Encodable {
    let schemaVersion: Int
    let generatedAt: String
    let models: [Manifest]
}
let manifest = Manifest(
    modelID: modelID, version: version, displayName: "SmolLM2 135M (test)",
    sizeBytes: sizeBytes, backend: "llamaCpp", quantization: "q4_k_m",
    parameterCount: 135_000_000, minDeviceScore: 0,
    checksumSHA256: checksumHex, signatureBase64: signature.base64EncodedString(),
    downloadURL: "\(baseURL)/\(fileName)", rollbackVersion: nil)
let iso = ISO8601DateFormatter()
let catalog = Catalog(schemaVersion: 1, generatedAt: iso.string(from: Date()), models: [manifest])

let enc = JSONEncoder()
enc.outputFormatting = [.prettyPrinted, .sortedKeys]
let data = try enc.encode(catalog)
let outURL = modelURL.deletingLastPathComponent().appendingPathComponent("catalog.json")
try data.write(to: outURL)

print("wrote \(outURL.path)")
print("size=\(sizeBytes) sha256=\(checksumHex)")
print("TRUSTED_PUBLIC_KEY_BASE64=\(pubB64)")
