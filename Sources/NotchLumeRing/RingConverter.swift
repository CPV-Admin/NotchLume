import AppKit
import AVFoundation
import CoreImage
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

public struct RingError: LocalizedError, Equatable {
    public let errorDescription: String?
    public init(_ text: String) { errorDescription = text }
}

/// Converte e transforma ficheiros neste Mac. Nunca mexe no original: o resultado é sempre um ficheiro novo ao lado.
public enum RingConverter {

    // MARK: Converter

    public static func convert(_ url: URL, to format: String) async throws -> URL {
        let kind = RingKind.of(url)
        guard kind.formats.contains(format) else { throw RingError("Não sei converter \(url.lastPathComponent) para \(format.uppercased())") }
        if RingFormats.canonical(url.pathExtension) == format { throw RingError("\(url.lastPathComponent) já é \(format.uppercased())") }
        switch kind {
        case .image: return try write(url, ext: format) { try image(url, to: $0, format: format, quality: 0.9, maxSide: nil) }
        case .video:
            if format == "gif" { return try await write(url, ext: "gif") { try await gif(url, to: $0) } }
            return try await write(url, ext: format) { try await video(url, to: $0, format: format) }
        case .audio: return try write(url, ext: format) { try audio(url, to: $0, format: format, bitrate: 192_000) }
        case .pdf: return try pdf(url, to: format)
        case .document: return try await document(url, to: format)
        case .files, .starter: throw RingError("Formato sem conversão")
        }
    }

    // MARK: Entregar o resultado

    /// Escreve num sítio temporário e só no fim põe o resultado ao lado do original, com um nome livre.
    static func write(_ source: URL, ext: String, suffix: String = "", _ body: (URL) throws -> Void) throws -> URL {
        let temp = try temporary(ext)
        defer { try? FileManager.default.removeItem(at: temp.deletingLastPathComponent()) }
        try body(temp)
        return try deliver(temp, beside: source, name: baseName(source) + suffix, ext: ext)
    }

    static func write(_ source: URL, ext: String, suffix: String = "", _ body: (URL) async throws -> Void) async throws -> URL {
        let temp = try temporary(ext)
        defer { try? FileManager.default.removeItem(at: temp.deletingLastPathComponent()) }
        try await body(temp)
        return try deliver(temp, beside: source, name: baseName(source) + suffix, ext: ext)
    }

    private static func baseName(_ url: URL) -> String { url.deletingPathExtension().lastPathComponent }

