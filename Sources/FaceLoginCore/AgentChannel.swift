import Foundation
import Darwin

// Canal local entre o plugin (SecurityAgent) e o ajudante da sessão do utilizador.
// O macOS só deixa usar a câmara a apps que o próprio utilizador autorizou, dentro da sessão dele;
// por isso a câmara é usada pelo ajudante e o plugin só mostra a janela e decide (com o root).
// Mensagens: uma linha JSON por mensagem, num socket Unix.

public enum AgentPaths {
    /// Em /private/var/tmp (sticky): ninguém consegue apagar o socket de outro utilizador.
    public static func socketPath(uid: uid_t) -> String {
        "/private/var/tmp/com.facelogin.agent.\(uid).sock"
    }
    public static let launchAgentPlist = "/Library/LaunchAgents/com.facelogin.agent.plist"
}

public struct AgentRequest: Codable {
    public var cmd: String          // "verify" | "cancel"
    public var username: String?
    public init(cmd: String, username: String? = nil) { self.cmd = cmd; self.username = username }
}

public struct AgentEvent: Codable {
    public enum Kind: String, Codable { case message, flash, light, result }
    public var kind: Kind
    public var text: String?
    public var flash: String?
    public var ok: Bool?
    public var embeddings: [[Float]]?
    public var embedder: String?

    public init(kind: Kind, text: String? = nil, flash: String? = nil, ok: Bool? = nil,
                embeddings: [[Float]]? = nil, embedder: String? = nil) {
        self.kind = kind; self.text = text; self.flash = flash; self.ok = ok
        self.embeddings = embeddings; self.embedder = embedder
    }

    public static func message(_ t: String) -> AgentEvent { AgentEvent(kind: .message, text: t) }
    public static func fail(_ t: String) -> AgentEvent { AgentEvent(kind: .result, text: t, ok: false) }
}

extension FlashRequest {
    public var wire: String {
        switch self {
        case .white: return "white"
        case .done: return "done"
        case .color(let c): return ["red", "green", "blue"][c.rawValue]
        }
    }

    public init?(wire: String) {
        switch wire {
        case "white": self = .white
        case "done": self = .done
        case "red": self = .color(.red)
        case "green": self = .color(.green)
        case "blue": self = .color(.blue)
        default: return nil
        }
    }
}

public enum LineSocketError: Error, LocalizedError {
    case system(String, Int32), pathTooLong, timeout
    public var errorDescription: String? {
        switch self {
        case .system(let call, let err): return "\(call): \(String(cString: strerror(err)))"
        case .pathTooLong: return "Caminho do socket demasiado longo"
        case .timeout: return "Tempo esgotado"
        }
    }
}

/// Socket Unix com mensagens JSON separadas por linhas.
public final class LineSocket {
    public let fd: Int32
    private var buffer = Data()
    private let stateLock = NSLock()
    private var closed = false

    public init(fd: Int32) {
        self.fd = fd
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    deinit { close() }

    static func address(_ path: String) throws -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { throw LineSocketError.pathTooLong }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return addr
    }

    public static func connect(path: String) throws -> LineSocket {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw LineSocketError.system("socket", errno) }
        var addr = try address(path)
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard r == 0 else {
            let e = errno
            Darwin.close(fd)
            throw LineSocketError.system("connect", e)
        }
        return LineSocket(fd: fd)
    }

    /// UID do processo do outro lado (garantido pelo kernel).
    public func peerUID() -> uid_t? {
        var uid: uid_t = 0, gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 ? uid : nil
    }

    public func send<T: Encodable>(_ value: T) throws {
        var data = try JSONEncoder().encode(value)
        data.append(0x0A)
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw LineSocketError.system("write", errno)
                }
                offset += n
            }
        }
    }

    /// Lê uma linha. nil = a outra ponta fechou. `timeout` nil = espera indefinidamente.
    public func readLine(timeout: TimeInterval?) throws -> Data? {
        let deadline = timeout.map { Date().addingTimeInterval($0) }
        while true {
            if let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<nl]
                buffer.removeSubrange(buffer.startIndex...nl)
                return Data(line)
            }
            var ms: Int32 = -1
            if let deadline {
                let left = deadline.timeIntervalSinceNow
                guard left > 0 else { throw LineSocketError.timeout }
                ms = Int32(left * 1000)
            }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let p = poll(&pfd, 1, ms)
            if p < 0 {
                if errno == EINTR { continue }
                throw LineSocketError.system("poll", errno)
            }
            if p == 0 { throw LineSocketError.timeout }
            var chunk = [UInt8](repeating: 0, count: 65536)
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw LineSocketError.system("read", errno)
            }
            if n == 0 { return nil }
            buffer.append(contentsOf: chunk[0..<n])
            if buffer.count > 16 * 1024 * 1024 { throw LineSocketError.system("read", EMSGSIZE) }
        }
    }

    public func close() {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !closed else { return }
        closed = true
        shutdown(fd, SHUT_RDWR)
        Darwin.close(fd)
    }
}

public final class LineSocketServer {
    public let fd: Int32
    public let path: String

    public init(path: String, mode: mode_t) throws {
        self.path = path
        unlink(path)
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw LineSocketError.system("socket", errno) }
        var addr = try LineSocket.address(path)
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard r == 0 else { throw LineSocketError.system("bind", errno) }
        chmod(path, mode)
        guard listen(fd, 4) == 0 else { throw LineSocketError.system("listen", errno) }
    }

    public func accept() throws -> LineSocket {
        while true {
            let c = Darwin.accept(fd, nil, nil)
            if c >= 0 { return LineSocket(fd: c) }
            if errno == EINTR { continue }
            throw LineSocketError.system("accept", errno)
        }
    }

    /// Para de aceitar ligações e apaga o socket (desbloqueia o accept()).
    public func shutdown() {
        Darwin.shutdown(fd, SHUT_RDWR)
        unlink(path)
    }

    deinit {
        Darwin.close(fd)
        unlink(path)
    }
}

import SystemConfiguration

/// Utilizador com a sessão na consola (o dono da sessão bloqueada). nil no ecrã de login.
public enum ConsoleUser {
    public static func current() -> (name: String, uid: uid_t)? {
        var uid: uid_t = 0
        guard let name = SCDynamicStoreCopyConsoleUser(nil, &uid, nil) as String?,
              uid != 0, name != "loginwindow" else { return nil }
        return (name, uid)
    }
}
