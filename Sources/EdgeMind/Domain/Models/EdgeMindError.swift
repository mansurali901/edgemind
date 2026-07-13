import Foundation

/// Single, exhaustive error domain for EdgeMind. Every layer maps its
/// framework-specific failures into one of these cases so the UI only ever
/// has to reason about a small, user-presentable set.
public enum EdgeMindError: Error, Equatable, Sendable {

    // MARK: Model lifecycle
    case manifestUnavailable(reason: String)
    case downloadFailed(reason: String)
    case checksumMismatch(expected: String, actual: String)
    case signatureInvalid
    case smokeTestFailed(reason: String)
    case promotionFailed(reason: String)
    case rollbackFailed(reason: String)
    case noActiveModel

    // MARK: Inference
    case engineUnavailable(backend: String)
    case modelIncompatible(reason: String)
    case inferenceCancelled
    case inferenceTimedOut(seconds: Int)
    case tokenLimitExceeded(limit: Int)

    // MARK: Safety governor
    case deniedThermal(state: String)
    case deniedBatteryLow(level: Double)
    case deniedLowPowerMode
    case deniedMemoryPressure
    case deniedConcurrencyLimit(limit: Int)

    // MARK: Security / storage
    case keychainFailure(status: Int32)
    case storageFailure(reason: String)
    case integrityViolation(reason: String)

    /// A short, user-facing sentence. Never leaks paths, prompts, or PII.
    public var userMessage: String {
        switch self {
        case .manifestUnavailable:      return "Couldn't reach the model catalog. You can keep using the current model."
        case .downloadFailed:           return "The model download didn't finish. We'll retry later."
        case .checksumMismatch,
             .signatureInvalid,
             .integrityViolation:       return "A model failed its safety check and was rejected."
        case .smokeTestFailed:          return "The new model didn't pass its startup test and was discarded."
        case .promotionFailed,
             .rollbackFailed,
             .storageFailure:           return "Storage error while updating the model. Your working model is unchanged."
        case .noActiveModel:            return "No model is installed yet. Please download one from Settings."
        case .engineUnavailable:        return "This model's engine isn't available on this device."
        case .modelIncompatible:        return "This model isn't compatible with your device."
        case .inferenceCancelled:       return "Generation was stopped."
        case .inferenceTimedOut:        return "Generation took too long and was stopped."
        case .tokenLimitExceeded:       return "Response reached its length limit."
        case .deniedThermal:            return "Your device is warm. Pausing on-device AI to keep it cool."
        case .deniedBatteryLow:         return "Battery is low. On-device AI is paused to save power."
        case .deniedLowPowerMode:       return "Low Power Mode is on. Enable full performance in Settings to continue."
        case .deniedMemoryPressure:     return "Not enough free memory right now. Try closing other apps."
        case .deniedConcurrencyLimit:   return "Already generating a response. Please wait."
        case .keychainFailure:          return "Secure storage is unavailable on this device."
        }
    }
}
