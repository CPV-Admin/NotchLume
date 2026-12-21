import CryptoKit
import Foundation
import Network

/// Ligação TCP com frames [4 bytes comprimento][dados]; depois do aperto de mão vão cifrados.
public final class ShareChannel: @unchecked Sendable {
    public static let chunkSize = 1 << 19
    static let maxFrame = chunkSize + 1024

    public let connection: NWConnection
    private var sendKey: Data?
    private var receiveKey: Data?
    private var sent: UInt64 = 0
    private var received: UInt64 = 0
    private let queue = DispatchQueue(label: "notchlume.share", qos: .userInitiated)

    public init(connection: NWConnection) {
        self.connection = connection
    }

    public func start(timeout: TimeInterval = 8) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let once = Once(cont)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: once.resume(.success(()))
                case .failed(let e): once.resume(.failure(e))
                case .cancelled: once.resume(.failure(ShareError.closed))
                default: break
                }
            }
            queue.asyncAfter(deadline: .now() + timeout) { [connection] in
                if once.resume(.failure(ShareError.timeout)) { connection.cancel() }
            }
            connection.start(queue: queue)
        }
    }

    public var remoteAddress: String? {
        guard case .hostPort(let host, _)? = connection.currentPath?.remoteEndpoint else { return nil }
        switch host {
        case .ipv4(let a): return "\(a)"
        case .ipv6(let a): return "\(a)"
        case .name(let n, _): return n
        @unknown default: return nil
        }
    }

    public func close() { connection.cancel() }

    func secure(send: Data, receive: Data) {
        sendKey = send
        receiveKey = receive
        sent = 0
        received = 0
    }

    public func send(_ payload: Data) async throws {
        var body = payload
        if let sendKey {
            body = try ShareCrypto.seal(payload, key: sendKey, counter: sent)
            sent += 1
        }
        var frame = withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) }
        frame.append(body)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: frame, completion: .contentProcessed { error in
                if let error { cont.resume(throwing: error) } else { cont.resume() }
            })
        }
    }

    public func receive() async throws -> Data {
        let head = try await read(4)
        let length = head.reduce(0) { $0 << 8 | Int($1) }
        guard length > 0, length <= Self.maxFrame else { throw ShareError.protocolError("tamanho \(length)") }
        let body = try await read(length)
        guard let receiveKey else { return body }
        let plain = try ShareCrypto.open(body, key: receiveKey, counter: received)
        received += 1
        return plain
    }

    private func read(_ count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let data, data.count == count { cont.resume(returning: data) }
                else { cont.resume(throwing: error ?? ShareError.closed) }
            }
        }
    }

    // MARK: Mensagens (1 = controlo em JSON, 2 = bocado de ficheiro)

    public func sendMessage(_ message: ShareMessage) async throws {
        var data = Data([1])
        data.append(try JSONEncoder().encode(message))
        try await send(data)
    }

    public func sendChunk(_ chunk: Data) async throws {
        var data = Data([2])
        data.append(chunk)
        try await send(data)
    }

    public func receiveFrame() async throws -> Frame {
        let data = try await receive()
        switch data.first {
        case 1: return .message(try JSONDecoder().decode(ShareMessage.self, from: data.dropFirst()))
        case 2: return .chunk(data.dropFirst())
        default: throw ShareError.protocolError("tipo desconhecido")
        }
    }

    public func receiveMessage() async throws -> ShareMessage {
        guard case .message(let m) = try await receiveFrame() else { throw ShareError.protocolError("esperava uma mensagem") }
        return m
    }

    public enum Frame {
        case message(ShareMessage)
        case chunk(Data)
    }
}

public struct ShareMessage: Codable, Equatable, Sendable {
    /// offer, accept, decline, done, ok
    public var t: String
    public var files: [ShareFileInfo]?
    public init(_ t: String, files: [ShareFileInfo]? = nil) {
        self.t = t
        self.files = files
    }
}

private final class Once: @unchecked Sendable {
    private var cont: CheckedContinuation<Void, Error>?
    private let lock = NSLock()
    init(_ cont: CheckedContinuation<Void, Error>) { self.cont = cont }

    @discardableResult
    func resume(_ result: Result<Void, Error>) -> Bool {
        lock.lock()
        let c = cont
        cont = nil
        lock.unlock()
        c?.resume(with: result)
        return c != nil
    }
}
