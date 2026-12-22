import AppKit
import FaceLoginCore

/// Registo de uma aparência, estilo Face ID: (1.ª vez) calibrar a direção → rodar a cabeça em círculo
/// (centro + 8 setores) → desafio de presença.
final class EnrollmentModel: ObservableObject {
    enum Phase: Equatable { case idle, capturing, calibrating, liveness, done(String), failed(String) }

    @Published var phase: Phase = .idle
    @Published var progress = 0.0
    @Published var instruction = ""
    @Published var name = "Normal"

    /// Progresso de cada setor (0 = esquerda do utilizador, 2 = cima, 4 = direita, 6 = baixo).
    @Published var sectors = [Double](repeating: 0, count: 8)

    static let sectorNames = ["esquerda", "cima à esquerda", "cima", "cima à direita",
                              "direita", "baixo à direita", "baixo", "baixo à esquerda"]
    let centreTarget = 6
    let perSector = 2
    private let engine = FaceEngine.shared
    private let light = RingLight()

    // Fila da câmara
    private var qPhase: Phase = .idle
    private var samples: [[Float]] = []           // de frente
    private var angled: [[[Float]]] = Array(repeating: [], count: 8)
    private var captureStart: TimeInterval?
    private var last: TimeInterval = 0
    private var calibrator = DirectionCalibrator()
    private var liveness: LivenessSession?
    private var yawSign: Double?
    private var firstTime = true
    private var lastSeen: TimeInterval?           // última vez que se viu um rosto
    private var run = 0                           // identifica o registo atual (thread principal)
    /// Sem rosto durante este tempo, desiste e larga a câmara.
    static let noFaceLimit: TimeInterval = 20
    /// Limite para o registo inteiro.
    static let totalLimit: TimeInterval = 150
    private var lowLight = LowLightDetector(threshold: 0.22)

    var running: Bool { running(phase) }
    private func running(_ p: Phase) -> Bool { [.capturing, .calibrating, .liveness].contains(p) }

