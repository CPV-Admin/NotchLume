import AppKit
import AVFoundation
import os
import FaceLoginCore

let log = Logger(subsystem: "com.facenotch", category: "app")

enum VerifyResult {
    case success
    case failure(String)
    case cancelled
}

/// Dono da câmara. Faz uma coisa de cada vez: verificação, registo ou amostra de presença.
final class FaceEngine: ObservableObject {
    static let shared = FaceEngine()

    let embedder: FaceEmbedder = EmbedderFactory.makeDefault()
    /// Uma CameraCapture nova por utilização (não se pode reconfigurar a mesma sessão).
    private(set) var camera = CameraCapture(requireBuiltIn: true)
    private let analyzer = FaceAnalyzer()
    /// Sessão atual, para a pré-visualização no notch e no registo.
    @Published private(set) var session: AVCaptureSession?

    /// Há algo a usar a câmara (thread principal).
    @Published private(set) var busy = false
    /// A câmara está ligada (para a pré-visualização).
    @Published private(set) var running = false

    /// Chamado na fila da câmara.
    private var handler: ((CVPixelBuffer, FaceSummary?, TimeInterval) -> Void)?

    private init() {}

    /// Carrega os modelos do Vision e do embedder antes da 1.ª verificação
    /// (a primeira execução na Neural Engine demora ~1 s).
    func prewarm() {
        DispatchQueue.global(qos: .utility).async { [self] in
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, 640, 480, kCVPixelFormatType_32BGRA, nil, &pb)
            guard let pb else { return }
            let t0 = Date()
            _ = try? analyzer.analyze(pb)
            let fake = FaceSummary(faceCount: 1, boundingBox: CGRect(x: 0.3, y: 0.3, width: 0.4, height: 0.4),
                                   yaw: 0, eyeOpenness: 0.3)
            _ = try? embedder.embedding(pixelBuffer: pb, face: fake)
            log.notice("Modelos pré-carregados em \(Date().timeIntervalSince(t0), format: .fixed(precision: 2)) s")
        }
    }

    static var cameraAuthorized: Bool { AVCaptureDevice.authorizationStatus(for: .video) == .authorized }

    /// Liga a câmara com um handler. false se estiver ocupada ou falhar.
    @discardableResult
    func begin(_ h: @escaping (CVPixelBuffer, FaceSummary?, TimeInterval) -> Void) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !busy, Self.cameraAuthorized else { return false }
        let cam = CameraCapture(requireBuiltIn: true)
        handler = h
        cam.onFrame = { [weak self] pb, t in
            guard let self, let handler = self.handler else { return }
            let face = try? self.analyzer.analyze(pb)
            handler(pb, face, t)
        }
        do {
            try cam.start()
        } catch {
            log.error("Câmara: \(error.localizedDescription, privacy: .public)")
            handler = nil
            return false
        }
        camera = cam
        session = cam.session
        busy = true
        running = true
        return true
    }

    func end() {
        let stop = { [self] in
            handler = nil
            camera.stop()
            session = nil
            busy = false
            running = false
        }
        if Thread.isMainThread { stop() } else { DispatchQueue.main.async(execute: stop) }
    }
}

// MARK: - Verificação (rosto + prova de vida + anti-fotos/vídeos)

/// Uma verificação: desafio aleatório (piscar ou virar), flash de cores, mãos/ecrãs,
/// e comparação com as aparências registadas. Reporta progresso para o notch.
final class Verification {
    private let engine = FaceEngine.shared
    private let profile: FaceProfile
    private let config: FaceLoginConfig
    private let onProgress: (String) -> Void
    private let completion: (VerifyResult) -> Void
    private let light = ScreenLight()      // flash de cores (ecrã inteiro)
    private let ring = RingLight()         // luz no escuro (aro branco + brilho máximo)
    private var flashing = false           // thread principal
    private var lightLevel: NSWindow.Level

    // Fila da câmara
    private var check: PresenceCheck?
    private var lowLight: LowLightDetector
    private var embeddings: [[Float]] = []
    private var lastEmbed: TimeInterval = 0
    private var passedAt: TimeInterval?
    private var lastText = ""
    private var finished = false
    private var startedAt: TimeInterval?
    private var dim = false                // usou a luz de recurso → confiança média
    private var extraDone = false
    private var beganAt = Date()
    private var loggedFirst = false, loggedChallenge = false          // já pediu o segundo desafio

