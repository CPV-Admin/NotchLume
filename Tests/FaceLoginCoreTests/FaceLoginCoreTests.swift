import XCTest
@testable import FaceLoginCore

final class PinHasherTests: XCTestCase {
    func testHashAndVerify() {
        let h = PinHasher.hash(pin: "4821", iterations: 1000)
        XCTAssertTrue(PinHasher.verify(pin: "4821", against: h))
        XCTAssertFalse(PinHasher.verify(pin: "4822", against: h))
    }

    func testFormat() {
        XCTAssertTrue(PinHasher.isValidFormat("1234"))
        XCTAssertTrue(PinHasher.isValidFormat("12345678"))
        XCTAssertFalse(PinHasher.isValidFormat("123"))
        XCTAssertFalse(PinHasher.isValidFormat("12a4"))
        XCTAssertFalse(PinHasher.isValidFormat("123456789"))
    }
}

final class MatcherTests: XCTestCase {
    func testDistance() {
        XCTAssertEqual(FaceMatcher.distance([1, 0], [1, 0]), 0, accuracy: 1e-6)
        XCTAssertEqual(FaceMatcher.distance([1, 0], [0, 1]), 1, accuracy: 1e-6)
        XCTAssertEqual(FaceMatcher.distance([1, 0], [1, 0, 0]), 2)
    }

    func testScoreUsesMedian() {
        let templates: [[Float]] = [[1, 0]]
        let probes: [[Float]] = [[1, 0], [1, 0.01], [0, 1]]
        XCTAssertLessThan(FaceMatcher.score(probes: probes, templates: templates), 0.01)
    }
}

final class LowLightTests: XCTestCase {
    func testNeedsSustainedDarkness() {
        let d = LowLightDetector(threshold: 0.2, holdSeconds: 0.4)
        XCTAssertFalse(d.update(luma: 0.05, time: 0))
        XCTAssertFalse(d.update(luma: 0.05, time: 0.2))
        XCTAssertTrue(d.update(luma: 0.05, time: 0.5))
        let bright = LowLightDetector(threshold: 0.2)
        XCTAssertFalse(bright.update(luma: 0.6, time: 0))
        XCTAssertFalse(bright.update(luma: 0.6, time: 2))
    }
}

final class LivenessTests: XCTestCase {
    private func face(yaw: Double = 0, eye: Double = 0.3, count: Int = 1, x: Double = 0.4) -> FaceSummary {
        FaceSummary(faceCount: count, boundingBox: CGRect(x: x, y: 0.3, width: 0.3, height: 0.4),
                    yaw: yaw, eyeOpenness: eye)
    }

    /// Calibra com olhos abertos de frente; devolve o tempo seguinte.
    private func calibrate(_ s: LivenessSession) -> Double {
        var t = 0.0
        for _ in 0..<10 { s.process(face(), time: t); t += 0.1 }
        return t
    }

    func testBlinkAndTurnPasses() {
        let s = LivenessSession(steps: [.blink, .turnLeft], yawSignForUserLeft: -1)
        var t = calibrate(s)
        XCTAssertEqual(s.state, .performing(.blink, index: 0, total: 2))
        s.process(face(eye: 0.05), time: t); t += 0.15
        s.process(face(eye: 0.3), time: t); t += 0.1
        XCTAssertEqual(s.state, .performing(.turnLeft, index: 1, total: 2))
        // yawSign -1: esquerda do utilizador = yaw negativo
        s.process(face(yaw: -0.5), time: t); t += 0.1
        s.process(face(yaw: 0.0), time: t)
        XCTAssertEqual(s.state, .passed)
    }

    func testStaticPhotoNeverPasses() {
        let s = LivenessSession(steps: [.blink], yawSignForUserLeft: 1)
        var t = 0.0
        while t < 30 { s.process(face(), time: t); t += 0.1 }
        XCTAssertEqual(s.state, .failed("Tempo esgotado. Tenta de novo."))
    }

