import Foundation

public enum ShareTransfer {
    /// Envia os ficheiros (depois do "accept"). Lê aos bocados: nunca o ficheiro todo em memória.
    public static func send(_ channel: ShareChannel, urls: [URL], progress: @escaping @Sendable (Int64) -> Void) async throws {
        var total: Int64 = 0
        for url in urls {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            while let chunk = try handle.read(upToCount: ShareChannel.chunkSize), !chunk.isEmpty {
                try Task.checkCancellation()
                try await channel.sendChunk(chunk)
                total += Int64(chunk.count)
                progress(total)
            }
        }
        try await channel.sendMessage(ShareMessage("done"))
        guard try await channel.receiveMessage().t == "ok" else { throw ShareError.protocolError("sem confirmação") }
    }

    /// Recebe para a pasta dada. Escreve num ficheiro escondido e só muda o nome no fim;
    /// se falhar a meio, não fica lixo.
    public static func receive(_ channel: ShareChannel, files: [ShareFileInfo], into folder: URL,
                               progress: @escaping @Sendable (Int64) -> Void) async throws -> [URL] {
        let fm = FileManager.default
        var result: [URL] = []
        var parts: [URL] = []
        var total: Int64 = 0
        var pending = Data()
        do {
            for file in files {
                let part = folder.appendingPathComponent(".nlshare-\(UUID().uuidString).part")
                fm.createFile(atPath: part.path, contents: nil)
                parts.append(part)
                let handle = try FileHandle(forWritingTo: part)
                defer { try? handle.close() }
                var written: Int64 = 0
                while written < file.size {
                    try Task.checkCancellation()
                    if pending.isEmpty {
                        guard case .chunk(let c) = try await channel.receiveFrame() else { throw ShareError.cancelled }
                        pending = c
                    }
                    let take = Int(min(Int64(pending.count), file.size - written))
                    try handle.write(contentsOf: pending.prefix(take))
                    pending = Data(pending.dropFirst(take))
                    written += Int64(take)
                    total += Int64(take)
                    progress(total)
                }
            }
            guard pending.isEmpty, try await channel.receiveMessage().t == "done" else {
                throw ShareError.protocolError("dados a mais")
            }
            for (file, part) in zip(files, parts) {
                let url = ShareFiles.freeURL(in: folder, name: ShareFiles.safeName(file.name))
                try fm.moveItem(at: part, to: url)
                result.append(url)
            }
        } catch {
            parts.forEach { try? fm.removeItem(at: $0) }
            result.forEach { try? fm.removeItem(at: $0) }
            throw error
        }
        try await channel.sendMessage(ShareMessage("ok"))
        return result
    }
}
