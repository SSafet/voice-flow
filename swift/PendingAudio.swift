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
    fileprivate static let wavHeaderBytes = 44

    static func directory(root: VoiceFlowPaths = .shared) -> URL {
        root.privateDirectory("pending-audio")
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

    /// What a launch still has to send. A recording whose words already have a row, or that an older
    /// version marked as having no speech, is only put away.
    static func interrupted(delivered: Set<UUID>, days: Int = UserSettings.shared.keepAudioDays,
                            root: VoiceFlowPaths = .shared) -> [PendingRecording] {
        recordings(root: root).filter { recording in
            if recording.status == .empty || delivered.contains(recording.id) {
                KeptAudioStore.keep(runId: recording.id, days: days, root: root)
                return false
            }
            return recording.status == .waiting
        }
    }

    static func pcm(runId: UUID, root: VoiceFlowPaths = .shared) -> Data? {
        (try? Data(contentsOf: file(runId, "wav", root))).map { Data($0.dropFirst(wavHeaderBytes)) }
    }

    fileprivate static func file(_ id: UUID, _ type: String, _ root: VoiceFlowPaths) -> URL {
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

struct KeptRecording: Equatable {
    let id: UUID
    let recordedAt: Date
    let seconds: Double
    let bytes: Int
}

/// The audio of recordings that are finished: their words have a row, or no speech was heard in them.
/// It has a folder of its own, so recovery can never send one again, also not in an older version of the app.
enum KeptAudioStore {
    static let dayChoices = [0, 7, 30, 90]

    static func directory(root: VoiceFlowPaths = .shared) -> URL {
        root.privateDirectory("kept-audio")
    }

    static func keep(runId: UUID, days: Int = UserSettings.shared.keepAudioDays, root: VoiceFlowPaths = .shared) {
        let source = PendingAudioStore.file(runId, "wav", root), target = file(runId, root)
        if days > 0, FileManager.default.fileExists(atPath: source.path) {
            guard rename(source.path, target.path) == 0 else {
                return vflog("kept-audio: could not keep \(runId): \(String(cString: strerror(errno)))")
            }
            chmod(target.path, 0o600)
        }
        PendingAudioStore.remove(runId: runId, root: root)
    }

    static func recordings(root: VoiceFlowPaths = .shared) -> [KeptRecording] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory(root: root), includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: .skipsHiddenFiles)) ?? []
        return urls.compactMap { url in
            guard url.pathExtension == "wav",
                  let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let recordedAt = values.contentModificationDate, let bytes = values.fileSize else { return nil }
            return KeptRecording(
                id: id, recordedAt: recordedAt,
                seconds: Double(max(0, bytes - PendingAudioStore.wavHeaderBytes)) / 32_000, bytes: bytes)
        }.sorted { $0.recordedAt > $1.recordedAt }
    }

    static func expired(days: Int, now: Date = Date(), root: VoiceFlowPaths = .shared) -> [KeptRecording] {
        let oldest = now.addingTimeInterval(-Double(days) * 86_400)
        return recordings(root: root).filter { days == 0 || $0.recordedAt < oldest }
    }

    @discardableResult
    static func expire(days: Int = UserSettings.shared.keepAudioDays, now: Date = Date(),
                       root: VoiceFlowPaths = .shared) -> Int {
        let old = expired(days: days, now: now, root: root)
        remove(old.map(\.id), root: root)
        if !old.isEmpty { vflog("kept-audio: deleted \(old.count) recording(s) older than \(days) day(s)") }
        return old.count
    }

    static func remove(_ ids: [UUID], root: VoiceFlowPaths = .shared) {
        for id in ids { try? FileManager.default.removeItem(at: file(id, root)) }
    }

    static func pcm(runId: UUID, root: VoiceFlowPaths = .shared) -> Data? {
        (try? Data(contentsOf: file(runId, root))).map { Data($0.dropFirst(PendingAudioStore.wavHeaderBytes)) }
    }

    /// The words of one row's recordings, in the order they were spoken.
    static func words(in ids: [UUID], root: VoiceFlowPaths = .shared,
                      transcribe: (Data) async throws -> String) async throws -> String {
        var texts: [String] = []
        for id in ids {
            guard let pcm = pcm(runId: id, root: root) else { continue }
            texts.append(try await transcribe(pcm))
        }
        return texts.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private static func file(_ id: UUID, _ root: VoiceFlowPaths) -> URL {
        directory(root: root).appendingPathComponent("\(id.uuidString).wav")
    }
}
