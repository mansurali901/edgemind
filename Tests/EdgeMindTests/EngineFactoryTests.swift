import XCTest
@testable import EdgeMind

final class EngineFactoryTests: XCTestCase {

    func testLlamaCppSupportTracksRuntimeAvailability() {
        let factory = InferenceEngineFactory.production()
        let snap = Fixture.snapshot()
        // Without the linked xcframework, llama.cpp must be reported unsupported
        // and `make` must fail loudly rather than return a fake engine.
        if LlamaCppRuntime.isAvailable {
            XCTAssertNoThrow(try factory.make(for: .llamaCpp, snapshot: snap))
        } else {
            XCTAssertThrowsError(try factory.make(for: .llamaCpp, snapshot: snap)) { error in
                guard case EdgeMindError.engineUnavailable(let backend) = error else {
                    return XCTFail("expected engineUnavailable, got \(error)")
                }
                XCTAssertEqual(backend, InferenceBackend.llamaCpp.rawValue)
            }
        }
    }

    func testLlamaEngineBuilderProducesLlamaBackend() async {
        // The builder always produces a llamaCpp engine; whether it can load is
        // gated separately by runtime availability.
        let engine = makeLlamaCppEngine()
        XCTAssertEqual(engine.backend, .llamaCpp)
        let loaded = await engine.isLoaded
        XCTAssertFalse(loaded)
    }
}
