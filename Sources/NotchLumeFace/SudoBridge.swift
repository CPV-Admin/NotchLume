import AppKit
import FaceLoginCore

/// Recebe pedidos do módulo PAM (sudo no Terminal) e responde com o resultado do rosto.
/// Protocolo: uma linha JSON {"cmd":"verify","command":"…"} → {"ok":true|false,"text":"…"}.
/// Segurança: só aceita ligações de processos root (o sudo); o módulo PAM, do seu lado,
/// confirma que quem responde é o executável instalado da FaceNotch (pertence ao root).
final class SudoBridge {
    static let shared = SudoBridge()
    static let pamModule = "/usr/local/lib/pam/pam_facenotch.so"
    static let sudoLocal = "/etc/pam.d/sudo_local"

    static func socketPath(uid: uid_t) -> String { "/private/var/tmp/com.facenotch.\(uid).sock" }

    /// O módulo está instalado e ativo no sudo_local.
    static var isInstalled: Bool {
        guard FileManager.default.fileExists(atPath: pamModule),
              let text = try? String(contentsOfFile: sudoLocal, encoding: .utf8) else { return false }
        return text.split(separator: "\n").contains { $0.contains("pam_facenotch.so") && !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
    }

    private var server: LineSocketServer?

    func stop() {
        server?.shutdown()
        server = nil
    }

    func start() {
        guard server == nil else { return }
        do {
            server = try LineSocketServer(path: Self.socketPath(uid: getuid()), mode: 0o666)
        } catch {
            log.error("sudo: socket indisponível: \(error.localizedDescription, privacy: .public)")
            return
        }
        Thread.detachNewThread { [weak self] in
            while let server = self?.server, let conn = try? server.accept() {
                let peer = conn.peerUID()
                log.info("sudo: ligação de uid \(peer.map { Int($0) } ?? -1)")
                guard peer == 0 else { conn.close(); continue }
                Thread.detachNewThread { self?.serve(conn) }
            }
        }
    }

    private struct Request: Decodable { var cmd: String; var command: String? }
    private struct Reply: Encodable { var ok: Bool; var text: String }

    private func serve(_ conn: LineSocket) {
        defer { conn.close() }
        guard let line = try? conn.readLine(timeout: 5) ?? nil,
              let req = try? JSONDecoder().decode(Request.self, from: line), req.cmd == "verify" else {
            log.error("sudo: pedido inválido")
            return
        }
        log.info("sudo: pedido para \(req.command ?? "-", privacy: .public)")
        let done = DispatchSemaphore(value: 0)
        let finished = Flag()
        var reply = Reply(ok: false, text: "Cancelado")
        DispatchQueue.main.async {
            let what = req.command.flatMap { $0.isEmpty ? nil : String($0.prefix(40)) }
            let icon = NSWorkspace.shared.icon(forFile: "/System/Applications/Utilities/Terminal.app")
            Authenticator.shared.request(title: what.map { "sudo · \($0)" } ?? "sudo no Terminal", icon: icon, allowRetry: false) { result in
                switch result {
                case .success: reply = Reply(ok: true, text: "Rosto reconhecido")
                case .failure(let m): reply = Reply(ok: false, text: m)
                case .cancelled: reply = Reply(ok: false, text: "Cancelado")
                }
                finished.set()
                done.signal()
            }
        }
        // O sudo desiste aos 30 s; se o Terminal fechar a ligação, cancelamos.
        Thread.detachNewThread {
            _ = try? conn.readLine(timeout: 35)
            // Só cancela se esta verificação ainda estiver a decorrer
            if !finished.isSet {
                DispatchQueue.main.async { if !finished.isSet { Authenticator.shared.cancelCurrent() } }
            }
        }
        _ = done.wait(timeout: .now() + 35)
        do {
            try conn.send(reply)
            log.info("sudo: resposta ok=\(reply.ok) (\(reply.text, privacy: .public))")
        } catch {
            log.error("sudo: falha a responder: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// Booleano partilhado entre threads.
final class Flag {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}
