import Foundation

let claudeConfig = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].flatMap {
    $0.isEmpty ? nil : ($0 as NSString).expandingTildeInPath
} ?? NSHomeDirectory() + "/.claude", isDirectory: true)

private struct TranscriptEntry: Decodable {
    struct Message: Decodable {
        struct Content: Decodable {
            let type: String
            let text: String?
        }
        let role: String
        let content: [Content]
    }
    let timestamp: String
    let message: Message
}

// Claude Code appends JSON lines. Read from the end so long sessions do not need
// to be loaded into memory. Skip metadata, tool calls and unfinished JSON lines.
func lastAssistantResponse(in url: URL) -> Date? {
    guard let file = try? FileHandle(forReadingFrom: url), var offset = try? file.seekToEnd() else { return nil }
    defer { try? file.close() }
    let decoder = JSONDecoder()
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions.insert(.withFractionalSeconds)
    let wholeSeconds = ISO8601DateFormatter()

    func responseDate(_ line: Data.SubSequence) -> Date? {
        guard let entry = try? decoder.decode(TranscriptEntry.self, from: Data(line)),
              entry.message.role == "assistant",
              entry.message.content.contains(where: {
                  $0.type == "text" && !($0.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              }) else { return nil }
        return fractional.date(from: entry.timestamp) ?? wholeSeconds.date(from: entry.timestamp)
    }

    var carry = Data()
    while offset > 0 {
        let length = Int(min(offset, 64 * 1024))
        offset -= UInt64(length)
        do {
            try file.seek(toOffset: offset)
            guard var chunk = try file.read(upToCount: length), chunk.count == length else { return nil }
            chunk.append(carry)
            var end = chunk.endIndex
            for index in chunk.indices.reversed() where chunk[index] == 0x0A {
                if let date = responseDate(chunk[(index + 1)..<end]) { return date }
                end = index
            }
            carry = Data(chunk[..<end])
        } catch {
            return nil
        }
    }
    return responseDate(carry)
}

func sessionResponses(ids: Set<String>, registry: [String: RegSession], projects: URL) -> [String: Date] {
    let fm = FileManager.default
    var paths: [String: URL] = [:]
    for id in ids {
        guard let cwd = registry[id]?.cwd, !cwd.isEmpty else { continue }
        let project = cwd.replacingOccurrences(of: "[^A-Za-z0-9]", with: "-", options: .regularExpression)
        let url = projects.appendingPathComponent(project).appendingPathComponent("\(id).jsonl")
        if fm.fileExists(atPath: url.path) { paths[id] = url }
    }
    var missing = ids.subtracting(paths.keys)
    if !missing.isEmpty {
        let dirs = (try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? []
        for dir in dirs where (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            for id in missing {
                let url = dir.appendingPathComponent("\(id).jsonl")
                if fm.fileExists(atPath: url.path) {
                    paths[id] = url
                    missing.remove(id)
                }
            }
            if missing.isEmpty { break }
        }
    }
    return paths.compactMapValues(lastAssistantResponse(in:))
}
