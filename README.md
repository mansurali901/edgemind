# EdgeMind iOS

Production-grade on-device AI inference for iPhone. Runs open-source models
locally with a capability-aware profile system, a centralized safety governor
(thermal / battery / memory / low-power), signed & atomically-updatable models,
and privacy-safe telemetry. **Prompts and model outputs never leave the device.**

## Highlights

- **Clean architecture** — Domain → Data → Infrastructure → UI, wired by one DI
  container (`AppShell`). The `Domain` layer imports no frameworks.
- **Swift Concurrency** — actors for all mutable model/inference state; the main
  thread is never blocked; streaming tokens via `AsyncThrowingStream`.
- **Pluggable backends** — one `InferenceEngine` protocol; Core ML, MLX, and
  llama.cpp are drop-in adapters chosen per device.
- **One safety gate** — every inference passes through `PerformanceGovernor`,
  which approves (optionally downgrading the profile) or denies with a precise,
  user-presentable reason. No scattered `if thermalState == …` checks.
- **Self-healing updates** — download → verify (SHA-256 + Ed25519) → smoke test
  → **atomic** promote → keep previous for rollback → prune. The working model
  stays live until a new one is fully validated.
- **Browse & choose models** — a "Choose Model" screen lists every catalog model
  the device can run and installs the one you pick, alongside the automatic
  recommend/update path. Ships a signed catalog **bundled in the app**, so it
  works with no catalog server.
- **Secure by default** — Keychain secrets, AES-GCM-encrypted model metadata,
  pinned signing key, data-protection file classes.

## Requirements

- iOS 16+ target device
- Xcode 15+ (full Xcode, not just Command Line Tools — needed for XCTest)
- Swift 5.9+

## Project layout

```
Package.swift                     SPM package (all logic; unit-testable on macOS host)
Sources/EdgeMind/
  App/            AppShell (DI), EdgeMindApp (@main), settings persistence
  Domain/Models/  Manifest, DeviceCapability, Profile, Inference, Telemetry, Errors
  Domain/Protocols/ InferenceEngine, Monitors, Services
  Data/           ModelRegistry, ModelDownloader, ModelVerifier, ModelStore, UpdateCoordinator
  Infrastructure/
    Device/       DeviceCapabilityDetector + pure CapabilityScorer
    Monitoring/   Thermal / Battery / Memory / PowerMode
    Security/     KeychainSecretStore, SecurityManager (CryptoKit)
    Telemetry/    TelemetryManager (local-first, os.Logger mirror)
  Inference/      PerformanceGovernor, InferenceScheduler, EngineFactory, Adapters/
  Resources/      catalog.json  (signed, bundled model catalog)
  UI/             Chat/, Diagnostics/, Settings/  (iOS-only, `#if os(iOS)`)
                  Settings/ includes ModelSelectionView ("Choose Model")
Scripts/          make-bundled-catalog.swift (regenerate the bundled catalog + key)
Tests/EdgeMindTests/  27 tests: scoring, security, governor, store, registry
```

## Build & test

The package logic builds and its tests run on the macOS host (UI is gated to
iOS with `#if os(iOS)`):

