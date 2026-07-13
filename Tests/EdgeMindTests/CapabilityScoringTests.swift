import XCTest
@testable import EdgeMind

final class CapabilityScoringTests: XCTestCase {

    func testLowRamDeviceScoresTiny() {
        let snap = Fixture.snapshot(ram: 2 * 1_073_741_824, available: 512 * 1_048_576,
                                    disk: 4 * 1_073_741_824, cores: 4, ne: false, os: 16)
        let score = CapabilityScorer.score(snap)
        XCTAssertLessThan(score, 35)
        XCTAssertEqual(CapabilityScorer.tier(forScore: score), .tiny)
    }

    func testHighEndDeviceScoresHigh() {
        let snap = Fixture.snapshot(ram: 8 * 1_073_741_824, available: 5 * 1_073_741_824,
                                    disk: 128 * 1_073_741_824, cores: 6, ne: true, os: 18)
        let score = CapabilityScorer.score(snap)
        XCTAssertGreaterThanOrEqual(score, 75)
        XCTAssertEqual(CapabilityScorer.tier(forScore: score), .highEnd)
    }

    func testScoreIsClampedTo100() {
        let snap = Fixture.snapshot(ram: 32 * 1_073_741_824, available: 20 * 1_073_741_824,
                                    disk: 512 * 1_073_741_824, cores: 12, ne: true, os: 20)
        XCTAssertLessThanOrEqual(CapabilityScorer.score(snap), 100)
    }

    func testTierMonotonicWithScore() {
        var lastTier = DeviceTier.tiny
        for score in stride(from: 0, through: 100, by: 5) {
            let tier = CapabilityScorer.tier(forScore: score)
            XCTAssertGreaterThanOrEqual(tier, lastTier)
            lastTier = tier
        }
    }

    func testBaselineProfilesGrowWithTier() {
        let tiny = InferenceProfile.baseline(for: .tiny)
        let high = InferenceProfile.baseline(for: .highEnd)
        XCTAssertLessThan(tiny.maxContextTokens, high.maxContextTokens)
        XCTAssertLessThanOrEqual(tiny.maxConcurrentInferences, high.maxConcurrentInferences)
    }
}
