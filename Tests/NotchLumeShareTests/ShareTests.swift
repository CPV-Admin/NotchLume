import Network
import XCTest
@testable import NotchLumeShare

final class ShareTests: XCTestCase {
    /// Os mesmos valores são verificados no teste Kotlin (ShareCoreTest): garante que Mac e Android batem certo.
    func testVectors() throws {
        let s = ShareCrypto.session(ecdh: Data(repeating: 0x11, count: 32), clientNonce: Data(repeating: 0x22, count: 16),
                                    serverNonce: Data(repeating: 0x33, count: 16), stored: nil)
        let sealed = try ShareCrypto.seal(Data("ola".utf8), key: s.clientKey, counter: 5)
        print("VECTOR code=\(s.code) c=\(s.clientKey.hex) s=\(s.serverKey.hex) pair=\(s.pairSecret.hex) sealed=\(sealed.hex)")
        XCTAssertEqual(try ShareCrypto.open(sealed, key: s.clientKey, counter: 5), Data("ola".utf8))
        XCTAssertThrowsError(try ShareCrypto.open(sealed, key: s.clientKey, counter: 6))
    }

    func testSafeName() {
        XCTAssertEqual(ShareFiles.safeName("../../etc/passwd"), "passwd")
        XCTAssertEqual(ShareFiles.safeName(".hidden"), "hidden")
        XCTAssertEqual(ShareFiles.safeName(".."), "ficheiro")
        XCTAssertEqual(ShareFiles.safeName("a\u{0}b.txt"), "ab.txt")
        XCTAssertLessThanOrEqual(ShareFiles.safeName(String(repeating: "é", count: 300) + ".jpg").utf8.count, 200)
    }

    func testLocalAddresses() {
        for a in ["192.168.1.5", "10.0.0.2", "172.20.1.1", "127.0.0.1", "fe80::1%en0", "::ffff:192.168.1.9"] {
            XCTAssertTrue(ShareFiles.isLocalAddress(a), a)
        }
        for a in ["8.8.8.8", "172.32.0.1", "2001:db8::1", "100.64.0.1"] { XCTAssertFalse(ShareFiles.isLocalAddress(a), a) }
    }

    /// Envio completo por TCP no próprio computador: emparelha na 1ª vez, reconhece na 2ª.
    func testLoopbackTransfer() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let out = dir.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let big = ShareCrypto.random(3_000_000)
        let a = dir.appendingPathComponent("a.bin"), b = dir.appendingPathComponent("vazio.txt")
        try big.write(to: a)
        try Data().write(to: b)

        let server = ShareIdentity(id: "srv", name: "Mac", kind: "mac")
        let client = ShareIdentity(id: "cli", name: "Galaxy", kind: "android")
        var secrets: [String: Data] = [:]

        for round in 0..<2 {
            let listener = try NWListener(using: .tcp, on: .any)
            let incoming = AsyncStream<NWConnection> { c in listener.newConnectionHandler = { c.yield($0) } }
            let port = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<NWEndpoint.Port, Error>) in
                listener.stateUpdateHandler = { if case .ready = $0 { cont.resume(returning: listener.port!) } }
                listener.start(queue: .global())
            }
            defer { listener.cancel() }
            let stored = secrets["pair"]
            let serverTask = Task { () -> [URL] in
                var it = incoming.makeAsyncIterator()
                let ch = ShareChannel(connection: await it.next()!)
                try await ch.start()
                let peer = try await ShareHandshake.server(ch, me: server, secret: { _ in stored })
                XCTAssertEqual(peer.needsPairing, round == 0)
                let offer = try await ch.receiveMessage()
                try await ch.sendMessage(ShareMessage("accept"))
                return try await ShareTransfer.receive(ch, files: offer.files!, into: out) { _ in }
            }
            let ch = ShareChannel(connection: NWConnection(host: "127.0.0.1", port: port, using: .tcp))
            try await ch.start()
            let peer = try await ShareHandshake.client(ch, me: client, secret: { _ in stored })
            XCTAssertEqual(peer.needsPairing, round == 0)
            try await ch.sendMessage(ShareMessage("offer", files: [
                ShareFileInfo(name: "a.bin", size: Int64(big.count)), ShareFileInfo(name: "vazio.txt", size: 0),
            ]))
            let answer = try await ch.receiveMessage()
            XCTAssertEqual(answer.t, "accept")
            try await ShareTransfer.send(ch, urls: [a, b]) { _ in }
            let received = try await serverTask.value
            XCTAssertEqual(try Data(contentsOf: received[0]), big)
            XCTAssertEqual(received[0].lastPathComponent, round == 0 ? "a.bin" : "a (1).bin")
            secrets["pair"] = peer.pairSecret
        }
    }
}

extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}
