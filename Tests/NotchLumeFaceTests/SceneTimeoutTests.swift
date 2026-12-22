import XCTest
@testable import NotchLumeFace

/// Uma falha do rosto não pode ficar para sempre no notch.
@MainActor
final class SceneTimeoutTests: XCTestCase {
    private func wait(_ s: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
    override func tearDown() async throws { await MainActor.run { NotchModel.shared.collapse() } }

    func testForgottenFailureClosesAndReportsOnce() {
        let auth = Authenticator()
        auth.retryWindow = 0.2
        var results = 0
        auth.waitForRetry((title: "Teste", icon: nil, completion: { r in
            if case .failure = r { results += 1 }
        }), message: "Demoraste demasiado.")
        XCTAssertEqual(NotchModel.shared.phase, .failure(title: "Teste", message: "Demoraste demasiado.", canRetry: true))
        XCTAssertEqual(results, 0)
        wait(0.5)
        XCTAssertEqual(NotchModel.shared.phase, .idle)
        XCTAssertNil(auth.pending)
        XCTAssertEqual(results, 1)
    }

    func testClosingByHandReportsOnlyOnce() {
        let auth = Authenticator()
        auth.retryWindow = 0.2
        var results = 0
        auth.waitForRetry((title: "Teste", icon: nil, completion: { _ in results += 1 }), message: "x")
        NotchModel.shared.cancel?()
        XCTAssertEqual(NotchModel.shared.phase, .idle)
        wait(0.5)
        XCTAssertEqual(results, 1)
    }

    func testNewSceneCancelsTheOldTimeout() {
        let auth = Authenticator()
        auth.retryWindow = 0.2
        var results = 0
        auth.waitForRetry((title: "Teste", icon: nil, completion: { _ in results += 1 }), message: "x")
        NotchModel.shared.show(.verifying(title: "Teste", message: "Olha para a câmara", icon: nil))   // «Tentar de novo»
        wait(0.5)
        XCTAssertEqual(results, 0)
        XCTAssertEqual(NotchModel.shared.phase, .verifying(title: "Teste", message: "Olha para a câmara", icon: nil))
    }
}