    func testWrongDirectionFails() {
        let s = LivenessSession(steps: [.turnRight], yawSignForUserLeft: 1)
        var t = calibrate(s)
        for _ in 0..<6 { s.process(face(yaw: 0.5), time: t); t += 0.1 }   // virou e manteve-se à esquerda
        if case .failed = s.state {} else { XCTFail("deveria falhar") }
    }

    func testSecondFaceFails() {
        let s = LivenessSession(steps: [.blink], yawSignForUserLeft: 1)
        let t = calibrate(s)
        s.process(face(count: 2), time: t)
        XCTAssertEqual(s.state, .failed("Foi detetado mais de um rosto."))
    }

    func testFaceSwapJumpFails() {
        let s = LivenessSession(steps: [.blink], yawSignForUserLeft: 1)
        let t = calibrate(s)
        s.process(face(x: 0.0), time: t)
        if case .failed = s.state {} else { XCTFail("deveria falhar") }
    }
}

final class StepTimeTests: XCTestCase {
    private func face(yaw: Double = 0) -> FaceSummary {
        FaceSummary(faceCount: 1, boundingBox: CGRect(x: 0.4, y: 0.3, width: 0.3, height: 0.4), yaw: yaw, eyeOpenness: 0.3)
    }
    /// Pede uma viragem, espera `delay` segundos a contar do desafio e só então vira e volta.
    private func turn(after delay: Double) -> LivenessState {
        let s = LivenessSession(steps: [.turnLeft], yawSignForUserLeft: 1)
        var t = 0.0
        while true {
            s.process(face(), time: t); t += 0.05
            if case .performing = s.state { break }
            if t > 5 { return s.state }
        }
        let shown = t
        while t < shown + delay { s.process(face(), time: t); t += 0.05 }
        for _ in 0..<3 { s.process(face(yaw: 0.5), time: t); t += 0.05 }
        s.process(face(), time: t)
        return s.state
    }

    func testSlowGestureStillPasses() { XCTAssertEqual(turn(after: 3.3), .passed) }

    func testGestureAfterFourSecondsFails() {
        guard case .failed = turn(after: 4.3) else { return XCTFail("deveria falhar por tempo") }
    }
}

final class SmileTests: XCTestCase {
    /// width: largura da boca (0,40 = séria); smiling: o que diz o detetor (nil = não correu).
    private func face(width: Double = 0.40, smiling: Bool? = nil, yaw: Double = 0) -> FaceSummary {
        var f = FaceSummary(faceCount: 1, boundingBox: CGRect(x: 0.4, y: 0.3, width: 0.3, height: 0.4), yaw: yaw, eyeOpenness: 0.3)
        f.mouthWidth = width; f.mouthLift = 0; f.smiling = smiling
        return f
    }
    private func feed(_ s: LivenessSession, _ f: FaceSummary, seconds: Double, from t: inout Double) {
        let end = t + seconds
        while t < end { s.process(f, time: t); t += 0.05 }
    }
    private func session() -> LivenessSession { LivenessSession(steps: [.smile], yawSignForUserLeft: 1) }

    func testSmilingAndKeepingItPasses() {
        let s = session(); var t = 0.0
        feed(s, face(smiling: false), seconds: 1, from: &t)
        feed(s, face(width: 0.44, smiling: true), seconds: 0.5, from: &t)      // continua a sorrir
        XCTAssertEqual(s.state, .passed)
    }

    func testDetectorAloneIsEnoughAfterNeutralFace() {
        let s = session(); var t = 0.0
        feed(s, face(smiling: false), seconds: 1, from: &t)
        feed(s, face(smiling: true), seconds: 0.5, from: &t)
        XCTAssertEqual(s.state, .passed)
    }

    func testNeutralFaceFails() {
        let s = session(); var t = 0.0
        feed(s, face(smiling: false), seconds: 6, from: &t)
        guard case .failed = s.state else { return XCTFail("deveria falhar") }
    }

