import Foundation
import Security
import XPC

/// Cofre da app (`vault/vault.c`): um serviço mínimo que guarda segredos no Porta-chaves.
///
/// O macOS só entrega um registo ao executável exato que o guardou. O cofre é o mesmo ficheiro em todas as
/// versões da app, por isso o que lá está continua a poder ler-se depois de uma atualização.
public enum Vault {
    static let service = "app.notchlume.vault"

    /// Só vem nas apps assinadas com um certificado (sem ele, o cofre não teria como saber quem lhe pede segredos).
    public static let isAvailable = FileManager.default.fileExists(
        atPath: Bundle.main.bundlePath + "/Contents/XPCServices/\(service).xpc")

    /// O cofre não respondeu: não se sabe se há alguma coisa guardada.
    public static let noAnswer = OSStatus(errSecNotAvailable)

    /// Nunca mostra pedidos do Porta-chaves.
    public static func read(_ name: String) -> (value: Data?, status: OSStatus) { ask("read", name) }
    /// Confirma que há um segredo guardado e que se consegue ler, sem o trazer para a app.
    public static func check(_ name: String) -> OSStatus { ask("check", name).status }
    /// `label` é o nome que aparece na app Acesso a Porta-chaves.
    public static func save(_ name: String, _ value: Data, label: String) -> OSStatus {
        ask("save", name, value: value, label: label).status
    }
    public static func remove(_ name: String) -> OSStatus { ask("remove", name).status }

    private static let queue = DispatchQueue(label: service, qos: .userInitiated, attributes: .concurrent)
    private final class Answer: @unchecked Sendable { var object: xpc_object_t? }

    private static func ask(_ op: String, _ name: String, value: Data? = nil,
                            label: String? = nil) -> (value: Data?, status: OSStatus) {
        guard isAvailable else { return (nil, noAnswer) }
        let link = xpc_connection_create(service, queue)
        xpc_connection_set_event_handler(link) { _ in }
        xpc_connection_resume(link)
        defer { xpc_connection_cancel(link) }

        let message = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(message, "op", op)
        xpc_dictionary_set_string(message, "name", name)
        if let label { xpc_dictionary_set_string(message, "label", label) }
        value?.withUnsafeBytes { bytes in
            if let start = bytes.baseAddress { xpc_dictionary_set_data(message, "value", start, bytes.count) }
        }

        // Com prazo: se o sistema não responder, a app não fica pendurada.
        let answer = Answer(), done = DispatchSemaphore(value: 0)
        xpc_connection_send_message_with_reply(link, message, queue) { answer.object = $0; done.signal() }
        guard done.wait(timeout: .now() + 5) == .success, let reply = answer.object,
              xpc_get_type(reply) == XPC_TYPE_DICTIONARY else { return (nil, noAnswer) }
        var count = 0
        let bytes = xpc_dictionary_get_data(reply, "value", &count)
        return (bytes.map { Data(bytes: $0, count: count) },
                OSStatus(truncatingIfNeeded: xpc_dictionary_get_int64(reply, "status")))
    }
}
