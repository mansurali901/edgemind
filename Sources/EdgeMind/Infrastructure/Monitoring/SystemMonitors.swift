import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Live `ProcessInfo`-backed thermal monitor. Bridges the Notification-based
/// API into a modern `AsyncStream`. Safe to share across actors.
public final class SystemThermalMonitor: ThermalMonitoring, @unchecked Sendable {

    public init() {}

    public var current: ThermalLevel {
        get async { Self.map(ProcessInfo.processInfo.thermalState) }
    }

    public var stream: AsyncStream<ThermalLevel> {
        AsyncStream { continuation in
            continuation.yield(Self.map(ProcessInfo.processInfo.thermalState))
            let observer = NotificationCenter.default.addObserver(
                forName: ProcessInfo.thermalStateDidChangeNotification,
                object: nil, queue: nil
            ) { _ in
                continuation.yield(Self.map(ProcessInfo.processInfo.thermalState))
            }
            continuation.onTermination = { _ in
                NotificationCenter.default.removeObserver(observer)
            }
        }
    }

    static func map(_ state: ProcessInfo.ThermalState) -> ThermalLevel {
        switch state {
        case .nominal:  return .nominal
        case .fair:     return .fair
        case .serious:  return .serious
        case .critical: return .critical
        @unknown default: return .fair
        }
    }
}

/// UIKit-backed battery monitor. On non-UIKit hosts it reports "charging &
/// full" so tests/tools don't spuriously deny inference.
public final class SystemBatteryMonitor: BatteryMonitoring, @unchecked Sendable {

    public init() {
        #if canImport(UIKit) && !os(macOS)
        UIDevice.current.isBatteryMonitoringEnabled = true
        #endif
    }

    public var current: (level: Double, isCharging: Bool) {
        get async { Self.read() }
    }

    public var stream: AsyncStream<(level: Double, isCharging: Bool)> {
        AsyncStream { continuation in
            continuation.yield(Self.read())
            #if canImport(UIKit) && !os(macOS)
            let names: [Notification.Name] = [
                UIDevice.batteryLevelDidChangeNotification,
                UIDevice.batteryStateDidChangeNotification
            ]
            let observers = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
                    continuation.yield(Self.read())
                }
            }
            continuation.onTermination = { _ in
                observers.forEach { NotificationCenter.default.removeObserver($0) }
            }
            #endif
        }
    }

    static func read() -> (level: Double, isCharging: Bool) {
        #if canImport(UIKit) && !os(macOS)
        let level = UIDevice.current.batteryLevel
        let charging: Bool
        switch UIDevice.current.batteryState {
        case .charging, .full: charging = true
        default: charging = false
        }
        return (level < 0 ? -1 : Double(level), charging)
        #else
        return (1.0, true)
        #endif
    }
}

/// Memory monitor combining a poll of available bytes with a DispatchSource
/// memory-pressure observer. `isUnderPressure` latches until the next inference
/// clears it via `clearPressure()`.
public final class SystemMemoryMonitor: MemoryMonitoring, @unchecked Sendable {

    private let lock = NSLock()
    private var _underPressure = false
    private let source: DispatchSourceMemoryPressure
    private var continuation: AsyncStream<Void>.Continuation?

    public init() {
        source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical], queue: .global(qos: .utility)
        )
        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.lock(); self._underPressure = true; self.lock.unlock()
            self.continuation?.yield(())
        }
        source.resume()
    }

    deinit {
        source.cancel()
    }

    public var availableBytes: UInt64 {
        get async { DeviceCapabilityDetector.availableMemoryBytes() }
    }

    public var isUnderPressure: Bool {
        get async { readPressure() }
    }

    private func readPressure() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return _underPressure
    }

    /// Called by the scheduler right after a successful safety gate so the
    /// latch reflects only *new* pressure since the last decision.
    public func clearPressure() {
        lock.lock(); _underPressure = false; lock.unlock()
    }

    public var pressureStream: AsyncStream<Void> {
        AsyncStream { continuation in
            self.continuation = continuation
        }
    }
}

/// `ProcessInfo` Low Power Mode provider.
public struct SystemPowerModeProvider: PowerModeProviding {
    public init() {}
    public var isLowPowerModeEnabled: Bool { ProcessInfo.processInfo.isLowPowerModeEnabled }
}
