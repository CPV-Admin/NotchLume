import Foundation

/// Um nó da tabela de processos: um processo ou um grupo (aplicação). Os totais de um grupo só somam
/// valores realmente lidos; se algum processo do grupo não foi legível, o total é parcial (`*Partial`).
public final class ProcessNode: Identifiable {
    public let id: String
    public var title: String
    public var pid: Int32?
    public var user: String?
    public var cpu: Double?
    public var memory: UInt64?
    public var threads: Int?
    public var cpuPartial = false
    public var memoryPartial = false
    public var threadsPartial = false
    /// Quantos processos o nó representa (1 num processo solto).
    public var processCount = 1
    public var children: [ProcessNode] = []
    public var isGroup: Bool { !children.isEmpty }

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }

    public var nameKey: String { title.lowercased() }
    public var pidKey: Int { pid.map(Int.init) ?? -1 }
    public var userKey: String { user?.lowercased() ?? "" }
    public var cpuKey: Double { cpu ?? -1 }
    public var memoryKey: Double { Double(memory ?? 0) }
    public var threadsKey: Int { threads ?? -1 }

    public convenience init(entry e: ProcessEntry) {
        self.init(id: "p:\(e.id.pid):\(e.id.startSeconds)", title: e.name)
        pid = e.pid
        user = e.user
        cpu = e.cpuPercent
        memory = e.memoryBytes
        threads = e.threads
    }
}

/// Agrupa processos por aplicação, só com APIs públicas e só com o que se consegue verificar:
/// 1. o executável está dentro de um `.app` → grupo desse bundle mais exterior (os helpers do Chrome,
///    do Brave, do Electron… ficam dentro de `X.app/Contents/Frameworks/…` e vão para `X.app`);
/// 2. o executável não está num bundle → grupo pelo caminho do executável (o mesmo programa);
/// 3. caminho ilegível (outro utilizador) → fica solto: nunca se adivinha a que app pertence.
public final class ProcessGrouper {
    private var names: [String: String] = [:]

    public init() {}

    /// O `.app` mais exterior do caminho, ou `nil` se o executável não está num bundle.
    public static func outermostBundlePath(of path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard let index = parts.firstIndex(where: { $0.hasSuffix(".app") && $0.count > 4 }) else { return nil }
        return "/" + parts[...index].joined(separator: "/")
    }

    public func group(_ entries: [ProcessEntry]) -> [ProcessNode] {
        var buckets: [String: [ProcessEntry]] = [:]
        var order: [String] = []
        var loose: [ProcessNode] = []
        for e in entries {
            guard let path = e.path else { loose.append(ProcessNode(entry: e)); continue }
            let key = Self.outermostBundlePath(of: path).map { "app:" + $0 } ?? "exe:" + path
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(e)
        }
        var out = loose
        for key in order {
            let members = buckets[key]!
            // Um grupo de um só processo é o próprio processo (mantém PID e nome real).
            if members.count == 1, !key.hasPrefix("app:") { out.append(ProcessNode(entry: members[0])); continue }
            out.append(makeGroup(key: key, members: members))
        }
        return out
    }

    private func makeGroup(key: String, members: [ProcessEntry]) -> ProcessNode {
        let isApp = key.hasPrefix("app:")
        let location = String(key.dropFirst(isApp ? 4 : 4))
        let node = ProcessNode(id: "g:" + key, title: isApp ? displayName(bundlePath: location) : (location as NSString).lastPathComponent)
        node.children = members.map(ProcessNode.init(entry:))
        node.processCount = members.count
        let users = Set(members.compactMap(\.user))
        node.user = users.count == 1 ? users.first : (users.isEmpty ? nil : "vários")
        (node.cpu, node.cpuPartial) = Self.sum(members.map(\.cpuPercent))
        (node.threads, node.threadsPartial) = Self.sumInt(members.map(\.threads))
        let mem = Self.sumMemory(members.map(\.memoryBytes))
        (node.memory, node.memoryPartial) = mem
        return node
    }

    /// Soma só o que foi lido. `nil` se nenhum membro foi legível; `partial` se faltou algum.
    static func sum(_ values: [Double?]) -> (Double?, Bool) {
        let read = values.compactMap { $0 }
        return (read.isEmpty ? nil : read.reduce(0, +), read.count != values.count && !read.isEmpty)
    }
    static func sumInt(_ values: [Int?]) -> (Int?, Bool) {
        let read = values.compactMap { $0 }
        return (read.isEmpty ? nil : read.reduce(0, +), read.count != values.count && !read.isEmpty)
    }
    static func sumMemory(_ values: [UInt64?]) -> (UInt64?, Bool) {
        let read = values.compactMap { $0 }
        return (read.isEmpty ? nil : read.reduce(0, +), read.count != values.count && !read.isEmpty)
    }

    private func displayName(bundlePath: String) -> String {
        if let cached = names[bundlePath] { return cached }
        let info = Bundle(path: bundlePath)?.infoDictionary
        let fallback = ((bundlePath as NSString).lastPathComponent as NSString).deletingPathExtension
        let name = (info?["CFBundleDisplayName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (info?["CFBundleName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? fallback
        names[bundlePath] = name
        return name
    }
}
