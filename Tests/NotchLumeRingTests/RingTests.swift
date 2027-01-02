import AppKit
import AVFoundation
import PDFKit
import XCTest
@testable import NotchLumeRing

final class RingTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("anel-testes-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: Ajudas

    private func picture(_ w: Int, _ h: Int, alpha: Bool = false, text: String? = nil) -> CGImage {
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue)!
        if !alpha { c.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h)) }
        c.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: w / 4, height: h / 4))
        if let text {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
            (text as NSString).draw(at: NSPoint(x: 40, y: h / 2), withAttributes: [.font: NSFont.systemFont(ofSize: 60), .foregroundColor: NSColor.black])
            NSGraphicsContext.restoreGraphicsState()
        }
        return c.makeImage()!
    }

    private func file(_ name: String, type: String, _ image: CGImage, orientation: Int = 1) -> URL {
        let url = dir.appendingPathComponent(name)
        let d = CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil)!
        CGImageDestinationAddImage(d, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(d))
        return url
    }

    private func read(_ url: URL) throws -> (type: String, image: CGImage) {
        let s = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        return (CGImageSourceGetType(s)! as String, try XCTUnwrap(CGImageSourceCreateImageAtIndex(s, 0, nil)))
    }

    private func pdf(_ name: String, pages: Int) -> URL {
        let url = dir.appendingPathComponent(name)
        var box = CGRect(x: 0, y: 0, width: 300, height: 400)
        let c = CGContext(url as CFURL, mediaBox: &box, nil)!
        for i in 1...pages {
            c.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
            ("Página \(i)" as NSString).draw(at: NSPoint(x: 30, y: 200), withAttributes: [.font: NSFont.systemFont(ofSize: 24)])
            NSGraphicsContext.restoreGraphicsState()
            c.endPDFPage()
        }
        c.closePDF()
        return url
    }

    private func wav(_ name: String, seconds: Double = 1) throws -> URL {
        let url = dir.appendingPathComponent(name)
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let out = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16])
        let n = AVAudioFrameCount(44_100 * seconds)
        let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: n)!
        b.frameLength = n
        for i in 0..<Int(n) { b.floatChannelData![0][i] = sin(Float(i) * 0.06) * 0.4 }
        try out.write(from: b)
        return url
    }

    private func movie(_ name: String) async throws -> URL {
        let silent = dir.appendingPathComponent("mudo.mov")
        let w = try AVAssetWriter(outputURL: silent, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 240])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 240])
        w.add(input); w.startWriting(); w.startSession(atSourceTime: .zero)
        for i in 0..<30 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 5_000_000) }
            var b: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &b)
            CVPixelBufferLockBaseAddress(b!, [])
            memset(CVPixelBufferGetBaseAddress(b!), Int32(i * 8), CVPixelBufferGetDataSize(b!))
            CVPixelBufferUnlockBaseAddress(b!, [])
            adaptor.append(b!, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30))
        }
        input.markAsFinished(); await w.finishWriting()
        let mix = AVMutableComposition(), range = CMTimeRange(start: .zero, duration: CMTime(value: 29, timescale: 30))
        var alive: [AVAsset] = []
        defer { withExtendedLifetime(alive) {} }
        for (source, type) in [(silent, AVMediaType.video), (try wav("som.wav"), .audio)] {
            let asset = AVURLAsset(url: source)
            alive.append(asset)
            let track = try await asset.loadTracks(withMediaType: type)[0]
            try mix.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)!.insertTimeRange(range, of: track, at: .zero)
        }
        let url = dir.appendingPathComponent(name)
        try await RingConverter.export(mix, preset: AVAssetExportPresetHighestQuality, to: url, type: .mov)
        return url
    }

    // MARK: Conversões

    func testEveryImageFormat() async throws {
        let src = file("foto.bmp", type: "com.microsoft.bmp", picture(400, 300))
        let types = ["jpg": "public.jpeg", "png": "public.png", "heic": "public.heic", "tiff": "public.tiff", "avif": "public.avif"]
        for (format, type) in types {
            let out = try await RingConverter.convert(src, to: format)
            let r = try read(out)
            XCTAssertEqual(r.type, type, format)
            XCTAssertEqual(r.image.width, 400, format)
        }
        let p = try await RingConverter.convert(src, to: "pdf")
        XCTAssertEqual(PDFDocument(url: p)?.pageCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: src.path))
    }

    func testRotatedPhotoStaysUpright() async throws {
        let src = file("rodada.heic", type: "public.heic", picture(400, 200), orientation: 6)
        let out = try await RingConverter.convert(src, to: "jpg")
        let r = try read(out).image
        XCTAssertEqual([r.width, r.height], [200, 400])
    }

    func testTransparencyBecomesWhiteInJPG() async throws {
        let src = file("logo.png", type: "public.png", picture(200, 200, alpha: true))
        let image = try read(try await RingConverter.convert(src, to: "jpg")).image
        let pixel = try XCTUnwrap(NSBitmapImageRep(cgImage: image).colorAt(x: 180, y: 20)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(pixel.redComponent, 0.95)
        XCTAssertGreaterThan(pixel.blueComponent, 0.95)
    }

    func testNeverOverwrites() async throws {
        let src = file("a.png", type: "public.png", picture(50, 50))
        let taken = dir.appendingPathComponent("a.jpg")
        try Data("não me apagues".utf8).write(to: taken)
        let out = try await RingConverter.convert(src, to: "jpg")
        XCTAssertEqual(out.lastPathComponent, "a 2.jpg")
        XCTAssertEqual(try String(contentsOf: taken, encoding: .utf8), "não me apagues")
    }

    func testReadOnlyFolderGoesToDownloads() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        XCTAssertEqual(RingConverter.folder(for: dir.appendingPathComponent("x.png")).lastPathComponent, "Downloads")
    }

    func testResizeAndCompress() async throws {
        let src = file("grande.png", type: "public.png", picture(3000, 1500, text: "Olá"))
        let small = try read(try await RingConverter.resize(src, maxSide: 600)).image
        XCTAssertEqual([small.width, small.height], [600, 300])
        let tiny = file("minima.jpg", type: "public.jpeg", picture(8, 8))
        let before = try FileManager.default.contentsOfDirectory(atPath: dir.path).count
        do {
            _ = try await RingConverter.compress(tiny)
        } catch {
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, before)
        }
    }

    func testAudioFormats() async throws {
        let src = try wav("voz.wav")
        for format in ["m4a", "aiff", "flac"] {
            let out = try await RingConverter.convert(src, to: format)
            XCTAssertEqual(try AVAudioFile(forReading: out).fileFormat.sampleRate, 44_100, format)
        }
        let m4a = dir.appendingPathComponent("voz.m4a")
        let back = try await RingConverter.convert(m4a, to: "wav")
        XCTAssertEqual(back.lastPathComponent, "voz 2.wav")
    }

    func testVideo() async throws {
        let src = try await movie("filme.mov")
        let mp4 = try await RingConverter.convert(src, to: "mp4")
        let d = try await AVURLAsset(url: mp4).load(.duration).seconds
        XCTAssertEqual(d, 1, accuracy: 0.15)
        let gif = try await RingConverter.convert(src, to: "gif")
        XCTAssertGreaterThan(CGImageSourceGetCount(CGImageSourceCreateWithURL(gif as CFURL, nil)!), 8)
        let sound = try await RingConverter.convert(src, to: "m4a")
        XCTAssertGreaterThan(try AVAudioFile(forReading: sound).length, 20_000)
        let silent = try await RingConverter.removeSound(src)
        let tracks = try await AVURLAsset(url: silent).loadTracks(withMediaType: .audio)
        XCTAssertTrue(tracks.isEmpty)
        let mov = try await RingConverter.convert(mp4, to: "mov")
        XCTAssertEqual(mov.lastPathComponent, "filme 2.mov")
    }

    func testPDF() async throws {
        let src = pdf("relatório.pdf", pages: 3)
        let pages = try await RingConverter.convert(src, to: "jpg")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: pages.path).sorted(), ["001.jpg", "002.jpg", "003.jpg"])
        XCTAssertEqual(try read(pages.appendingPathComponent("001.jpg")).image.width, 833)
        let text = try await RingConverter.text(src)
        XCTAssertTrue(text.contains("Página 3"))
        let joined = try await RingConverter.merge([src, pdf("anexo.pdf", pages: 2)])
        XCTAssertEqual(PDFDocument(url: joined)?.pageCount, 5)
        XCTAssertEqual(joined.lastPathComponent, "anexo (junto).pdf")
        let parts = try await RingConverter.split(src)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: parts.path).count, 3)
    }

    func testDocuments() async throws {
        let src = dir.appendingPathComponent("notas.txt")
        try String(repeating: "Olá, isto é um teste com acentos: ção.\n", count: 200).write(to: src, atomically: true, encoding: .utf8)
        let out = try await RingConverter.convert(src, to: "pdf")
        let doc = try XCTUnwrap(PDFDocument(url: out))
        XCTAssertGreaterThan(doc.pageCount, 2)
        XCTAssertTrue(doc.string?.contains("acentos: ção") ?? false)
        let word = try await RingConverter.convert(src, to: "docx")
        let fromWord = try await RingConverter.convert(word, to: "pdf")
        XCTAssertEqual(fromWord.lastPathComponent, "notas 2.pdf")
        XCTAssertTrue(PDFDocument(url: fromWord)?.string?.contains("ção") ?? false)
    }

    func testReadsTextInPicture() async throws {
        let src = file("texto.png", type: "public.png", picture(900, 300, text: "NotchLume 2027"))
        let text = try await RingConverter.text(src)
        XCTAssertTrue(text.contains("2027"), text)
    }

    func testZipKeepsFilesWithSameName() async throws {
        let sub = dir.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let a = dir.appendingPathComponent("x.txt"), b = sub.appendingPathComponent("x.txt")
        try Data("a".utf8).write(to: a); try Data("b".utf8).write(to: b)
        let out = try await RingConverter.zip([a, b])
        let open = dir.appendingPathComponent("aberto")
        try RingConverter.run("/usr/bin/ditto", ["-x", "-k", out.path, open.path])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: open.path).sorted(), ["x 2.txt", "x.txt"])
    }

    // MARK: Anel

    func testKinds() {
        func k(_ n: String...) -> RingKind { RingKind.of(n.map { URL(fileURLWithPath: "/tmp/" + $0) }) }
        XCTAssertEqual(k("a.HEIC", "b.jpg"), .image)
        XCTAssertEqual(k("a.mov"), .video)
        XCTAssertEqual(k("a.mp3"), .audio)
        XCTAssertEqual(k("a.pdf"), .pdf)
        XCTAssertEqual(k("a.docx"), .document)
        XCTAssertEqual(k("a.pdf", "b.jpg"), .files)
        XCTAssertEqual(k("a.xyz"), .files)
        XCTAssertEqual(k(), .starter)
    }

    func testAutomaticTarget() {
        var l = RingLayout.standard
        XCTAssertEqual(l.target(for: URL(fileURLWithPath: "/a.heic"), kind: .image), "jpg")
        XCTAssertEqual(l.target(for: URL(fileURLWithPath: "/a.JPEG"), kind: .image), "png")
        l.preferred["image"] = "png"
        XCTAssertEqual(l.target(for: URL(fileURLWithPath: "/a.heic"), kind: .image), "png")
        l.preferred["image"] = "inventado"
        XCTAssertEqual(l.preferredFormat(.image), "jpg")
    }

    func testLayoutSurvivesFutureAndBrokenActions() throws {
        let json = #"{"version":9,"rings":{"image":[{"type":"convert","title":"C","symbol":"x"},{"type":"teletransporte"},{"semTipo":1},7]},"novo":true}"#
        let l = try JSONDecoder().decode(RingLayout.self, from: Data(json.utf8))
        XCTAssertEqual(l.actions(.image).map(\.type), ["convert", "teletransporte"])
        XCTAssertFalse(l.actions(.starter).isEmpty)
        XCTAssertEqual(try JSONDecoder().decode(RingLayout.self, from: JSONEncoder().encode(RingLayout.standard)), .standard)
    }

    func testStandardRingsAreValid() {
        for kind in RingKind.allCases {
            let actions = RingLayout.standard.actions(kind)
            XCTAssertTrue(actions.contains { $0.type == "appSettings" }, kind.rawValue)
            XCTAssertLessThanOrEqual(actions.count, RingLayout.maxActions)
            XCTAssertEqual(Set(actions.map(\.id)).count, actions.count)
            for a in actions { XCTAssertTrue(RingCatalog.known(a.type), a.type) }
        }
    }

    func testSlices() {
        XCTAssertEqual(RingGeometry.slice(dx: 0, dy: 100, count: 8), 0)
        XCTAssertEqual(RingGeometry.slice(dx: 100, dy: 0, count: 8), 2)
        XCTAssertEqual(RingGeometry.slice(dx: 0, dy: -100, count: 8), 4)
        XCTAssertEqual(RingGeometry.slice(dx: -100, dy: 0, count: 8), 6)
        XCTAssertEqual(RingGeometry.slice(dx: -5, dy: 100, count: 8), 0)
        XCTAssertNil(RingGeometry.slice(dx: 5, dy: 5, count: 8))
        XCTAssertNil(RingGeometry.slice(dx: 400, dy: 0, count: 8))
    }
}