    func testSmilingPhotoFails() {
        let s = session(); var t = 0.0
        feed(s, face(width: 0.44, smiling: true), seconds: 6, from: &t)
        guard case .failed = s.state else { return XCTFail("uma foto sorridente não pode passar") }
    }

    func testSmilingPhotoWithDetectorNoiseFails() {
        let s = session(); var t = 0.0
        feed(s, face(width: 0.44, smiling: true), seconds: 1, from: &t)
        for _ in 0..<4 {
            feed(s, face(width: 0.44, smiling: false), seconds: 0.2, from: &t)
            feed(s, face(width: 0.44, smiling: true), seconds: 0.5, from: &t)
        }
        feed(s, face(width: 0.44, smiling: true), seconds: 2, from: &t)
        guard case .failed = s.state else { return XCTFail("o ruído do detetor não pode bastar") }
    }

    func testAlreadySmilingIsAskedToRelaxFirst() {
        let s = session(); var t = 0.0
        feed(s, face(width: 0.44, smiling: true), seconds: 1, from: &t)
        XCTAssertTrue(s.prompt.contains("Fica sério"))
        feed(s, face(width: 0.40, smiling: false), seconds: 0.4, from: &t)
        XCTAssertFalse(s.prompt.contains("Fica sério"))
        feed(s, face(width: 0.44, smiling: true), seconds: 0.5, from: &t)
        XCTAssertEqual(s.state, .passed)
    }

    func testSingleNoisyFrameDoesNotPass() {
        let s = session(); var t = 0.0
        feed(s, face(smiling: false), seconds: 1, from: &t)
        s.process(face(width: 0.46, smiling: false), time: t); t += 0.05
        feed(s, face(smiling: false), seconds: 0.5, from: &t)
        XCTAssertNotEqual(s.state, .passed)
    }
}

final class DirectionCalibratorTests: XCTestCase {
    private func feed(_ c: DirectionCalibrator, yaw: Double, frames: Int, from t: inout Double) {
        for _ in 0..<frames { c.process(yaw: yaw, time: t); t += 0.1 }
    }

    func testLearnsNegativeSign() {
        let c = DirectionCalibrator()
        var t = 0.0
        feed(c, yaw: 0, frames: 6, from: &t)
        feed(c, yaw: -0.5, frames: 12, from: &t)   // esquerda do utilizador = yaw negativo
        feed(c, yaw: 0, frames: 6, from: &t)
        feed(c, yaw: 0.5, frames: 12, from: &t)
        XCTAssertEqual(c.result, -1)
    }

    func testIgnoresQuickAccidentalMove() {
        let c = DirectionCalibrator()
        var t = 0.0
        feed(c, yaw: 0, frames: 6, from: &t)
        feed(c, yaw: 0.5, frames: 3, from: &t)     // movimento rápido para o lado errado
        feed(c, yaw: -0.5, frames: 12, from: &t)
        feed(c, yaw: 0, frames: 6, from: &t)
        feed(c, yaw: 0.5, frames: 12, from: &t)
        XCTAssertEqual(c.result, -1)
    }

    func testSameSideTwiceRestarts() {
        let c = DirectionCalibrator()
        var t = 0.0
        feed(c, yaw: 0, frames: 6, from: &t)
        feed(c, yaw: 0.5, frames: 12, from: &t)
        feed(c, yaw: 0, frames: 6, from: &t)
        feed(c, yaw: 0.5, frames: 12, from: &t)
        XCTAssertNil(c.result)
        XCTAssertTrue(c.instruction.contains("repetir"))
    }

