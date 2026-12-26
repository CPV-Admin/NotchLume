import AppKit

/// Um separador de um browser da família do Chrome, pedido por Eventos Apple ao processo certo.
///
/// Porquê não AppleScript: "tell application" escolhe um processo qualquer com aquele nome. Com cópias
/// invisíveis do browser abertas (ferramentas de automação), respondia uma delas, que não tem a música.
struct BrowserPage {
    let url: String
    let title: String
    private let process: pid_t
    private let tab: NSAppleEventDescriptor

    struct Failure: LocalizedError { let errorDescription: String? }

    /// Todos os separadores das cópias do browser que têm janelas à vista do utilizador.
    static func all(bundleID: String) throws -> [BrowserPage] {
        var pages: [BrowserPage] = [], failure: Error?
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) where app.activationPolicy == .regular {
            let pid = app.processIdentifier
            do {
                let tabs = every("CrTb", of: every("cwin", of: .null()))
                let urls = try get("URL ", of: tabs, pid), titles = try get("pnam", of: tabs, pid)
                for w in 0..<urls.numberOfItems {
                    guard let row = urls.atIndex(w + 1) else { continue }
                    for t in 0..<row.numberOfItems {
                        pages.append(BrowserPage(
                            url: row.atIndex(t + 1)?.stringValue ?? "",
                            title: titles.atIndex(w + 1)?.atIndex(t + 1)?.stringValue ?? "",
                            process: pid,
                            tab: object("CrTb", form: "indx", .init(int32: Int32(t + 1)),
                                        of: object("cwin", form: "indx", .init(int32: Int32(w + 1)), of: .null()))))
                    }
                }
            } catch { failure = error }
        }
        if pages.isEmpty, let failure { throw failure }
        return pages
    }

    /// Corre JavaScript na página e devolve o resultado em texto.
    func run(_ js: String) throws -> String {
        try Self.send("CrSu", "ExJa", to: process, [("----", tab), ("JvSc", .init(string: js))])?.stringValue ?? ""
    }

    // MARK: Eventos Apple

    private static func code(_ s: String) -> FourCharCode { s.utf8.reduce(0) { $0 << 8 | FourCharCode($1) } }

    private static func object(_ cls: String, form: String, _ key: NSAppleEventDescriptor, of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        let r = NSAppleEventDescriptor.record()
        r.setDescriptor(.init(typeCode: code(cls)), forKeyword: code("want"))
        r.setDescriptor(container, forKeyword: code("from"))
        r.setDescriptor(.init(enumCode: code(form)), forKeyword: code("form"))
        r.setDescriptor(key, forKeyword: code("seld"))
        return r.coerce(toDescriptorType: code("obj ")) ?? r
    }

    private static func every(_ cls: String, of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        var all = code("all ")
        let ordinal = NSAppleEventDescriptor(descriptorType: code("abso"), bytes: &all, length: 4)!
        return object(cls, form: "indx", ordinal, of: container)
    }

    private static func get(_ property: String, of target: NSAppleEventDescriptor, _ pid: pid_t) throws -> NSAppleEventDescriptor {
        let p = object("prop", form: "prop", .init(typeCode: code(property)), of: target)
        return try send("core", "getd", to: pid, [("----", p)]) ?? .list()
    }

    private static func send(_ cls: String, _ id: String, to pid: pid_t, _ params: [(String, NSAppleEventDescriptor)]) throws -> NSAppleEventDescriptor? {
        let e = NSAppleEventDescriptor(eventClass: code(cls), eventID: code(id), targetDescriptor: .init(processIdentifier: pid),
                                       returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        for (k, v) in params { e.setParam(v, forKeyword: code(k)) }
        let reply = try e.sendEvent(options: [.waitForReply, .canInteract], timeout: 10)
        if let n = reply.paramDescriptor(forKeyword: code("errn"))?.int32Value, n != 0 {
            throw Failure(errorDescription: reply.paramDescriptor(forKeyword: code("errs")).flatMap(\.stringValue).map { "\($0) (\(n))" } ?? "erro \(n)")
        }
        return reply.paramDescriptor(forKeyword: code("----"))
    }
}