    init?(lightBelow level: NSWindow.Level, allowFlash: Bool = true, onProgress: @escaping (String) -> Void, completion: @escaping (VerifyResult) -> Void) {
        guard let p = ProfileStore.shared.profile, !p.appearances.isEmpty else { return nil }
        profile = p
        var cfg = Settings.shared.engineConfig
        if !allowFlash { cfg.flashChallenge = false }   // no ecrã bloqueado o flash não se vê
        config = cfg
        lightLevel = level
        lowLight = LowLightDetector(threshold: config.lowLightThreshold)
        self.onProgress = onProgress
        self.completion = completion
    }

    func start() -> Bool {
        guard FaceEngine.cameraAuthorized else {
            completion(.failure("Sem acesso à câmara. Ativa em Definições › Privacidade › Câmara."))
            return false
        }
        guard profile.embedderID == engine.embedder.identifier else {
            completion(.failure("O modelo facial mudou. Regista o rosto de novo."))
            return false
        }
        var params = LivenessParameters()
        params.timeout = config.livenessTimeout
        let c = PresenceCheck(liveness: LivenessSession(steps: LivenessSession.singleRandomStep(),
                                                        yawSignForUserLeft: profile.yawSignForUserLeft, params: params),
                              config: config)
        c.onFlash = { [weak self] r in DispatchQueue.main.async { self?.flash(r) } }
        check = c
        beganAt = Date()
        let ok = engine.begin { [weak self] pb, face, t in self?.frame(pb, face, t) }
        if !ok { completion(.failure("A câmara está ocupada.")) }
        // Os outros limites contam frames; se a câmara não der nenhum, isto evita ficar à espera para sempre.
        DispatchQueue.main.asyncAfter(deadline: .now() + config.livenessTimeout + 20) { [weak self] in
            self?.expire()
        }
        return ok
    }

    func cancel() {
        engine.camera.queue.async { [self] in finish(.cancelled) }
    }

    private func expire() {
        engine.camera.queue.async { [self] in finish(.failure("A câmara não respondeu.")) }
    }

