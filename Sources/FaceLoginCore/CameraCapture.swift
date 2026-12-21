import AVFoundation
import CoreVideo

/// Captura de vídeo da câmara, entregando frames BGRA numa fila própria.
public final class CameraCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    public enum CameraError: LocalizedError {
        case notAuthorized, noCamera, configurationFailed(String)
        public var errorDescription: String? {
            switch self {
            case .notAuthorized: return "Sem permissão para usar a câmara."
            case .noCamera: return "Câmara integrada não encontrada."
            case .configurationFailed(let why): return "Não foi possível iniciar a câmara: \(why)"
            }
        }
    }

    public let session = AVCaptureSession()
    public let queue = DispatchQueue(label: "com.facelogin.camera")
    /// Chamado na fila `queue` com cada frame e o tempo em segundos.
    public var onFrame: ((CVPixelBuffer, TimeInterval) -> Void)?
    public private(set) var deviceName: String?
    private let requireBuiltIn: Bool

    public init(requireBuiltIn: Bool) {
        self.requireBuiltIn = requireBuiltIn
        super.init()
    }

    public static func findDevice(requireBuiltIn: Bool) -> AVCaptureDevice? {
        let builtIn = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera],
                                                       mediaType: .video, position: .unspecified).devices
        if let device = builtIn.first { return device }
        return requireBuiltIn ? nil : AVCaptureDevice.default(for: .video)
    }

    public func start() throws {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .denied, .restricted: throw CameraError.notAuthorized
        default: break
        }
        guard let device = Self.findDevice(requireBuiltIn: requireBuiltIn) else { throw CameraError.noCamera }
        deviceName = device.localizedName

        session.beginConfiguration()
        // 720p: os olhos ficam com mais pixels, o que melhora a deteção do piscar
        if session.canSetSessionPreset(.hd1280x720) {
            session.sessionPreset = .hd1280x720
        } else if session.canSetSessionPreset(.vga640x480) {
            session.sessionPreset = .vga640x480
        }
        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else { throw CameraError.configurationFailed("entrada inválida") }
            session.addInput(input)
        } catch let error as CameraError {
            session.commitConfiguration(); throw error
        } catch {
            session.commitConfiguration(); throw CameraError.configurationFailed(error.localizedDescription)
        }
        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            throw CameraError.configurationFailed("saída inválida")
        }
        session.addOutput(output)
        session.commitConfiguration()
        queue.async { [session] in session.startRunning() }
    }

    public func stop() {
        onFrame = nil
        queue.async { [session] in
            if session.isRunning { session.stopRunning() }
        }
    }

    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                              from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let t = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        onFrame?(pb, t.isFinite ? t : ProcessInfo.processInfo.systemUptime)
    }
}

/// Medição rápida da luminosidade média de um frame BGRA (0 = preto, 1 = branco).
public enum FrameBrightness {
    public static func meanLuma(_ pb: CVPixelBuffer, step: Int = 8) -> Double {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_32BGRA,
              let base = CVPixelBufferGetBaseAddress(pb) else { return 0.5 }
        let width = CVPixelBufferGetWidth(pb), height = CVPixelBufferGetHeight(pb)
        let rowBytes = CVPixelBufferGetBytesPerRow(pb)
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        var sum = 0.0, n = 0.0
        var y = 0
        while y < height {
            var x = 0
            let row = ptr + y * rowBytes
            while x < width {
                let p = row + x * 4
                sum += 0.0722 * Double(p[0]) + 0.7152 * Double(p[1]) + 0.2126 * Double(p[2])
                n += 1
                x += step
            }
            y += step
        }
        return n > 0 ? sum / (n * 255) : 0.5
    }
}

/// Deteta escuridão com histerese temporal: só "escuro" após `holdSeconds` seguidos abaixo do limite.
public final class LowLightDetector {
    public let threshold: Double
    public let holdSeconds: Double
    private var darkSince: TimeInterval?
    public private(set) var smoothedLuma: Double?

    public init(threshold: Double, holdSeconds: Double = 0.4) {
        self.threshold = threshold
        self.holdSeconds = holdSeconds
    }

    /// Devolve true quando a imagem esteve escura durante tempo suficiente.
    public func update(luma: Double, time: TimeInterval) -> Bool {
        let s = smoothedLuma.map { $0 * 0.7 + luma * 0.3 } ?? luma
        smoothedLuma = s
        if s < threshold {
            if darkSince == nil { darkSince = time }
            return time - (darkSince ?? time) >= holdSeconds
        }
        darkSince = nil
        return false
    }
}

/// Mostra a pré-visualização como um espelho, sem depender do espelhamento automático
/// (que no Mac varia conforme a câmara e podia somar-se ao nosso e desfazer o efeito).
public enum PreviewMirror {
    public static func apply(to layer: AVCaptureVideoPreviewLayer) {
        if let connection = layer.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        } else {
            layer.setAffineTransform(CGAffineTransform(scaleX: -1, y: 1))
        }
    }
}
