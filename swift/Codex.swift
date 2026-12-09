import Foundation

let AgentBackendCodex = "codex"
let AgentBackendOpenCode = "opencode"
let AgentBackendClaude = "claude"
/// One-release decode/fallback identifier. New settings never write it.
let AgentBackendAPI = "api"

enum CodexBackendError: LocalizedError, Equatable {
    case notInstalled
    case notLoggedIn
    case usageLimit(String)
    case turnFailed(String)
    case threadNotFound(String)
    case runtimeUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .notInstalled:
            return "Codex CLI not found — install it (brew install codex) or pick another runtime in Settings."
        case .notLoggedIn:
            return "Codex isn't signed in — run `codex login` in Terminal to connect your ChatGPT subscription."
        case .usageLimit(let message):
            return message.isEmpty
                ? "Codex subscription limit reached — it resets weekly. Add an API key in Settings for uninterrupted use."
                : message
        case .turnFailed(let message):
            return message
        case .threadNotFound(let id):
            return "Codex thread \(id) is no longer available."
        case .runtimeUnavailable(let message):
            return "Codex over ACP is unavailable: \(message)"
        }
    }
}

enum CodexCLI {
    static func findBinary() -> String? {
        var candidates = [
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
            NSHomeDirectory() + "/.local/bin/codex",
        ]
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            candidates.append(contentsOf: path.split(separator: ":").map { String($0) + "/codex" })
        }
        return candidates.first { !$0.contains(".app/Contents/") && FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func version(binary: String) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binary)
        proc.arguments = ["--version"]
        proc.environment = sanitizedEnvironment()
        let output = Pipe()
        proc.standardOutput = output
        proc.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in exited.signal() }
        guard (try? proc.run()) != nil else { return nil }
        guard exited.wait(timeout: .now() + 5) == .success else {
            proc.terminate()
            return nil
        }
        let text = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return parseVersion(text)
    }

    static func parseVersion(_ text: String) -> String? {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasPrefix("codex-cli "), line.count <= 64 else { return nil }
        return String(line.dropFirst("codex-cli ".count))
    }

    static var isLoggedIn: Bool {
        FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.codex/auth.json")
    }

    static func sanitizedEnvironment(
        source: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        let allowlist = [
            "PATH", "HOME", "CODEX_HOME", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "TZ",
            "SSL_CERT_FILE", "SSL_CERT_DIR", "HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY",
        ]
        var result: [String: String] = [:]
        for key in allowlist where source[key] != nil { result[key] = source[key] }
        return result
    }
}

enum CodexRolloutUsage {
    private static let lock = NSLock()
    private static var paths: [String: URL] = [:]
    static let maxReadBytes = 1_048_576

    static func read(threadID: String, sessionsRoot: URL? = nil) -> AgentContextUsage? {
        guard UUID(uuidString: threadID) != nil else { return nil }
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        let root = sessionsRoot ?? home.appendingPathComponent("sessions")
        let key = root.path + "/" + threadID
        var path = lock.withLock { paths[key] }
        if path == nil || !FileManager.default.fileExists(atPath: path!.path) {
            guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return nil }
            var inspected = 0
            for case let file as URL in files {
                inspected += 1
                if inspected > 20_000 { break }
                if file.lastPathComponent.hasSuffix("-\(threadID).jsonl") {
                    path = file
                    lock.withLock { paths[key] = file }
                    break
                }
            }
        }
        guard let path, let handle = try? FileHandle(forReadingFrom: path) else { return nil }
        defer { try? handle.close() }
        do {
            // Validate identity before reading telemetry from a cached path.
            let head = try handle.read(upToCount: maxReadBytes) ?? Data()
            guard let first = head.split(separator: 0x0A).first,
                  let meta = try? JSONSerialization.jsonObject(with: Data(first)) as? [String: Any],
                  meta["type"] as? String == "session_meta",
                  (meta["payload"] as? [String: Any])?["id"] as? String == threadID else { return nil }
            let end = try handle.seekToEnd()
            try handle.seek(toOffset: end > UInt64(maxReadBytes) ? end - UInt64(maxReadBytes) : 0)
            return decodeTail(try handle.read(upToCount: maxReadBytes) ?? Data())
        } catch { return nil }
    }

    static func decodeTail(_ data: Data) -> AgentContextUsage? {
        for line in data.split(separator: 0x0A).reversed() {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            // An older measurement cannot describe a freshly compacted context.
            if object["type"] as? String == "compacted" { return nil }
            guard object["type"] as? String == "event_msg",
                  let payload = object["payload"] as? [String: Any],
                  payload["type"] as? String == "token_count",
                  let info = payload["info"] as? [String: Any],
                  let last = info["last_token_usage"] as? [String: Any] else { continue }
            return AgentContextUsage.codex(last, window: info["model_context_window"], camelCase: false)
        }
        return nil
    }
}

/// The models the user's Codex CLI offers, read from its own cache
/// (`~/.codex/models_cache.json`) — the composer's model list for Codex.
enum CodexModelCatalog {
    static func visibleSlugs(from data: Data) -> [String] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = object["models"] as? [[String: Any]] else { return [] }
        return models.compactMap { model in
            guard let slug = model["slug"] as? String, !slug.isEmpty,
                  (model["visibility"] as? String ?? "list") != "hide" else { return nil }
            return slug
        }
    }

    private static var cache: (path: String, modified: Date, slugs: [String])?
    private static let cacheLock = NSLock()

    static func installedSlugs() -> [String] {
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"] ?? NSHomeDirectory() + "/.codex"
        let path = home + "/models_cache.json"
        let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
            ?? .distantPast
        if let cached = cacheLock.withLock({ cache }), cached.path == path, cached.modified == modified {
            return cached.slugs
        }
        guard let data = FileManager.default.contents(atPath: path) else { return [] }
        let slugs = visibleSlugs(from: data)
        cacheLock.withLock { cache = (path, modified, slugs) }
        return slugs
    }
}
