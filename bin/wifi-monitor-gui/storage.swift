import CryptoKit
import Foundation

struct SwitchTargetDTO: Codable {
    let ssid: String
    let band: Int
}

struct AutoSwitchSessionState: Codable {
    let autoSwitchEnabled: Bool
    let targets: [SwitchTargetDTO]
    let passwords: [String: String]
}

struct NetworkEvent: Identifiable, Codable {
    let id: UUID
    let date: Date
    let kind: String
    let summary: String
    let detail: String?

    init(id: UUID = UUID(), date: Date = Date(), kind: String, summary: String, detail: String? = nil) {
        self.id = id
        self.date = date
        self.kind = kind
        self.summary = summary
        self.detail = detail
    }

    var kindLabel: String {
        switch kind {
        case "roam": return "ローミング"
        case "band_change": return "帯域切替"
        case "channel_change": return "チャネル変更"
        case "disconnect": return "切断"
        case "reconnect": return "再接続"
        case "gateway_change": return "GW変更"
        case "marker": return "メモ"
        case "nest_reboot": return "Nest再起動"
        case "network_quality": return "速度/RPM"
        case "snapshot": return "地点計測"
        case "auto_switch": return "自動切替"
        case "manual_switch": return "手動切替"
        default: return kind
        }
    }
}

struct SiteSnapshot: Identifiable, Codable {
    let id: UUID
    let date: Date
    let location: String
    let note: String?
    let ssid: String?
    let bssid: String?
    let channel: String?
    let phy: String?
    let rssi: Int?
    let noise: Int?
    let snr: Int?
    let txRate: Double?
    let rxRate: Double?
    let ccaBusy: Double?
    let gatewayRTT: Double?
    let wanRTT: Double?
    let dnsRTT: Double?
    let gatewayLoss5m: String
    let gatewayP95_5m: String
    let wanLoss5m: String
    let wanP95_5m: String
}

struct NetworkQualityResult: Identifiable, Codable {
    let id: UUID
    let date: Date
    let interfaceName: String?
    let ssid: String?
    let bssid: String?
    let channel: String?
    let dlMbps: Double?
    let ulMbps: Double?
    let responsivenessRPM: Int?
    let dlRPM: Int?
    let ulRPM: Int?
    let baseRTTMs: Double?
    let error: String?
}

struct SampleLogRecord: Codable {
    let date: Date
    let interface: String?
    let ssid: String?
    let bssid: String?
    let band: String?
    let channel: Int?
    let width: Int?
    let dfs: Bool?
    let phy: String?
    let rssi: Int?
    let noise: Int?
    let snr: Int?
    let txRate: Double?
    let rxRate: Double?
    let ccaBusy: Double?
    let txFrames: Int?
    let txRetries: Int?
    let gateway: String?
    let gatewayRTT: Double?
    let gatewayStatus: String
    let wanTarget: String
    let wanRTT: Double?
    let wanStatus: String
    let dnsTarget: String
    let dnsRTT: Double?
    let dnsStatus: String
    let duringScan: Bool
}

struct ScanAPRecord: Codable {
    let ssid: String?
    let bssid: String?
    let security: String
    let band: String
    let channel: Int
    let width: Int?
    let occupied: String
    let rssi: Int
    let noise: Int?
    let snr: Int?
    let phy: String
    let utilization: Double?
    let dfs: Bool
}

struct ScanLogRecord: Codable {
    let date: Date
    let connectedBSSID: String?
    let count: Int
    let networks: [ScanAPRecord]
}

struct LatestStateSnapshot: Codable {
    let updatedAt: Date
    let logDirectory: String
    let sample: SampleLogRecord?
    let gatewayLoss5m: String
    let gatewayMedian5m: String
    let gatewayP95_5m: String
    let gatewayMax5m: String
    let wanLoss5m: String
    let wanMedian5m: String
    let wanP95_5m: String
    let wanMax5m: String
    let dnsMedian5m: String
    let dnsP95_5m: String
    let latestScanCount: Int
    let recentEvents: [NetworkEvent]
}

