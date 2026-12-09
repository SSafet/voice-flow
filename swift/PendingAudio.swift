import Foundation

struct PendingRecording: Equatable {
    enum Status: Codable, Equatable {
        case waiting
        case failed(String)
        case empty
    }

    let id: UUID
    let recordedAt: Date
    let seconds: Double
    let status: Status
    let screenshot: URL?
}

enum PendingAudioStore {
    static let emptyLimit = 50
    private static let wavHeaderBytes = 44

    static func directory(root: VoiceFlowPaths = .shared) -> URL {
        root.directory("pending-audio")
    }

    static func save(pcm: Data, runId: UUID, sampleRate: Int = 16_000, root: VoiceFlowPaths = .shared) {
        do {
            try wavData(pcm: pcm, sampleRate: sampleRate).write(to: file(runId, "wav", root), options: .atomic)
        } catch {
            vflog("pending-audio: save failed for \(runId): \(error)")
        }
    }

    static func openForAppending(runId: UUID, root: VoiceFlowPaths = .shared) -> FileHandle? {
        let handle = try? FileHandle(forWritingTo: file(runId, "wav", root))
        _ = try? handle?.seekToEnd()
        return handle
    }

    static func attach(screenshot png: Data, runId: UUID, root: VoiceFlowPaths = .shared) {
        guard FileManager.default.fileExists(atPath: file(runId, "wav", root).path) else { return }
        do {
            try png.write(to: file(runId, "png", root), options: .atomic)
        } catch {
            vflog("pending-audio: screenshot save failed for \(runId): \(error)")
        }
    }

    static func mark(_ status: PendingRecording.Status, runId: UUID, root: VoiceFlowPaths = .shared) {
        do {
            try JSONEncoder().encode(status).write(to: file(runId, "json", root), options: .atomic)
        } catch {
            vflog("pending-audio: status save failed for \(runId): \(error)")
        }
        let empties = recordings(root: root).filter { $0.status == .empty }
        empties.dropFirst(emptyLimit).forEach { remove(runId: $0.id, root: root) }
    }

    static func remove(runId: UUID, root: VoiceFlowPaths = .shared) {
        for type in ["wav", "json", "png"] {
            try? FileManager.default.removeItem(at: file(runId, type, root))
        }
    }

    static func recordings(root: VoiceFlowPaths = .shared) -> [PendingRecording] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory(root: root), includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: .skipsHiddenFiles)) ?? []
        return urls.compactMap { url in
            guard url.pathExtension == "wav",
                  let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            else { return nil }
            let status = (try? Data(contentsOf: file(id, "json", root)))
                .flatMap { try? JSONDecoder().decode(PendingRecording.Status.self, from: $0) }
            let screenshot = file(id, "png", root)
            return PendingRecording(
                id: id, recordedAt: values.contentModificationDate ?? .distantPast,
                seconds: Double(max(0, (values.fileSize ?? 0) - wavHeaderBytes)) / 32_000,
                status: status ?? .waiting,
                screenshot: FileManager.default.fileExists(atPath: screenshot.path) ? screenshot : nil)
        }.sorted { $0.recordedAt > $1.recordedAt }
    }

    static func pcm(runId: UUID, root: VoiceFlowPaths = .shared) -> Data? {
        (try? Data(contentsOf: file(runId, "wav", root))).map { Data($0.dropFirst(wavHeaderBytes)) }
    }

    private static func file(_ id: UUID, _ type: String, _ root: VoiceFlowPaths) -> URL {
        directory(root: root).appendingPathComponent("\(id.uuidString).\(type)")
    }

    static func wavData(pcm: Data, sampleRate: Int) -> Data {
        var data = Data()
        func append(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func append(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let byteRate = UInt32(sampleRate * 2)
        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36 + pcm.count))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        append(UInt32(16))            // fmt chunk size
        append(UInt16(1))             // PCM
        append(UInt16(1))             // mono
        append(UInt32(sampleRate))
        append(byteRate)
        append(UInt16(2))             // block align
        append(UInt16(16))            // bits per sample
        data.append(contentsOf: Array("data".utf8))
        append(UInt32(pcm.count))
        data.append(pcm)
        return data
    }
}