    func testLivenessToleratesNoisyWrongFrame() {
        let s = LivenessSession(steps: [.turnLeft], yawSignForUserLeft: 1)
        var t = 0.0
        let f = { (yaw: Double) in FaceSummary(faceCount: 1, boundingBox: CGRect(x: 0.4, y: 0.3, width: 0.3, height: 0.4), yaw: yaw, eyeOpenness: 0.3) }
        for _ in 0..<10 { s.process(f(0), time: t); t += 0.1 }
        s.process(f(-0.5), time: t); t += 0.1          // 1 frame de ruído para o lado errado
        s.process(f(0.5), time: t); t += 0.1
        s.process(f(0), time: t)
        XCTAssertEqual(s.state, .passed)
    }
}

final class AntiSpoofTests: XCTestCase {
    private let face = CGRect(x: 0.4, y: 0.35, width: 0.2, height: 0.3)

    func testHandNearFace() {
        XCTAssertTrue(SpoofDetector.handNearFace([CGRect(x: 0.62, y: 0.3, width: 0.1, height: 0.2)], face: face, margin: 0.6))
        XCTAssertFalse(SpoofDetector.handNearFace([CGRect(x: 0.0, y: 0.0, width: 0.1, height: 0.1)], face: face, margin: 0.6))
        XCTAssertFalse(SpoofDetector.handNearFace([], face: face, margin: 0.6))
    }

    func testPhoneFrameAroundFace() {
        let phone = CGRect(x: 0.35, y: 0.2, width: 0.32, height: 0.6)   // rosto ocupa 62% da largura
        XCTAssertTrue(SpoofDetector.frameAroundFace([phone], face: face, minRatio: 0.3))
        let door = CGRect(x: 0.1, y: 0.0, width: 0.8, height: 0.9)      // porta atrás: rosto pequeno nela
        XCTAssertFalse(SpoofDetector.frameAroundFace([door], face: face, minRatio: 0.3))
        let wholeImage = CGRect(x: 0, y: 0, width: 1, height: 1)
        XCTAssertFalse(SpoofDetector.frameAroundFace([wholeImage], face: face, minRatio: 0.3))
    }

    /// Simula o desafio: `response` = quanto a cor do rosto segue a cor do ecrã.
    private func runFlash(response: Double, noise: Double = 0.002) -> FlashChallenge {
        let f = FlashChallenge(sequence: [.red, .blue, .green])
        var shown: FlashColor?
        var t = 0.0
        var flip = 1.0
        while f.result == nil && t < 10 {
            var sample = SIMD3<Double>(0.02, -0.01, -0.01)    // pele: um pouco avermelhada
            if let c = shown { sample[c.channel] += response }
            sample += SIMD3(noise * flip, -noise * flip, noise * flip)
            flip = -flip
            if let req = f.process(sample: sample, time: t) {
                if case .color(let c) = req { shown = c } else { shown = nil }
            }
            t += 1.0 / 30
        }
        return f
    }

    func testRealFaceReflectsColors() {
        let f = runFlash(response: 0.04)
        XCTAssertEqual(f.result, true)
        XCTAssertEqual(f.deltas.count, 3)
    }

    /// O equilíbrio de brancos automático desloca tudo lentamente: não deve enganar o teste.
    func testSlowWhiteBalanceDriftIsIgnored() {
        let f = FlashChallenge(sequence: [.red, .blue, .green])
        var t = 0.0
        while f.result == nil && t < 10 {
            let drift = SIMD3<Double>(0.03 * t, -0.015 * t, -0.015 * t)   // deriva para vermelho
            _ = f.process(sample: SIMD3(0.4, 0.3, 0.3) + drift, time: t)
            t += 1.0 / 30
        }
        XCTAssertEqual(f.result, false)
    }

    func testPhoneScreenDoesNotReflect() {
        XCTAssertEqual(runFlash(response: 0.0).result, false)
        XCTAssertEqual(runFlash(response: 0.005).result, false)
    }