    private static func temporary(_ ext: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("anel-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(ext.isEmpty ? "saida" : "saida." + ext)
    }

    /// Pasta do original; se não se puder escrever lá (ou for temporária), as Transferências.
    static func folder(for source: URL) -> URL {
        let own = source.deletingLastPathComponent()
        let path = own.resolvingSymlinksInPath().path
        let temp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        let isTemporary = path.hasPrefix(temp) && !path.contains("anel-testes")
        if !isTemporary, FileManager.default.isWritableFile(atPath: own.path) { return own }
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? own
    }

    static func deliver(_ temp: URL, beside source: URL, name: String, ext: String) throws -> URL {
        guard FileManager.default.fileExists(atPath: temp.path) else { throw RingError("A conversão não criou nenhum ficheiro") }
        do { return try place(temp, in: folder(for: source), name: name, ext: ext) } catch let error as CocoaError where error.code == .fileWriteNoPermission || error.code == .fileWriteVolumeReadOnly {
            // Pasta protegida (a pessoa não deixou a app mexer na Secretária, por exemplo): vai para as Transferências.
            guard let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { throw error }
            return try place(temp, in: downloads, name: name, ext: ext)
        }
    }

    static func place(_ temp: URL, in dir: URL, name: String, ext: String) throws -> URL {
        for n in 1...999 {
            let file = name + (n == 1 ? "" : " \(n)") + (ext.isEmpty ? "" : "." + ext)
            let target = dir.appendingPathComponent(file)
            if FileManager.default.fileExists(atPath: target.path) { continue }
            do {
                // `moveItem` falha se o destino já existir: nunca escreve por cima.
                try FileManager.default.moveItem(at: temp, to: target)
                return target
            } catch CocoaError.fileWriteFileExists { continue }
        }
        throw RingError("Já há demasiados ficheiros com o nome \(name)")
    }

    // MARK: Imagens

    static func image(_ url: URL, to out: URL, format: String, quality: Double, maxSide: Int?) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
        else { throw RingError("Não consegui ler \(url.lastPathComponent)") }
        // A miniatura em tamanho real já vem com a rotação da fotografia aplicada.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(maxSide ?? .max, max(w, h)),
        ]
        guard var picture = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw RingError("Não consegui abrir \(url.lastPathComponent)") }
        if format == "jpg", hasAlpha(picture) { picture = try flattened(picture) }
        try save(picture, to: out, format: format, quality: quality)
    }

    static func save(_ picture: CGImage, to out: URL, format: String, quality: Double) throws {
        let types: [String: String] = ["jpg": "public.jpeg", "png": "public.png", "heic": "public.heic",
                                       "tiff": "public.tiff", "avif": "public.avif", "pdf": "com.adobe.pdf"]
        guard let type = types[format],
              let destination = CGImageDestinationCreateWithURL(out as CFURL, type as CFString, 1, nil)
        else { throw RingError("Este Mac não grava \(format.uppercased())") }
        CGImageDestinationAddImage(destination, picture, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw RingError("Não consegui gravar em \(format.uppercased())") }
    }

    static func hasAlpha(_ picture: CGImage) -> Bool {
        ![.none, .noneSkipFirst, .noneSkipLast].contains(picture.alphaInfo)
    }

    private static func flattened(_ picture: CGImage) throws -> CGImage {
        let space = picture.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let c = CGContext(data: nil, width: picture.width, height: picture.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw RingError("Imagem demasiado grande") }
        let rect = CGRect(x: 0, y: 0, width: picture.width, height: picture.height)
        c.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        c.fill(rect)
        c.draw(picture, in: rect)
        guard let result = c.makeImage() else { throw RingError("Não consegui preparar a imagem") }
        return result
    }

    public static func resize(_ url: URL, maxSide: Int) async throws -> URL {
        let own = RingFormats.canonical(url.pathExtension)
        let format = ["jpg", "png", "heic", "tiff", "avif"].contains(own) ? own : "png"
        return try write(url, ext: format, suffix: " (\(maxSide))") {
            try image(url, to: $0, format: format, quality: 0.9, maxSide: max(16, maxSide))
        }
    }

    public static func removeBackground(_ url: URL) async throws -> URL {
        try write(url, ext: "png", suffix: " sem fundo") { out in
            let handler = VNImageRequestHandler(url: url)
            let request = VNGenerateForegroundInstanceMaskRequest()
            try handler.perform([request])
            guard let result = request.results?.first, !result.allInstances.isEmpty
            else { throw RingError("Não encontrei ninguém nem nada em destaque nesta imagem") }
            let buffer = try result.generateMaskedImage(ofInstances: result.allInstances, from: handler, croppedToInstancesExtent: false)
            let picture = CIImage(cvPixelBuffer: buffer)
            guard let cg = CIContext().createCGImage(picture, from: picture.extent) else { throw RingError("Não consegui recortar a imagem") }
            try save(cg, to: out, format: "png", quality: 1)
        }
    }

    // MARK: Comprimir

    /// Versão mais pequena. Se não ficar mais pequena, diz isso em vez de deixar lá um ficheiro inútil.
    public static func compress(_ url: URL) async throws -> URL {
        let suffix = " (pequeno)"
        let result: URL
        switch RingKind.of(url) {
        case .image:
            let own = RingFormats.canonical(url.pathExtension)
            var format = own == "heic" || own == "avif" ? own : "jpg"
            if format == "jpg", let s = CGImageSourceCreateWithURL(url as CFURL, nil),
               let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any], p[kCGImagePropertyHasAlpha] as? Bool == true {
                format = "heic" // mantém a transparência
            }
            result = try write(url, ext: format, suffix: suffix) { try image(url, to: $0, format: format, quality: 0.6, maxSide: 2560) }
        case .video:
            result = try await write(url, ext: "mp4", suffix: suffix) {
                try await export(AVURLAsset(url: url), preset: AVAssetExportPreset1280x720, to: $0, type: .mp4)
            }
        case .audio: result = try write(url, ext: "m4a", suffix: suffix) { try audio(url, to: $0, format: "m4a", bitrate: 96_000) }
        case .pdf:
            result = try write(url, ext: "pdf", suffix: suffix) { out in
                let doc = try openPDF(url)
                guard doc.write(to: out, withOptions: [.saveImagesAsJPEGOption: true, .optimizeImagesForScreenOption: true])
                else { throw RingError("Não consegui gravar o PDF") }
            }
        default: throw RingError("Não sei comprimir \(url.lastPathComponent)")
        }
        if size(result) >= size(url) {
            try? FileManager.default.removeItem(at: result)
            throw RingError("\(url.lastPathComponent) já está pequeno")
        }
        return result
    }

    public static func size(_ url: URL) -> Int { (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0 }

    // MARK: Vídeo

    private static func video(_ url: URL, to out: URL, format: String) async throws {
        let asset = AVURLAsset(url: url)
        switch format {
        case "m4a":
            guard try await !asset.loadTracks(withMediaType: .audio).isEmpty else { throw RingError("\(url.lastPathComponent) não tem som") }
            try await export(asset, preset: AVAssetExportPresetAppleM4A, to: out, type: .m4a)
        case "mov":
            // Só troca de contentor: sem perda.
            do { try await export(asset, preset: AVAssetExportPresetPassthrough, to: out, type: .mov) }
            catch {
                try? FileManager.default.removeItem(at: out)
                try await export(asset, preset: AVAssetExportPresetHighestQuality, to: out, type: .mov)
            }
        default: try await export(asset, preset: AVAssetExportPresetHighestQuality, to: out, type: .mp4)
        }
    }

    static func export(_ asset: AVAsset, preset: String, to out: URL, type: AVFileType) async throws {
        guard let session = AVAssetExportSession(asset: asset, presetName: preset), session.supportedFileTypes.contains(type)
        else { throw RingError("Este vídeo não dá para converter neste Mac") }
        session.outputURL = out
        session.outputFileType = type
        session.shouldOptimizeForNetworkUse = true
        await session.export()
        guard session.status == .completed else { throw session.error ?? RingError("A conversão do vídeo falhou") }
    }

    /// GIF animado: até 20 segundos, 12 imagens por segundo e 640 px.
    private static func gif(_ url: URL, to out: URL) async throws {
        let asset = AVURLAsset(url: url)
        let seconds = min(20, try await asset.load(.duration).seconds)
        guard seconds.isFinite, seconds > 0 else { throw RingError("Não consegui ler \(url.lastPathComponent)") }
        let fps = 12.0, count = max(1, Int(seconds * fps))
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 30)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 30)
        guard let destination = CGImageDestinationCreateWithURL(out as CFURL, UTType.gif.identifier as CFString, count, nil)
        else { throw RingError("Não consegui criar o GIF") }
        CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let frame = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1 / fps]] as CFDictionary
        var last: CGImage?
        for i in 0..<count {
            let time = CMTime(seconds: Double(i) / fps, preferredTimescale: 600)
            if let picture = try? await generator.image(at: time).image { last = picture }
            if let last { CGImageDestinationAddImage(destination, last, frame) }
        }
        guard last != nil, CGImageDestinationFinalize(destination) else { throw RingError("Não consegui criar o GIF") }
    }

    public static func removeSound(_ url: URL) async throws -> URL {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw RingError("Não consegui ler \(url.lastPathComponent)") }
        let silent = AVMutableComposition()
        guard let copy = silent.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw RingError("Não consegui preparar o vídeo") }
        try copy.insertTimeRange(try await track.load(.timeRange), of: track, at: .zero)
        copy.preferredTransform = try await track.load(.preferredTransform)
        // A faixa só guarda uma referência fraca ao vídeo: tem de ficar vivo até ao fim da exportação.
        defer { withExtendedLifetime(asset) {} }
        return try await write(url, ext: "mov", suffix: " sem som") {
            try await export(silent, preset: AVAssetExportPresetPassthrough, to: $0, type: .mov)
        }
    }

    // MARK: Áudio

    private static func audio(_ url: URL, to out: URL, format: String, bitrate: Int) throws {
        let options: [String: [String]] = [
            "m4a": ["-f", "m4af", "-d", "aac", "-b", "\(bitrate)"], "wav": ["-f", "WAVE", "-d", "LEI16"],
            "aiff": ["-f", "AIFF", "-d", "BEI16"], "flac": ["-f", "flac", "-d", "flac"],
        ]
        guard let o = options[format] else { throw RingError("Este Mac não grava \(format.uppercased())") }
        do { try run("/usr/bin/afconvert", o + [url.path, out.path]) }
        catch {
            // Uma gravação de voz com poucos hertz não aceita débitos altos: deixa o codificador escolher.
            guard format == "m4a" else { throw error }
            try? FileManager.default.removeItem(at: out)
            try run("/usr/bin/afconvert", ["-f", "m4af", "-d", "aac", url.path, out.path])
        }
    }

    // MARK: PDF

    private static func openPDF(_ url: URL) throws -> PDFDocument {
        guard let doc = PDFDocument(url: url) else { throw RingError("Não consegui abrir \(url.lastPathComponent)") }
        guard !doc.isLocked else { throw RingError("\(url.lastPathComponent) tem palavra-passe") }
        return doc
    }

    /// Uma imagem por página (numa pasta, se forem várias) ou só o texto.
    private static func pdf(_ url: URL, to format: String) throws -> URL {
        let doc = try openPDF(url)
        if format == "txt" {
            guard let text = doc.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw RingError("Este PDF não tem texto: usa «Copiar texto»") }
            return try write(url, ext: "txt") { try text.write(to: $0, atomically: true, encoding: .utf8) }
        }
        if doc.pageCount == 1, let page = doc.page(at: 0) {
            return try write(url, ext: format) { try save(render(page), to: $0, format: format, quality: 0.9) }
        }
        return try write(url, ext: "", suffix: " (páginas)") { folder in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for i in 0..<doc.pageCount {
                try autoreleasepool {
                    guard let page = doc.page(at: i) else { return }
                    let name = String(format: "%03d", i + 1) + "." + format
                    try save(render(page), to: folder.appendingPathComponent(name), format: format, quality: 0.9)
                }
            }
        }
    }

    static func render(_ page: PDFPage, dpi: CGFloat = 200) throws -> CGImage {
        let box = page.bounds(for: .cropBox)
        let turned = page.rotation % 180 != 0
        let size = turned ? CGSize(width: box.height, height: box.width) : box.size
        let scale = min(dpi / 72, 8000 / max(size.width, size.height, 1))
        let w = max(1, Int(size.width * scale)), h = max(1, Int(size.height * scale))
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw RingError("Página demasiado grande") }
        c.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: c)
        guard let picture = c.makeImage() else { throw RingError("Não consegui desenhar a página") }
        return picture
    }

    public static func merge(_ urls: [URL]) async throws -> URL {
        guard urls.count > 1, let first = urls.first else { throw RingError("Arrasta dois ou mais PDF para os juntar") }
        let sorted = urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let all = PDFDocument()
        for url in sorted {
            let doc = try openPDF(url)
            for i in 0..<doc.pageCount {
                if let page = doc.page(at: i)?.copy() as? PDFPage { all.insert(page, at: all.pageCount) }
            }
        }
        return try write(sorted.first ?? first, ext: "pdf", suffix: " (junto)") {
            guard all.write(to: $0) else { throw RingError("Não consegui gravar o PDF") }
        }
    }

    public static func split(_ url: URL) async throws -> URL {
        let doc = try openPDF(url)
        guard doc.pageCount > 1 else { throw RingError("\(url.lastPathComponent) só tem uma página") }
        return try write(url, ext: "", suffix: " (separado)") { folder in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for i in 0..<doc.pageCount {
                guard let page = doc.page(at: i)?.copy() as? PDFPage else { continue }
                let one = PDFDocument()
                one.insert(page, at: 0)
                guard one.write(to: folder.appendingPathComponent(String(format: "%03d.pdf", i + 1))) else { throw RingError("Não consegui gravar as páginas") }
            }
        }
    }

    // MARK: Texto

    /// Texto de uma imagem ou de um PDF (os digitalizados passam pelo reconhecimento de texto).
    public static func text(_ url: URL) async throws -> String {
        var parts: [String] = []
        if RingKind.of(url) == .pdf {
            let doc = try openPDF(url)
            for i in 0..<doc.pageCount {
                guard let page = doc.page(at: i) else { continue }
                let own = page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                parts.append(try own.isEmpty ? recognise(VNImageRequestHandler(cgImage: render(page))) : own)
            }
        } else {
            parts.append(try recognise(VNImageRequestHandler(url: url)))
        }
        let text = parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
        guard !text.isEmpty else { throw RingError("Não encontrei texto em \(url.lastPathComponent)") }
        return text
    }

    private static func recognise(_ handler: VNImageRequestHandler) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        try handler.perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    // MARK: Documentos

    private static func document(_ url: URL, to format: String) async throws -> URL {
        if format == "pdf" { return try await write(url, ext: "pdf") { try await printed(url, to: $0) } }
        return try write(url, ext: format) { out in
            // O textutil não conhece a extensão .md: é texto simples.
            let input = url.pathExtension.lowercased() == "md" ? ["-format", "txt", "-inputencoding", "UTF-8"] : []
            try run("/usr/bin/textutil", ["-convert", format] + input + ["-output", out.path, url.path])
        }
    }

    /// Passa o documento a PDF com o motor de texto do macOS (formatação simples, sem o aspeto exato do Word).
    @MainActor private static func printed(_ url: URL, to out: URL) throws {
        let isPlain = ["txt", "md"].contains(url.pathExtension.lowercased())
        let text: NSAttributedString
        if isPlain {
            var encoding = String.Encoding.utf8
            let plain = try (try? String(contentsOf: url, encoding: .utf8)) ?? String(contentsOf: url, usedEncoding: &encoding)
            text = NSAttributedString(string: plain, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.black])
        } else {
            text = try NSAttributedString(url: url, options: [:], documentAttributes: nil)
        }
        guard text.length > 0 else { throw RingError("\(url.lastPathComponent) está vazio") }
        let info = NSPrintInfo()
        info.paperSize = NSSize(width: 595, height: 842)
        info.topMargin = 56; info.bottomMargin = 56; info.leftMargin = 56; info.rightMargin = 56
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isVerticallyCentered = false
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = out
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 483, height: 730))
        view.appearance = NSAppearance(named: .aqua)
        view.textStorage?.setAttributedString(text)
        view.sizeToFit()
        let job = NSPrintOperation(view: view, printInfo: info)
        job.showsPrintPanel = false
        job.showsProgressPanel = false
        guard job.run() else { throw RingError("Não consegui criar o PDF") }
    }

    // MARK: Ficheiros

    public static func zip(_ urls: [URL]) async throws -> URL {
        guard let first = urls.first else { throw RingError("Não há ficheiros") }
        let temp = try temporary("zip")
        let root = temp.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        if urls.count == 1 {
            try run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", first.path, temp.path])
            return try deliver(temp, beside: first, name: baseName(first), ext: "zip")
        }
        let bag = root.appendingPathComponent("Ficheiros")
        try FileManager.default.createDirectory(at: bag, withIntermediateDirectories: true)
        for url in urls {
            var target = bag.appendingPathComponent(url.lastPathComponent), n = 2
            while FileManager.default.fileExists(atPath: target.path) {
                let ext = url.pathExtension
                target = bag.appendingPathComponent("\(baseName(url)) \(n)" + (ext.isEmpty ? "" : "." + ext)); n += 1
            }
            try FileManager.default.copyItem(at: url, to: target)
        }
        try run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", bag.path, temp.path])
        return try deliver(temp, beside: first, name: "Ficheiros", ext: "zip")
    }

    public static func duplicate(_ url: URL) async throws -> URL {
        try write(url, ext: url.pathExtension, suffix: " cópia") { try FileManager.default.copyItem(at: url, to: $0) }
    }

    public static func run(_ tool: String, _ arguments: [String]) throws {
        let p = Process(), errors = Pipe()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice
        p.standardError = errors
        try p.run()
        let data = errors.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let detail = String(decoding: data, as: UTF8.self).split(separator: "\n").first.map(String.init) ?? "erro \(p.terminationStatus)"
            throw RingError("Não consegui converter (\(detail.prefix(90)))")
        }
    }
}
