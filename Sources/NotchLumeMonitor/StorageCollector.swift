import Foundation

public struct Volume: Sendable, Equatable, Identifiable {
    public var id: String          // caminho do ponto de montagem
    public var name: String
    public var total: Int64
    public var available: Int64
    public var isBoot: Bool
    public var used: Int64 { max(0, total - available) }
    public var fraction: Double { total > 0 ? min(1, Double(used) / Double(total)) : 0 }
}

public struct StorageReading: Sendable, Equatable {
    public var volumes: [Volume]
}

public final class StorageCollector: MetricCollector {
    public let name = "armazenamento"
    private var cached: StorageReading?
    private var cachedAt: UInt64 = 0
    /// Os volumes mudam devagar: relê no máximo de 5 em 5 s.
    private let refresh: UInt64 = 5_000_000_000

    public init() {}
    public func reset() { cached = nil }

    public func collect(now: UInt64) -> StorageReading {
        if let cached, now &- cachedAt < refresh { return cached }
        let fresh = StorageReading(volumes: Self.volumes())
        cached = fresh
        cachedAt = now
        return fresh
    }

    /// O disco de arranque e os discos locais externos graváveis (ignora imagens de disco só de leitura).
    public static func volumes() -> [Volume] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeLocalizedNameKey, .volumeTotalCapacityKey,
                                      .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
                                      .volumeIsInternalKey, .volumeIsRootFileSystemKey, .volumeIsLocalKey,
                                      .volumeIsBrowsableKey, .volumeIsReadOnlyKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        var list: [Volume] = []
        for url in urls {
            guard let v = try? url.resourceValues(forKeys: Set(keys)), let total = v.volumeTotalCapacity, total > 0 else { continue }
            let isRoot = v.volumeIsRootFileSystem ?? (url.path == "/")
            if !isRoot {
                guard !(v.volumeIsInternal ?? false), v.volumeIsLocal ?? false, v.volumeIsBrowsable ?? true, !(v.volumeIsReadOnly ?? false) else { continue }
            }
            let available = v.volumeAvailableCapacityForImportantUsage ?? Int64(v.volumeAvailableCapacity ?? 0)
            let name = v.volumeLocalizedName ?? v.volumeName ?? url.lastPathComponent
            list.append(Volume(id: url.path, name: name, total: Int64(total), available: available, isBoot: isRoot))
        }
        return list.sorted { ($0.isBoot ? 0 : 1, $0.name.lowercased()) < ($1.isBoot ? 0 : 1, $1.name.lowercased()) }
    }
}