    func begin() {
        guard !running else { return }
        firstTime = !ProfileStore.shared.isEnrolled
        if name.trimmingCharacters(in: .whitespaces).isEmpty { name = firstTime ? "Normal" : "Aparência \((ProfileStore.shared.profile?.appearances.count ?? 0) + 1)" }
        lastSeen = nil; run += 1
        samples = []; last = 0; calibrator = DirectionCalibrator(); liveness = nil
        yawSign = firstTime ? nil : ProfileStore.shared.profile?.yawSignForUserLeft
        angled = Array(repeating: [], count: 8); captureStart = nil; sectors = Array(repeating: 0, count: 8)
        lowLight = LowLightDetector(threshold: 0.22)
        qPhase = firstTime ? .calibrating : .capturing
        progress = 0
        guard FaceEngine.cameraAuthorized || AVAuthorization.request() else {
            phase = .failed("Sem acesso à câmara. Ativa em Definições do Sistema › Privacidade › Câmara.")
            return
        }
        guard engine.begin({ [weak self] pb, face, t in self?.frame(pb, face, t) }) else {
            phase = .failed("A câmara está ocupada. Tenta daqui a pouco.")
            return
        }
        instruction = firstTime ? "Olha em frente" : "Olha de frente para a câmara"
        phase = qPhase
        let current = run
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.totalLimit) { [weak self] in
            guard let self, self.run == current, self.running else { return }
            self.cancel()
            self.phase = .failed("O registo demorou demasiado. Tenta de novo.")
        }
    }

    func cancel() {
        engine.end()
        lightOff()
        phase = .idle
    }

    /// A janela de definições sobe para cima da luz, que fica logo atrás dela.
    private var settingsWindow: NSWindow? { NSApp.windows.first { $0.isVisible && $0.canBecomeMain } }

    private func lightOn() {
        guard !light.isOn else { return }
        let w = settingsWindow
        w?.level = .floating
        light.turnOn(belowLevel: .floating, belowWindow: w)
    }

    private func lightOff() {
        light.turnOff()
        settingsWindow?.level = .normal
    }

    private func publish(_ p: Phase? = nil, _ text: String? = nil, progress pr: Double? = nil) {
        if let p { qPhase = p }
        DispatchQueue.main.async {
            if let p { self.phase = p }
            if let text { self.instruction = text }
            if let pr { self.progress = pr }
        }
    }

    private func frame(_ pb: CVPixelBuffer, _ face: FaceSummary?, _ t: TimeInterval) {
        if lowLight.update(luma: FrameBrightness.meanLuma(pb), time: t) {
            DispatchQueue.main.async { self.lightOn() }
        }
        if face != nil || lastSeen == nil { lastSeen = t }
        if running(qPhase), t - (lastSeen ?? t) > Self.noFaceLimit {
            engine.end()
            publish(.failed("Não vi nenhum rosto. Tenta de novo."))
            DispatchQueue.main.async { self.lightOff() }
            return
        }
        switch qPhase {
        case .capturing:
            guard let face, face.faceCount == 1, abs(face.pitch) < 0.6,
                  (face.eyeOpenness ?? 0) > 0.1, face.boundingBox.width > 0.12 else {
                if face == nil { publish(nil, "Não vejo nenhum rosto") }
                else if (face?.faceCount ?? 0) > 1 { publish(nil, "Só uma pessoa em frente à câmara") }
                else { publish(nil, "Aproxima-te um pouco da câmara") }
                return
            }
            if captureStart == nil { captureStart = t }
            // Direção da cabeça: x = esquerda do utilizador, y = cima (pitch do Vision é positivo para baixo).
            let x = face.yaw * (yawSign ?? 1) / 0.30, y = -face.pitch / 0.22
            let r = hypot(x, y)
            var sector: Int? = nil
            if r >= 1 {
                let a = atan2(y, x) < 0 ? atan2(y, x) + 2 * .pi : atan2(y, x)
                sector = Int((a / (.pi / 4)).rounded()) % 8
            }
            let wantCentre = samples.count < centreTarget
            let useful = (r < 0.5 && wantCentre) || (sector.map { angled[$0].count < perSector } ?? false)
            if useful, t - last > 0.15, let v = try? engine.embedder.embedding(pixelBuffer: pb, face: face) {
                last = t
                if let sector { angled[sector].append(v) } else { samples.append(v) }
            }
            let done = angled.map { Double(min($0.count, perSector)) / Double(perSector) }
            let doneSectors = done.filter { $0 >= 1 }.count
            let need = firstTime ? 8 : 4            // aparência alternativa: registo rápido
            let elapsed = t - (captureStart ?? t)
            let total = Double(min(samples.count, centreTarget)) + done.reduce(0, +) * Double(perSector)
            let pr = total / Double(centreTarget + 8 * perSector)
            DispatchQueue.main.async { self.sectors = done }
            if samples.count >= centreTarget && (doneSectors >= need || (elapsed > 40 && doneSectors >= 5)) {
                liveness = LivenessSession(steps: LivenessSession.singleRandomStep(), yawSignForUserLeft: yawSign ?? 1)
                publish(.liveness, "Agora prova que és tu", progress: 1)
            } else if elapsed > 60 {
                engine.end()
                publish(.failed("Não consegui ver todos os ângulos. Tenta com mais luz e roda mais devagar."))
                DispatchQueue.main.async { self.lightOff() }
            } else if wantCentre {
                publish(nil, "Olha de frente para a câmara", progress: pr)
            } else if let missing = done.firstIndex(where: { $0 < 1 }) {
                publish(nil, "Roda a cabeça devagar em círculo… falta: \(Self.sectorNames[missing])", progress: pr)
            }

        case .calibrating:
            calibrator.process(yaw: face?.faceCount == 1 ? face?.yaw : nil, time: t)
            if let sign = calibrator.result {
                yawSign = sign
                publish(.capturing, "Olha de frente para a câmara")
            } else {
                publish(nil, calibrator.instruction)
            }

        case .liveness:
            guard let session = liveness else { return }
            session.process(face, time: t)
            switch session.state {
            case .passed:
                qPhase = .idle
                let captured = samples, angles = angled.flatMap { $0 }, sign = firstTime ? yawSign : nil
                let name = self.name, id = engine.embedder.identifier
                engine.end()
                DispatchQueue.main.async {
                    self.lightOff()
                    ProfileStore.shared.add(Appearance(name: name, templates: captured, angleTemplates: angles), embedderID: id, yawSign: sign)
                    self.phase = .done("Aparência «\(name)» guardada.")
                    self.name = ""
                }
            case .failed(let m):
                liveness = LivenessSession(steps: LivenessSession.singleRandomStep(), yawSignForUserLeft: session.yawSignForUserLeft)
                publish(nil, m + " — outra vez…")
            default:
                publish(nil, session.prompt)
            }
        default:
            break
        }
    }
}

enum AVAuthorization {
    /// Pede o acesso à câmara (bloqueia até o utilizador responder; só usar na thread principal antes de ligar).
    static func request() -> Bool {
        let sem = DispatchSemaphore(value: 0)
        var ok = false
        AVCaptureDeviceShim.requestAccess { ok = $0; sem.signal() }
        while sem.wait(timeout: .now() + 0.05) == .timedOut {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return ok
    }
}

import AVFoundation
enum AVCaptureDeviceShim {
    static func requestAccess(_ done: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .video, completionHandler: done)
    }
}