```bash
swift build
# XCTest ships with Xcode, not Command Line Tools — point at Xcode if needed:
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

## Run in the Xcode Simulator

This repo is a Swift **package** (all the logic, unit-testable on the macOS host)
plus a ready-made thin iOS app target, **`EdgeMindHost`**, so you can run it in
the simulator with no manual setup. The app runs in the simulator; on-device
inference itself needs a real device + a model, but the full UI, device scoring,
diagnostics, settings, and model-update pipeline all run in the simulator.

### Quick start (generated project)
1. Open **`EdgeMindHost.xcodeproj`** in Xcode. It already references this package
   locally (`XCLocalSwiftPackageReference` → `.`) and links the **EdgeMind**
   product — Xcode resolves the package graph on open.
2. Pick a simulator (e.g. **iPhone 16**) in the run-destination menu.
3. Press **⌘R**. Three tabs appear:
   - **Chat** — shows "No model installed" until you install a model (below).
   - **Diagnostics** — live device tier/score, thermal, battery, memory (fully
     works in the simulator).
   - **Settings** — profile override, privacy switches, auto-update, and
     **Choose a model** → a picker of device-eligible catalog models to install.

The host target (`EdgeMindHost/EdgeMindHostApp.swift`) is the single `@main`
entry point; it composes EdgeMind's public `ChatView` / `DiagnosticsDashboard` /
`SettingsView` around an `AppShell`. The background-update keys are already set
in `EdgeMindHost/Info.plist` (`BGTaskSchedulerPermittedIdentifiers` +
`UIBackgroundModes = [processing]`).

Command-line build (optional sanity check):
```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -project EdgeMindHost.xcodeproj -scheme EdgeMindHost \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' build
```

### Building your own app target instead
If you'd rather wire EdgeMind into a fresh app project: add this folder via
**File → Add Package Dependencies… → Add Local…**, link the **EdgeMind** product,
then in your own `@main` App compose the public screens (`ChatView`,
`DiagnosticsDashboard`, `SettingsView`) around an `AppShell` — exactly as
`EdgeMindHost/EdgeMindHostApp.swift` does. `EdgeMindApp` (in the package) is a
reusable `App` value you can reference, but it is intentionally **not** `@main`
so it never collides with your app's entry point. Remember to add the two
Info.plist keys above for background model updates.

### (Optional) See it generate real text
Chat needs a loaded model, which needs a backend:
- **Fastest path:** enable the included **llama.cpp** backend (see below) and
  build with `EDGEMIND_LLAMA=1`. The app ships a signed catalog of small
  open-source GGUF models (SmolLM2 135M/360M, Qwen2.5 0.5B), so **Settings →
  Choose a model** downloads and installs one directly — no server or debug
  button needed. The full download → verify → smoke-test → promote pipeline runs
  in the simulator (CPU inference; see the GPU note below).
- Metal GPU inference is limited under the simulator; for real throughput run on
  a physical iPhone (select your device as the run destination and set a signing
  Team under **Signing & Capabilities**).

### Configuration before shipping
`AppShell.Configuration.default` (see `App/AppShell.swift`) reads the signed
catalog **bundled** in the app (`Sources/EdgeMind/Resources/catalog.json`, a
`file://` URL) and pins the key that signed it. To ship your own models:
- Regenerate the bundled catalog with `Scripts/make-bundled-catalog.swift` (edit
  its model list; it prints the Ed25519 public key to paste into `Configuration`).
- Or point `catalogURL` at an HTTPS URL of your signed catalog and set
  `trustedPublicKey` to the matching 32-byte Ed25519 **public** key. Either way
  every manifest is verified against the pinned key before it is trusted.

> Tip: to verify the package compiles before opening Xcode, run `swift build`
> from this folder. A green build here means the app target will link cleanly.

### Backend integration seams

- **Core ML**: implement `CoreMLModelRunner` — load the compiled `.mlmodelc`
  (`MLModel(contentsOf:)`), a tokenizer, and a stateful KV-cache decode loop;
  yield decoded token strings from `stream(prompt:sampling:)`.
- **llama.cpp** (real adapter included): `LlamaCppTokenStreamer` implements
  `TokenStreaming` against the unified llama.cpp C API (GGUF weights, Metal
  offload, sampler chain, streaming UTF-8-safe detokenize). It compiles only
  when the `llama` module is linked — enable it as below.
- **MLX**: implement `TokenStreaming` with `mlx-swift`'s generate loop and pass
  the factory into `GPUBackedInferenceEngine(backend: .mlx)`.

Compute-unit hints (`allowNeuralEngine` / `allowGPU`) come from the governed
profile — respect them so the governor can shed the GPU when the device is hot.
The llama.cpp adapter already maps `allowGPU` → `n_gpu_layers` (0 = CPU-only).

### Enabling the llama.cpp backend

1. Build the xcframework from the llama.cpp repo:
   ```bash
   git clone https://github.com/ggml-org/llama.cpp && cd llama.cpp
   ./build-xcframework.sh          # produces build-apple/llama.xcframework
   ```
   Pin a recent tag (b4000+) — the adapter targets the unified vocab/sampler
   API. Older tags may need `llama_kv_cache_clear` → `llama_kv_self_clear`.
