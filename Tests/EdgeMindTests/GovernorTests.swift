import XCTest
@testable import EdgeMind

final class GovernorTests: XCTestCase {

    private func makeGovernor(thermal: ThermalLevel = .nominal, battery: Double = 0.9,
                              charging: Bool = false, available: UInt64 = 4 * 1_073_741_824,
                              pressure: Bool = false, low: Bool = false) -> PerformanceGovernor {
        PerformanceGovernor(
            thermal: FakeThermal(level: thermal),
            battery: FakeBattery(level: battery, charging: charging),
            memory: FakeMemory(available: available, pressure: pressure),
            power: FakePower(low: low))
    }

    func testApprovesUnderHealthyConditions() async {
        let gov = makeGovernor()
        let manifest = try! Fixture.signedManifest(minScore: 10).0
        let model = Fixture.installed(manifest)
        let cap = Fixture.capability(score: 80, snapshot: Fixture.snapshot())
        let decision = await gov.evaluate(requested: .baseline(for: .medium), for: model,
                                          capability: cap, settings: .default, activeInferences: 0)
        guard case .approved = decision.verdict else { return XCTFail("expected approval") }
    }

    func testDeniesOnCriticalThermal() async {
        let gov = makeGovernor(thermal: .critical)
        let model = Fixture.installed(try! Fixture.signedManifest().0)
        let cap = Fixture.capability(score: 80, snapshot: Fixture.snapshot(thermal: .critical))
        let decision = await gov.evaluate(requested: .baseline(for: .medium), for: model,
                                          capability: cap, settings: .default, activeInferences: 0)
        guard case .denied(let e) = decision.verdict, case .deniedThermal = e else {
            return XCTFail("expected thermal denial")
        }
    }

    func testDeniesOnLowBatteryNotCharging() async {
        let gov = makeGovernor(battery: 0.10, charging: false)
        let model = Fixture.installed(try! Fixture.signedManifest().0)
        let cap = Fixture.capability(score: 80, snapshot: Fixture.snapshot(battery: 0.10))
        let decision = await gov.evaluate(requested: .baseline(for: .medium), for: model,
                                          capability: cap, settings: .default, activeInferences: 0)
        guard case .denied(let e) = decision.verdict, case .deniedBatteryLow = e else {
            return XCTFail("expected battery denial")
        }
    }

    func testLowBatteryAllowedWhenCharging() async {
        let gov = makeGovernor(battery: 0.10, charging: true)
        let model = Fixture.installed(try! Fixture.signedManifest().0)
        let cap = Fixture.capability(score: 80, snapshot: Fixture.snapshot(battery: 0.10, charging: true))
        let decision = await gov.evaluate(requested: .baseline(for: .medium), for: model,
                                          capability: cap, settings: .default, activeInferences: 0)
        guard case .approved = decision.verdict else { return XCTFail("charging should allow") }
    }

    func testDeniesLowPowerModeUnlessOptedIn() async {
        let gov = makeGovernor(low: true)
        let model = Fixture.installed(try! Fixture.signedManifest().0)
        let cap = Fixture.capability(score: 80, snapshot: Fixture.snapshot(lowPower: true))
        let denied = await gov.evaluate(requested: .baseline(for: .medium), for: model,
                                        capability: cap, settings: .default, activeInferences: 0)
        guard case .denied(let e) = denied.verdict, case .deniedLowPowerMode = e else {
            return XCTFail("expected LPM denial")
        }
        var opted = AppSettings.default; opted.allowInferenceInLowPowerMode = true
        let approved = await gov.evaluate(requested: .baseline(for: .medium), for: model,
                                          capability: cap, settings: opted, activeInferences: 0)
        guard case .approved = approved.verdict else { return XCTFail("opt-in should allow") }
    }

    func testDeniesOnMemoryPressure() async {
        let gov = makeGovernor(pressure: true)
        let model = Fixture.installed(try! Fixture.signedManifest().0)
        let cap = Fixture.capability(score: 80, snapshot: Fixture.snapshot())
        let decision = await gov.evaluate(requested: .baseline(for: .medium), for: model,
                                          capability: cap, settings: .default, activeInferences: 0)
        guard case .denied(let e) = decision.verdict, case .deniedMemoryPressure = e else {
            return XCTFail("expected memory denial")
        }
    }

    func testDeniesOnConcurrencyLimit() async {
        let gov = makeGovernor()
        let model = Fixture.installed(try! Fixture.signedManifest().0)
        let cap = Fixture.capability(score: 80, snapshot: Fixture.snapshot())
        let profile = InferenceProfile.baseline(for: .tiny) // maxConcurrent = 1
        let decision = await gov.evaluate(requested: profile, for: model, capability: cap,
                                          settings: .default, activeInferences: 1)
        guard case .denied(let e) = decision.verdict, case .deniedConcurrencyLimit = e else {
            return XCTFail("expected concurrency denial")
        }
    }

    func testSeriousThermalDowngradesProfile() async {
        let gov = makeGovernor(thermal: .serious)
        let base = InferenceProfile.baseline(for: .highEnd)
        let model = Fixture.installed(try! Fixture.signedManifest().0)
        let cap = Fixture.capability(score: 90, snapshot: Fixture.snapshot(thermal: .serious))
        let decision = await gov.evaluate(requested: base, for: model, capability: cap,
                                          settings: .default, activeInferences: 0)
        guard case .approved = decision.verdict else { return XCTFail("serious should downgrade, not deny") }
        XCTAssertLessThan(decision.effectiveProfile.maxOutputTokens, base.maxOutputTokens)
        XCTAssertFalse(decision.effectiveProfile.allowGPU)
    }

    func testIncompatibleModelDenied() async {
        let gov = makeGovernor()
        let manifest = try! Fixture.signedManifest(minScore: 90).0
        let model = Fixture.installed(manifest)
        let cap = Fixture.capability(score: 40, snapshot: Fixture.snapshot())
        let decision = await gov.evaluate(requested: .baseline(for: .small), for: model,
                                          capability: cap, settings: .default, activeInferences: 0)
        guard case .denied(let e) = decision.verdict, case .modelIncompatible = e else {
            return XCTFail("expected incompatibility denial")
        }
    }
}