    func testFlashRequestsSequence() {
        let f = FlashChallenge(sequence: [.green, .red, .blue])
        var requests: [FlashRequest] = []
        var t = 0.0
        while f.result == nil && t < 10 {
            if let r = f.process(sample: SIMD3(0, 0, 0), time: t) { requests.append(r) }
            t += 0.05
        }
        XCTAssertEqual(requests, [.white, .color(.green), .white, .color(.red), .white, .color(.blue), .white, .done])
    }
}

final class BlinkTests: XCTestCase {
    private func face(eye: Double) -> FaceSummary {
        FaceSummary(faceCount: 1, boundingBox: CGRect(x: 0.4, y: 0.3, width: 0.3, height: 0.4), yaw: 0, eyeOpenness: eye)
    }

    func testSlowDeliberateBlinkPasses() {
        let s = LivenessSession(steps: [.blink], yawSignForUserLeft: 1)
        var t = 0.0
        for _ in 0..<10 { s.process(face(eye: 0.2), time: t); t += 0.1 }
        for _ in 0..<12 { s.process(face(eye: 0.04), time: t); t += 0.1 }   // 1,2 s de olhos fechados
        s.process(face(eye: 0.2), time: t)
        XCTAssertEqual(s.state, .passed)
    }

    func testAdaptsWhenCalibratedWithWideEyes() {
        // Calibrou de olhos muito abertos; depois relaxa. Um piscar parcial deve contar
        // relativamente à abertura recente, não à da calibração.
        let s = LivenessSession(steps: [.blink], yawSignForUserLeft: 1)
        var t = 0.0
        for _ in 0..<10 { s.process(face(eye: 0.30), time: t); t += 0.1 }
        for _ in 0..<20 { s.process(face(eye: 0.22), time: t); t += 0.1 }
        s.process(face(eye: 0.12), time: t); t += 0.1
        s.process(face(eye: 0.12), time: t); t += 0.1
        s.process(face(eye: 0.22), time: t)
        XCTAssertEqual(s.state, .passed)
    }

    func testNoBlinkWithSteadyEyes() {
        let s = LivenessSession(steps: [.blink], yawSignForUserLeft: 1)
        var t = 0.0
        for i in 0..<60 { s.process(face(eye: 0.2 + (i % 2 == 0 ? 0.01 : -0.01)), time: t); t += 0.1 }
        XCTAssertNotEqual(s.state, .passed)
    }
}

final class AgentChannelTests: XCTestCase {
    func testRoundTripAndPeerUID() throws {
        let path = "/private/var/tmp/com.facelogin.test.\(getpid()).sock"
        let server = try LineSocketServer(path: path, mode: 0o600)
        let done = expectation(description: "servidor")
        Thread.detachNewThread {
            let c = try! server.accept()
            XCTAssertEqual(c.peerUID(), getuid())
            let line = try! c.readLine(timeout: 2)!
            let req = try! JSONDecoder().decode(AgentRequest.self, from: line)
            XCTAssertEqual(req.cmd, "verify")
            try! c.send(AgentEvent(kind: .flash, flash: FlashRequest.color(.blue).wire))
            try! c.send(AgentEvent(kind: .result, ok: true, embeddings: [[0.5, -1]], embedder: "x"))
            c.close()
            done.fulfill()
        }
        let client = try LineSocket.connect(path: path)
        try client.send(AgentRequest(cmd: "verify", username: "u"))
        let e1 = try JSONDecoder().decode(AgentEvent.self, from: try XCTUnwrap(client.readLine(timeout: 2)))
        XCTAssertEqual(e1.flash.flatMap(FlashRequest.init(wire:))?.wire, "blue")
        let e2 = try JSONDecoder().decode(AgentEvent.self, from: try XCTUnwrap(client.readLine(timeout: 2)))
        XCTAssertEqual(e2.ok, true)
        XCTAssertEqual(e2.embeddings, [[0.5, -1]])
        XCTAssertNil(try client.readLine(timeout: 2))
        wait(for: [done], timeout: 3)
    }
}
