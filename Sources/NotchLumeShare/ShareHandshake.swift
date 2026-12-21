import CryptoKit
import Foundation

public struct ShareIdentity: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var kind: String
    public init(id: String, name: String, kind: String) {
        self.id = id
        self.name = name
        self.kind = kind
    }
}

struct Hello: Codable {
    var v: Int?
    var id: String?
    var name: String?
    var kind: String?
    var commit: Data?
    var pk: Data?
    var nonce: Data?
    var paired: Bool?
}

public struct SharePeer {
    public let identity: ShareIdentity
    /// Primeira vez: mostrar o código nos dois lados e confirmar.
    public let needsPairing: Bool
    public let code: String
    public let pairSecret: Data
}

/// Aperto de mão: o cliente compromete-se com a chave antes de ver a do servidor,
/// para ninguém no meio conseguir fabricar códigos iguais nos dois lados.
public enum ShareHandshake {
    public static func client(_ channel: ShareChannel, me: ShareIdentity, secret: (String) -> Data?) async throws -> SharePeer {
        let key = P256.KeyAgreement.PrivateKey()
        let pk = key.publicKey.derRepresentation
        let nonce = ShareCrypto.random(16)
        try await write(channel, Hello(v: 1, id: me.id, name: me.name, kind: me.kind, commit: ShareCrypto.sha256(pk, nonce)))
        let server = try await read(channel)
        guard let id = server.id, let spk = server.pk, let snonce = server.nonce else { throw ShareError.protocolError("hello") }
        let stored = secret(id)
        let both = stored != nil && server.paired == true
        try await write(channel, Hello(pk: pk, nonce: nonce, paired: both))
        let session = try derive(key, theirs: spk, clientNonce: nonce, serverNonce: snonce, stored: both ? stored : nil)
        channel.secure(send: session.clientKey, receive: session.serverKey)
        return SharePeer(identity: ShareIdentity(id: id, name: server.name ?? "Dispositivo", kind: server.kind ?? ""),
                         needsPairing: !both, code: session.code, pairSecret: both ? stored! : session.pairSecret)
    }

    public static func server(_ channel: ShareChannel, me: ShareIdentity, secret: (String) -> Data?) async throws -> SharePeer {
        let hello = try await read(channel)
        guard hello.v == 1, let id = hello.id, let commit = hello.commit else { throw ShareError.protocolError("versão") }
        let stored = secret(id)
        let key = P256.KeyAgreement.PrivateKey()
        let nonce = ShareCrypto.random(16)
        try await write(channel, Hello(v: 1, id: me.id, name: me.name, kind: me.kind,
                                       pk: key.publicKey.derRepresentation, nonce: nonce, paired: stored != nil))
        let reveal = try await read(channel)
        guard let cpk = reveal.pk, let cnonce = reveal.nonce, ShareCrypto.sha256(cpk, cnonce) == commit else {
            throw ShareError.protocolError("compromisso")
        }
        let both = reveal.paired == true && stored != nil
        let session = try derive(key, theirs: cpk, clientNonce: cnonce, serverNonce: nonce, stored: both ? stored : nil)
        channel.secure(send: session.serverKey, receive: session.clientKey)
        return SharePeer(identity: ShareIdentity(id: id, name: hello.name ?? "Dispositivo", kind: hello.kind ?? ""),
                         needsPairing: !both, code: session.code, pairSecret: both ? stored! : session.pairSecret)
    }

    private static func derive(_ key: P256.KeyAgreement.PrivateKey, theirs: Data, clientNonce: Data, serverNonce: Data,
                               stored: Data?) throws -> ShareCrypto.Session {
        let pub = try P256.KeyAgreement.PublicKey(derRepresentation: theirs)
        let shared = try key.sharedSecretFromKeyAgreement(with: pub).withUnsafeBytes { Data($0) }
        return ShareCrypto.session(ecdh: shared, clientNonce: clientNonce, serverNonce: serverNonce, stored: stored)
    }

    private static func write(_ channel: ShareChannel, _ hello: Hello) async throws {
        try await channel.send(try JSONEncoder().encode(hello))
    }

    private static func read(_ channel: ShareChannel) async throws -> Hello {
        try JSONDecoder().decode(Hello.self, from: try await channel.receive())
    }
}
