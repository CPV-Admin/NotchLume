import Foundation
import Vision
import CoreML
import CoreImage
import CoreVideo

public enum EmbedderError: LocalizedError {
    case cropFailed, noResult, badModel(String)
    public var errorDescription: String? {
        switch self {
        case .cropFailed: return "Não foi possível recortar o rosto."
        case .noResult: return "O modelo não devolveu resultado."
        case .badModel(let why): return "Modelo facial inválido: \(why)"
        }
    }
}

/// Converte um rosto num vetor numérico ("embedding") comparável.
public protocol FaceEmbedder: AnyObject {
    var identifier: String { get }
    func embedding(pixelBuffer: CVPixelBuffer, face: FaceSummary) throws -> [Float]
}

public enum FaceCropper {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    /// Recorta o rosto, endireita-o pela linha dos olhos e redimensiona para um quadrado.
    public static func alignedCrop(_ pb: CVPixelBuffer, face: FaceSummary, outputSize: CGFloat, margin: CGFloat) -> CGImage? {
        let image = CIImage(cvPixelBuffer: pb)
        let extent = image.extent
        let rect = VNImageRectForNormalizedRect(face.boundingBox, Int(extent.width), Int(extent.height))
        guard rect.width > 8, rect.height > 8 else { return nil }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let side = max(rect.width, rect.height) * margin
        let scale = outputSize / side
        var t = CGAffineTransform(translationX: -center.x, y: -center.y)
        t = t.concatenating(CGAffineTransform(rotationAngle: CGFloat(-face.eyeLineAngle)))
        t = t.concatenating(CGAffineTransform(scaleX: scale, y: scale))
        t = t.concatenating(CGAffineTransform(translationX: outputSize / 2, y: outputSize / 2))
        let out = image.clampedToExtent().transformed(by: t)
        return context.createCGImage(out, from: CGRect(x: 0, y: 0, width: outputSize, height: outputSize))
    }
}

/// Usa o "feature print" genérico do Vision sobre o rosto alinhado.
/// Funciona sem modelos extra, mas distingue pessoas pior do que um modelo facial dedicado.
public final class FeaturePrintEmbedder: FaceEmbedder {
    public let identifier: String
    private let revision: Int

    public init() {
        if #available(macOS 14.0, *) {
            revision = VNGenerateImageFeaturePrintRequestRevision2
        } else {
            revision = VNGenerateImageFeaturePrintRequestRevision1
        }
        identifier = "vision-featureprint-r\(revision)"
    }

    public func embedding(pixelBuffer: CVPixelBuffer, face: FaceSummary) throws -> [Float] {
        guard let crop = FaceCropper.alignedCrop(pixelBuffer, face: face, outputSize: 224, margin: 1.15) else {
            throw EmbedderError.cropFailed
        }
        let request = VNGenerateImageFeaturePrintRequest()
        request.revision = revision
        request.imageCropAndScaleOption = .scaleFill
        try VNImageRequestHandler(cgImage: crop, options: [:]).perform([request])
        guard let obs = request.results?.first else { throw EmbedderError.noResult }
        return FaceMatcher.normalized(obs.floatVector())
    }
}

extension VNFeaturePrintObservation {
    func floatVector() -> [Float] {
        let n = elementCount
        return data.withUnsafeBytes { raw -> [Float] in
            switch elementType {
            case .double: return Array(raw.bindMemory(to: Double.self).prefix(n)).map { Float($0) }
            default: return Array(raw.bindMemory(to: Float.self).prefix(n))
            }
        }
    }
}

/// Usa um modelo Core ML de reconhecimento facial (entrada: imagem do rosto; saída: vetor).
public final class CoreMLEmbedder: FaceEmbedder {
    public let identifier: String
    private let model: MLModel
    private let inputName: String
    private let constraint: MLImageConstraint
    private let outputName: String

    public init(compiledModelURL: URL) throws {
        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndNeuralEngine
        model = try MLModel(contentsOf: compiledModelURL, configuration: config)
        let desc = model.modelDescription
        guard let input = desc.inputDescriptionsByName.first(where: { $0.value.type == .image }),
              let c = input.value.imageConstraint else {
            throw EmbedderError.badModel("sem entrada de imagem")
        }
        guard let output = desc.outputDescriptionsByName.first(where: { $0.value.type == .multiArray }) else {
            throw EmbedderError.badModel("sem saída multiArray")
        }
        inputName = input.key; constraint = c; outputName = output.key
        let attrs = (try? FileManager.default.attributesOfItem(atPath: compiledModelURL.path)) ?? [:]
        let stamp = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        identifier = "coreml-\(compiledModelURL.deletingPathExtension().lastPathComponent)-\(Int(stamp))"
    }

    public func embedding(pixelBuffer: CVPixelBuffer, face: FaceSummary) throws -> [Float] {
        guard let crop = FaceCropper.alignedCrop(pixelBuffer, face: face,
                                                 outputSize: CGFloat(max(constraint.pixelsWide, 64)), margin: 1.0) else {
            throw EmbedderError.cropFailed
        }
        let value = try MLFeatureValue(cgImage: crop, constraint: constraint, options: nil)
        let provider = try MLDictionaryFeatureProvider(dictionary: [inputName: value])
        let out = try model.prediction(from: provider)
        guard let array = out.featureValue(for: outputName)?.multiArrayValue else { throw EmbedderError.noResult }
        var v = [Float](repeating: 0, count: array.count)
        for i in 0..<array.count { v[i] = array[i].floatValue }
        return FaceMatcher.normalized(v)
    }
}

public enum EmbedderFactory {
    /// Modelo Core ML se estiver instalado, caso contrário o feature print do Vision.
    public static func makeDefault() -> FaceEmbedder {
        if FileManager.default.fileExists(atPath: FaceLoginPaths.faceModel.path),
           let ml = try? CoreMLEmbedder(compiledModelURL: FaceLoginPaths.faceModel) {
            return ml
        }
        return FeaturePrintEmbedder()
    }

    /// O mesmo tipo de embedder usado no registo (os vetores só são comparáveis entre o mesmo modelo).
    public static func make(identifier: String) -> FaceEmbedder? {
        let def = makeDefault()
        if def.identifier == identifier { return def }
        let fp = FeaturePrintEmbedder()
        return fp.identifier == identifier ? fp : nil
    }
}
