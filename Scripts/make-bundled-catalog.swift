#!/usr/bin/env swift
// Bundled-catalog signer for EdgeMind.
//
// Produces `Sources/EdgeMind/Resources/catalog.json` — a static, signed catalog
// of real open-source GGUF models hosted on Hugging Face. The app ships this
// file and reads it via a `file://` URL (no catalog server needed), yet the
// full verification pipeline stays intact: each entry is signed exactly the way
// `SecurityManager.verifyManifestSignature` checks it (Ed25519 over the UTF-8
// bytes of the lowercase-hex SHA-256), and the on-disk file is checksum-verified
// against `checksumSHA256` after download.
//
// Model sizes + SHA-256 come from Hugging Face LFS metadata
// (https://huggingface.co/api/models/<repo>/tree/main → lfs.oid / size), so no
// multi-GB download is needed to build the catalog.
//
// Usage:  swift Scripts/make-bundled-catalog.swift
// Output: writes Sources/EdgeMind/Resources/catalog.json and prints
//         TRUSTED_PUBLIC_KEY_BASE64 to pin in AppShell.Configuration.default.

import Foundation
import CryptoKit

struct Entry {
    let modelID, version, displayName: String
    let sizeBytes: UInt64
    let quantization: String
    let parameterCount: UInt64
    let minDeviceScore: Int
    let checksumSHA256: String
    let downloadURL: String
}

// Real GGUF models (ChatML family — matches the app's chat template).
// checksum/size verified from HF LFS metadata.
let entries: [Entry] = [
    Entry(modelID: "smollm2-135m-instruct", version: "1.0.0",
          displayName: "SmolLM2 135M Instruct",
          sizeBytes: 105_454_432, quantization: "q4_k_m",
          parameterCount: 135_000_000, minDeviceScore: 0,
          checksumSHA256: "2e8040ceae7815abe0dcb3540b9995eaa1fa0d2ca9e797d0a635ae4433c68c2d",
          downloadURL: "https://huggingface.co/bartowski/SmolLM2-135M-Instruct-GGUF/resolve/main/SmolLM2-135M-Instruct-Q4_K_M.gguf"),
    Entry(modelID: "smollm2-360m-instruct", version: "1.0.0",
          displayName: "SmolLM2 360M Instruct",
          sizeBytes: 270_590_880, quantization: "q4_k_m",
          parameterCount: 360_000_000, minDeviceScore: 0,
          checksumSHA256: "2fa3f013dcdd7b99f9b237717fa0b12d75bbb89984cc1274be1471a465bac9c2",
          downloadURL: "https://huggingface.co/bartowski/SmolLM2-360M-Instruct-GGUF/resolve/main/SmolLM2-360M-Instruct-Q4_K_M.gguf"),
    Entry(modelID: "qwen2.5-0.5b-instruct", version: "1.0.0",
          displayName: "Qwen2.5 0.5B Instruct",
          sizeBytes: 397_808_192, quantization: "q4_k_m",
          parameterCount: 500_000_000, minDeviceScore: 0,
          checksumSHA256: "6eb923e7d26e9cea28811e1a8e852009b21242fb157b26149d3b188f3a8c8653",
          downloadURL: "https://huggingface.co/bartowski/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/Qwen2.5-0.5B-Instruct-Q4_K_M.gguf"),
]

// One signing key for the whole catalog; its public half is pinned in the app.
let priv = Curve25519.Signing.PrivateKey()
let pubB64 = priv.publicKey.rawRepresentation.base64EncodedString()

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

let manifests: [Manifest] = try entries.map { e in
    let sig = try priv.signature(for: Data(e.checksumSHA256.lowercased().utf8))
    return Manifest(
        modelID: e.modelID, version: e.version, displayName: e.displayName,
        sizeBytes: e.sizeBytes, backend: "llamaCpp", quantization: e.quantization,
        parameterCount: e.parameterCount, minDeviceScore: e.minDeviceScore,
        checksumSHA256: e.checksumSHA256, signatureBase64: sig.base64EncodedString(),
        downloadURL: e.downloadURL, rollbackVersion: nil)
}

let iso = ISO8601DateFormatter()
let catalog = Catalog(schemaVersion: 1, generatedAt: iso.string(from: Date()), models: manifests)

let enc = JSONEncoder()
enc.outputFormatting = [.prettyPrinted, .sortedKeys]
let data = try enc.encode(catalog)

let outDir = URL(fileURLWithPath: "Sources/EdgeMind/Resources", isDirectory: true)
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
let outURL = outDir.appendingPathComponent("catalog.json")
try data.write(to: outURL)

print("wrote \(outURL.path) with \(manifests.count) models")
print("TRUSTED_PUBLIC_KEY_BASE64=\(pubB64)")