    private func flash(_ r: FlashRequest) {
        log.info("Flash: \(r.wire, privacy: .public)")
        if case .done = r {} else { flashing = true; ring.hideRing() }
        switch r {
        case .white: light.show(nsColor: .white, belowLevel: lightLevel)
        case .color(let c): light.show(nsColor: ScreenLight.color(c), belowLevel: lightLevel)
        case .done: light.turnOff()
        }
        if case .color = r {
            // Diagnóstico: a janela da cor está mesmo no ecrã?
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
                let mine = list.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == getpid() }
                let desc = mine.map { "layer \($0[kCGWindowLayer as String] ?? "?") \(($0[kCGWindowBounds as String] as? [String: Any])?["Width"] ?? "?")x\(($0[kCGWindowBounds as String] as? [String: Any])?["Height"] ?? "?")" }
                log.info("Flash no ecrã: \(desc, privacy: .public)")
            }
        }
    }

    /// Fila da câmara.
    private func finish(_ r: VerifyResult) {
        guard !finished else { return }
        finished = true
        check = nil
        engine.end()
        DispatchQueue.main.async { [self] in
            light.turnOff()
            ring.turnOff()
            completion(r)
        }
    }

    private func say(_ s: String) {
        guard s != lastText else { return }
        lastText = s
        DispatchQueue.main.async { self.onProgress(s) }
    }

    private func frame(_ pb: CVPixelBuffer, _ face: FaceSummary?, _ t: TimeInterval) {
        guard !finished, let check else { return }
        if startedAt == nil { startedAt = t }
        if !loggedFirst { loggedFirst = true; log.notice("Tempo: 1.º frame \(Date().timeIntervalSince(self.beganAt), format: .fixed(precision: 2)) s") }
        if t - (startedAt ?? t) > config.livenessTimeout + 8 { return finish(.failure("Tempo esgotado.")) }

        if lowLight.update(luma: FrameBrightness.meanLuma(pb), time: t) {
            dim = true
            DispatchQueue.main.async { [self] in
                if !finished && !flashing { ring.turnOn(belowLevel: lightLevel) }
            }
        }

        let good = check.process(pb, face: face, time: t)
        // Com registo em círculo, frames ligeiramente de lado também servem (Mac de lado na secretária).
        let angledOK = profile.hasAngles && face.map { abs($0.yaw) < 0.55 && abs($0.pitch) < 0.5 && ($0.eyeOpenness ?? 0) > 0.1 } == true
        if good || angledOK, let face, embeddings.count < 12, t - lastEmbed > 0.15,
           let v = try? engine.embedder.embedding(pixelBuffer: pb, face: face) {
            embeddings.append(v)
            lastEmbed = t
        }

        switch check.status {
        case .inProgress(let m):
            if !loggedChallenge, case .performing = check.liveness.state {
                loggedChallenge = true
                log.notice("Tempo: desafio visível \(Date().timeIntervalSince(self.beganAt), format: .fixed(precision: 2)) s")
            }
            say(m)
        case .failed(let m):
            if let f = check.flash {
                log.info("Flash falhou: sequência \(f.sequence.map(\.name), privacy: .public) deltas \(f.deltas, privacy: .public)")
            }
            finish(.failure(m))
        case .passed:
            if passedAt == nil {
                passedAt = t
                let f = check.flash
                log.info("Presença ok. Flash: \(f == nil ? "não correu" : "resultado \(String(describing: f?.result)) deltas \(f?.deltas ?? [])", privacy: .public)")
            }
            if embeddings.count >= 3 {
                let score = FaceMatcher.score(probes: embeddings, templates: profile.allTemplates)
                let th = profile.threshold
                log.info("Distância \(score) (limite \(th)) luz fraca=\(self.dim)")
                // Modo adaptativo: confiança alta → um só desafio. Média (perto do limite ou luz fraca) → mais um.
                if score <= th, !extraDone, dim || score > th * 0.75 {
                    extraDone = true
                    var cfg = config; cfg.flashChallenge = false
                    var params = LivenessParameters(); params.timeout = config.livenessTimeout
                    let prev = check.liveness.steps.first
                    self.check = PresenceCheck(liveness: LivenessSession(steps: LivenessSession.singleRandomStep(excluding: prev),
                                                                         yawSignForUserLeft: profile.yawSignForUserLeft, params: params),
                                               config: cfg)
                    passedAt = nil
                    say("Quase… mais um desafio")
                    return
                }
                finish(score <= th ? .success : .failure("Rosto não reconhecido."))
            } else if t - (passedAt ?? t) > 3 {
                finish(.failure("Não consegui ver o rosto de frente."))
            } else {
                say("Olha de frente…")
            }
        }
    }
}

// MARK: - Amostra rápida de presença

struct PresenceSample {
    var maxFaces = 0
    var ownerSeen = false
    var anyFace: Bool { maxFaces > 0 }
}

extension FaceEngine {
    /// Liga a câmara ~1,5 s e diz quantos rostos viu e se o dono estava lá.
    func sample(duration: TimeInterval = 1.5, completion: @escaping (PresenceSample?) -> Void) {
        let profile = ProfileStore.shared.profile
        var result = PresenceSample()
        var start: TimeInterval?
        var done = false
        var lastEmbed: TimeInterval = 0
        let ok = begin { [weak self] pb, face, t in
            guard let self, !done else { return }
            if start == nil { start = t }
            result.maxFaces = max(result.maxFaces, face?.totalFaces ?? 0)
            if let face, let profile, !result.ownerSeen, t - lastEmbed > 0.25,
               let v = try? self.embedder.embedding(pixelBuffer: pb, face: face) {
                lastEmbed = t
                if FaceMatcher.bestDistance(v, templates: profile.allTemplates) <= profile.threshold * 1.3 {
                    result.ownerSeen = true
                }
            }
            if t - (start ?? t) >= duration {
                done = true
                self.end()
                DispatchQueue.main.async { completion(result) }
            }
        }
        if !ok { completion(nil) }
    }
}