final class TmpLogStore {
    static let directoryURL = URL(fileURLWithPath: "/tmp/wifi-monitor-gui", isDirectory: true)
    static let settingsDirectoryURL: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("WiFiMonitor", isDirectory: true)
    }()

    private let queue = DispatchQueue(label: "local.wifi-monitor-gui.tmplog", qos: .utility)
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    init() {
        queue.async {
            try? FileManager.default.createDirectory(at: Self.directoryURL, withIntermediateDirectories: true)
        }
    }

    func appendSample(_ record: SampleLogRecord) {
        appendJSONLine(record, fileName: "samples.jsonl", maxBytes: 512 * 1024, keepLines: 600)
    }

    func appendScan(_ record: ScanLogRecord) {
        appendJSONLine(record, fileName: "scans.jsonl", maxBytes: 512 * 1024, keepLines: 30)
    }

    func appendEvent(_ event: NetworkEvent) {
        appendJSONLine(event, fileName: "events.jsonl", maxBytes: 256 * 1024, keepLines: 300)
    }

    func appendSnapshot(_ snapshot: SiteSnapshot) {
        appendJSONLine(snapshot, fileName: "snapshots.jsonl", maxBytes: 256 * 1024, keepLines: 200)
    }

    func appendNetworkQuality(_ result: NetworkQualityResult) {
        appendJSONLine(result, fileName: "network_quality.jsonl", maxBytes: 128 * 1024, keepLines: 100)
    }

    func writeLatest(_ state: LatestStateSnapshot) {
        queue.async { [encoder] in
            let fm = FileManager.default
            try? fm.createDirectory(at: Self.directoryURL, withIntermediateDirectories: true)
            let url = Self.directoryURL.appendingPathComponent("latest.json")
            guard let data = try? encoder.encode(state) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    func saveSessionState(_ state: AutoSwitchSessionState) {
        queue.async { [encoder] in
            let fm = FileManager.default
            Self.ensureSettingsDirectory()
            let stateURL = Self.settingsDirectoryURL.appendingPathComponent("settings.enc")
            guard let key = Self.loadOrCreateSessionKey(),
                  let plain = try? encoder.encode(state),
                  let sealed = try? AES.GCM.seal(plain, using: key).combined else { return }
            try? sealed.write(to: stateURL, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stateURL.path)
        }
    }

    func loadSessionState() -> AutoSwitchSessionState? {
        let stateURL = Self.settingsDirectoryURL.appendingPathComponent("settings.enc")
        if let key = Self.loadExistingSessionKey(in: Self.settingsDirectoryURL),
           let combined = try? Data(contentsOf: stateURL),
           let box = try? AES.GCM.SealedBox(combined: combined),
           let plain = try? AES.GCM.open(box, using: key),
           let decoded = try? JSONDecoder().decode(AutoSwitchSessionState.self, from: plain) {
            return decoded
        }
        return nil
    }

    private static func ensureSettingsDirectory() {
        let fm = FileManager.default
        try? fm.createDirectory(at: settingsDirectoryURL, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: settingsDirectoryURL.path)
    }

    private static func loadExistingSessionKey(in dir: URL) -> SymmetricKey? {
        let keyURL = dir.appendingPathComponent(".settings.key")
        guard let raw = try? Data(contentsOf: keyURL), raw.count == 32 else { return nil }
        return SymmetricKey(data: raw)
    }

    private static func loadOrCreateSessionKey() -> SymmetricKey? {
        if let existing = loadExistingSessionKey(in: settingsDirectoryURL) { return existing }
        let fm = FileManager.default
        ensureSettingsDirectory()
        let key = SymmetricKey(size: .bits256)
        let raw = key.withUnsafeBytes { Data($0) }
        let keyURL = settingsDirectoryURL.appendingPathComponent(".settings.key")
        guard (try? raw.write(to: keyURL, options: .atomic)) != nil else { return nil }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)
        return key
    }

    private func appendJSONLine<T: Encodable>(_ value: T, fileName: String, maxBytes: Int, keepLines: Int) {
        queue.async { [encoder] in
            let fm = FileManager.default
            try? fm.createDirectory(at: Self.directoryURL, withIntermediateDirectories: true)
            let url = Self.directoryURL.appendingPathComponent(fileName)
            guard var line = try? encoder.encode(value) else { return }
            line.append(0x0A) // '\n'

            if fm.fileExists(atPath: url.path) {
                if let handle = try? FileHandle(forWritingTo: url) {
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: line)
                    try? handle.close()
                }
            } else {
                try? line.write(to: url, options: .atomic)
            }

            if let attrs = try? fm.attributesOfItem(atPath: url.path),
               let size = attrs[.size] as? Int, size > maxBytes {
                Self.trimFile(at: url, keepLines: keepLines)
            }
        }
    }

    private static func trimFile(at url: URL, keepLines: Int) {
        guard let data = try? Data(contentsOf: url),
              let content = String(data: data, encoding: .utf8) else { return }
        let lines = content.split(separator: "\n", omittingEmptySubsequences: true)
        guard lines.count > keepLines else { return }
        let trimmed = lines.suffix(keepLines).joined(separator: "\n") + "\n"
        try? Data(trimmed.utf8).write(to: url, options: .atomic)
    }
}