2. Copy it into the project: `Frameworks/llama.xcframework`
   (or point `EDGEMIND_LLAMA_XCFRAMEWORK` at any path).
3. Build with the backend on:
   ```bash
   EDGEMIND_LLAMA=1 swift build
   EDGEMIND_LLAMA=1 DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
   ```
   In an Xcode app target: add `llama.xcframework` to *Frameworks, Libraries,
   and Embedded Content*, then set the `EDGEMIND_LLAMA` env in Package.swift
   resolution (or add the binary target directly to your project).

Without `EDGEMIND_LLAMA`, `LlamaCppRuntime.isAvailable` is `false`, the factory
reports `.llamaCpp` unsupported, and no fake output is produced — the app falls
back to Core ML / MLX per the profile's `preferredBackends`.

## Model catalog & manifest schema

The app reads a signed catalog — either fetched over HTTPS or the copy
**bundled in the app** (a `file://` URL; the default). Each manifest is verified
**individually** against the pinned key; forged/unsigned entries are dropped. The
"Choose Model" screen then lists the manifests this device can run.

```jsonc
{
  "schemaVersion": 1,
  "generatedAt": "2026-07-10T00:00:00Z",
  "models": [
    {
      "modelID": "phi-3-mini",          // stable family id
      "version": "1.4.2",               // semver; update = higher version
      "displayName": "Phi-3 Mini",
      "sizeBytes": 2415919104,
      "backend": "llamaCpp",            // coreML | mlx | llamaCpp
      "quantization": "q4_k_m",         // fp16 | int8 | q4_k_m | q4_0 | q3_k_m
      "parameterCount": 3800000000,
      "minDeviceScore": 55,             // eligibility gate (0–100)
      "checksumSHA256": "…64 hex…",     // SHA-256 of the model file
      "signatureBase64": "…",           // Ed25519 signature over the checksum bytes
      "downloadURL": "https://models.example/phi3.gguf",
      "rollbackVersion": "1.4.1"
    }
  ]
}
```

**Signing:** sign the UTF-8 bytes of the lowercase hex checksum with your Ed25519
private key; ship only the public key in the app. This binds the manifest to the
exact file contents. `Scripts/make-bundled-catalog.swift` does this for the
bundled catalog — it pulls each model's size + SHA-256 from Hugging Face LFS
metadata (no multi-GB download), signs every entry, writes
`Sources/EdgeMind/Resources/catalog.json`, and prints the public key to pin.

## Capability scoring

`CapabilityScorer` produces a 0–100 hardware score from RAM (≤40 pts), CPU cores
(≤15), Neural Engine (15), OS recency (≤10), free disk (≤10), and live memory
headroom (≤10). Buckets → `tiny` / `small` / `medium` / `highEnd`, each mapping
to a baseline `InferenceProfile`. Dynamic signals (thermal, battery, low-power)
are re-evaluated **per request** by the governor, which downgrades the profile
(shorter context, fewer tokens, GPU off) before it ever denies.

## Safety model (every inference)

Hard denials → user-friendly message:
critical thermal · low battery off-charger · Low Power Mode (unless opted-in) ·
memory pressure / insufficient free memory · concurrency limit · incompatible
model. Sub-critical stress → transparent downgrade. Mid-flight the scheduler
races generation against a **timeout** and a **memory-pressure watchdog**, and
frees the model on pressure.

## Privacy

`TelemetryEvent` is numeric/enumerated only — it **cannot hold prompt or output
text by construction**. Telemetry is stored locally (atomic, crash-safe) and
mirrored to `os.Logger`. Upload is opt-in and, even when enabled, can only ever
transmit `TelemetryEvent`s.

## Tests

27 unit tests cover capability scoring & tiering, streaming SHA-256 vs CryptoKit,
Ed25519 accept/reject, AES-GCM metadata round-trip, all governor decision paths
(thermal/battery/LPM/memory/concurrency/incompatible/downgrade), and the store's
install-doesn't-activate / atomic-promote / rollback / prune / encrypted-at-rest
guarantees.
```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```
