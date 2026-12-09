import CoreLocation
import CoreWLAN
import Foundation
import SwiftUI
import SystemConfiguration

struct Channel {
    let band: Int
    let number: Int
    let width: Int?

    init(_ channel: CWChannel) {
        band = channel.channelBand.rawValue
        number = channel.channelNumber
        width = [1: 20, 2: 40, 3: 80, 4: 160, 5: 320][channel.channelWidth.rawValue]
    }

    var bandLabel: String {
        [1: "2.4 GHz", 2: "5 GHz", 3: "6 GHz"][band] ?? "—"
    }

    var widthLabel: String { width.map { "\($0) MHz" } ?? "—" }

    var label: String { "\(bandLabel) / ch \(number) / \(widthLabel)" }

    var usesDFSBand: Bool { band == 2 && (52...144).contains(number) }
}

struct SwitchTarget: Hashable, Comparable {
    let ssid: String
    let band: Int

    var bandLabel: String { [1: "2.4 GHz", 2: "5 GHz", 3: "6 GHz"][band] ?? "—" }
    var label: String { "\(ssid) (\(bandLabel))" }

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.ssid, lhs.band) < (rhs.ssid, rhs.band)
    }
}

private let physicalModes = ["a", "b", "g", "n", "ac", "ax", "be"]

private func networkName(_ name: String?, data: Data?) -> String? {
    [name, data.flatMap { String(data: $0, encoding: .utf8) }].compactMap { $0 }.first {
        !$0.isEmpty && $0 != "<redacted>" && !$0.utf8.allSatisfy { $0 == 0 }
    }
}

private let protectedModes: [CWSecurity] = [
    .wpa3Transition, .wpa3Personal, .wpa3Enterprise, .wpa2Personal, .wpa2Enterprise,
    .wpaPersonalMixed, .wpaPersonal, .wpaEnterprise, .wpaEnterpriseMixed, .WEP, .dynamicWEP
]

private func accessPointID(_ value: String?) -> String? {
    guard let value, !value.isEmpty, !["<redacted>", "00:00:00:00:00:00", "02:00:00:00:00:00"].contains(value) else {
        return nil
    }
    return value.lowercased()
}

struct WiFiLink {
    let interface: String
    let poweredOn: Bool
    let ssid: String?
    let bssid: String?
    let channel: Channel?
    let rssi: Int?
    let noise: Int?
    let rate: Double?
    let phy: String

    init(_ wifi: CWInterface) {
        interface = wifi.interfaceName ?? ""
        poweredOn = wifi.powerOn()
        ssid = networkName(wifi.ssid(), data: wifi.ssidData())
        bssid = accessPointID(wifi.bssid())
        channel = wifi.wlanChannel().map(Channel.init)
        let signal = wifi.rssiValue()
        let floor = wifi.noiseMeasurement()
        rssi = signal < 0 ? signal : nil
        noise = floor < 0 ? floor : nil
        let transmit = wifi.transmitRate()
        rate = transmit.isFinite && transmit > 0 ? transmit : nil
        let mode = wifi.activePHYMode().rawValue
        phy = (1...physicalModes.count).contains(mode) ? "802.11\(physicalModes[mode - 1])" : "—"
    }

    var snr: Int? {
        guard let rssi, let noise else { return nil }
        return rssi - noise
    }

    var identity: String { "\(interface)|\(bssid ?? ssid ?? "")|\(channel?.label ?? "")" }
}

struct NearbyNetwork: Identifiable {
    let id = UUID()
    let ssid: String?
    let bssid: String?
    let security: String
    let channel: Channel
    let rssi: Int
    let noise: Int?
    let phy: String
    let utilization: Double?
    let occupied: String

    init?(_ network: CWNetwork) {
        guard let wlanChannel = network.wlanChannel else { return nil }
        let info = Channel(wlanChannel)
        channel = info
        ssid = networkName(network.ssid, data: network.ssidData)
        bssid = accessPointID(network.bssid)
        if protectedModes.contains(where: network.supportsSecurity) {
            security = "保護あり"
        } else if network.supportsSecurity(.OWE) {
            security = "OWE"
        } else if network.supportsSecurity(.none) {
            security = "オープン"
        } else {
            security = "—"
        }
        rssi = network.rssiValue
        noise = network.noiseMeasurement < 0 ? network.noiseMeasurement : nil
        phy = physicalModes.enumerated().compactMap { index, label in
            guard let mode = CWPHYMode(rawValue: index + 1), network.supportsPHYMode(mode) else {
                return nil
            }
            return label
        }.joined(separator: "/")

        let elements = Array(network.informationElementData ?? Data())
        var busy: Double?
        var secondary: Int?
        var offset = 0
        while offset + 2 <= elements.count {
            let length = Int(elements[offset + 1])
            let start = offset + 2
            guard start + length <= elements.count else { break }
            switch elements[offset] {
            case 11 where length == 5: // BSS Load
                busy = Double(elements[start + 2]) * 100 / 255
            case 61 where length >= 2: // HT Operation
                let secondaryOffset = elements[start + 1] & 3
                if secondaryOffset == 1 { secondary = Int(elements[start]) + 4 }
                if secondaryOffset == 3 { secondary = Int(elements[start]) - 4 }
            default:
                break
            }
            offset = start + length
        }
        utilization = busy

        let count = (info.width ?? 0) / 20
        if count == 1 {
            occupied = "\(info.number)"
        } else if info.band == 1, count == 2, let secondary {
            occupied = "\(min(info.number, secondary)) + \(max(info.number, secondary))"
        } else if info.band == 3, (2...8).contains(count) {
            let first = 1 + (info.number - 1) / (count * 4) * (count * 4)
            occupied = "\(first)–\(first + (count - 1) * 4)"
        } else if info.band == 2 {
            // CoreWLAN reports the primary channel. Only infer unambiguous 5 GHz blocks.
            let starts = [2: [36, 44, 52, 60, 100, 108, 116, 124, 132, 140, 149, 157, 165, 173],
                          4: [36, 52, 100, 116, 132, 149, 165], 8: [36, 100, 149]]
            if let first = starts[count]?.first(where: {
                (0..<count).contains((info.number - $0) / 4) && info.number >= $0 && (info.number - $0) % 4 == 0
            }) {
                occupied = "\(first)–\(first + (count - 1) * 4)"
            } else {
                occupied = "—"
            }
        } else {
            occupied = "—"
        }
    }

    var snr: Int? { noise.flatMap { rssi < 0 ? rssi - $0 : nil } }
}

struct RadioMetrics {
    let timestamp = Date()
    let busy: Double
    let frames: Int
    let retries: Int
    let receiveRate: Double

    init?(_ line: String) {
        guard line.contains(" LQM: rssi=") else { return nil }
        func value(_ key: String) -> String? {
            let prefix = key + "="
            return line.split(separator: " ").first { $0.hasPrefix(prefix) }.map {
                String($0.dropFirst(prefix.count))
            }
        }
        guard let busy = value("cca").flatMap({ Double($0.dropLast()) }),
              let frames = value("txFrames").flatMap(Int.init),
              let retries = value("txRetrans").flatMap(Int.init),
              let receiveRate = value("rxRate").flatMap({ Double($0.dropLast(4)) }),
              (0...100).contains(busy), frames > 0 else { return nil }
        self.busy = busy
        self.frames = frames
        self.retries = retries
        self.receiveRate = receiveRate
    }
}

struct ScanSnapshot: Identifiable {
    let id = UUID()
    let date = Date()
    let networks: [NearbyNetwork]
    let connectedBSSID: String?
}

enum Ping {
    case reply(Double)
    case noReply
    case unavailable(String)

    var rtt: Double? {
        if case .reply(let time) = self { return time }
        return nil
    }

    var statusCode: String {
        switch self {
        case .reply: return "ok"
        case .noReply: return "no_reply"
        case .unavailable: return "unavailable"
        }
    }

    var label: String {
        switch self {
        case .reply(let time): return String(format: "%.1f ms", time)
        case .noReply: return "応答なし"
        case .unavailable(let reason): return reason
        }
    }
}

struct Sample: Identifiable {
    let id = UUID()
    let date = Date()
    let link: WiFiLink?
    let gateway: String?
    let ping: Ping
    let wanPing: Ping
    let dnsPing: Ping
    let duringScan: Bool
    var radio: RadioMetrics?

    func logRecord(wanTarget: String, dnsTarget: String) -> SampleLogRecord {
        SampleLogRecord(
            date: date,
            interface: link?.interface,
            ssid: link?.ssid,
            bssid: link?.bssid,
            band: link?.channel?.bandLabel,
            channel: link?.channel?.number,
            width: link?.channel?.width,
            dfs: link?.channel?.usesDFSBand,
            phy: link?.phy,
            rssi: link?.rssi,
            noise: link?.noise,
            snr: link?.snr,
            txRate: link?.rate,
            rxRate: radio?.receiveRate,
            ccaBusy: radio?.busy,
            txFrames: radio?.frames,
            txRetries: radio?.retries,
            gateway: gateway,
            gatewayRTT: ping.rtt,
            gatewayStatus: ping.statusCode,
            wanTarget: wanTarget,
            wanRTT: wanPing.rtt,
            wanStatus: wanPing.statusCode,
            dnsTarget: dnsTarget,
            dnsRTT: dnsPing.rtt,
            dnsStatus: dnsPing.statusCode,
            duringScan: duringScan
        )
    }
}

struct QualitySummary {
    let loss: String
    let median: String
    let p95: String
    let maximum: String

    init(samples: [Sample], since cutoff: Date, gateway: String?, selector: (Sample) -> Ping = \.ping) {
        let recent = samples.reversed().prefix { $0.date >= cutoff }.filter {
            !$0.duringScan && gateway != nil && $0.gateway == gateway
        }
        let pings = recent.map(selector)
        let rtt = pings.compactMap(\.rtt).sorted()
        let missed = pings.filter { if case .noReply = $0 { return true }; return false }.count
        let sent = rtt.count + missed
        loss = sent == 0 ? "—" : "\(missed)/\(sent) (\(Int((100 * Double(missed) / Double(sent)).rounded()))%)"
        func percentile(_ fraction: Double) -> String {
            guard !rtt.isEmpty else { return "—" }
            return String(format: "%.1f ms", rtt[Int(ceil(Double(rtt.count) * fraction)) - 1])
        }
        median = percentile(0.5)
        p95 = percentile(0.95)
        maximum = percentile(1)
    }
}

enum WiFiProbe {
    static let wanTarget = "1.1.1.1"
    static let dnsTarget = "cloudflare.com"

    static func scan() throws -> ScanSnapshot {
        guard let wifi = CWWiFiClient.shared().interface(), wifi.powerOn() else {
            throw ScanError.wifiUnavailable
        }
        let networks = try wifi.scanForNetworks(withSSID: nil).compactMap(NearbyNetwork.init)
            .sorted { ($0.bandSort, $0.channel.number, -$0.rssi) < ($1.bandSort, $1.channel.number, -$1.rssi) }
        return ScanSnapshot(networks: networks, connectedBSSID: accessPointID(wifi.bssid()))
    }

    private static func runPing(interface: String, host: String) -> Ping {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/sbin/ping")
        process.arguments = ["-n", "-b", interface, "-c", "1", "-t", "2", "-W", "1200", host]
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            if process.terminationStatus == 0, let marker = output.range(of: "time="),
               let time = Double(output[marker.upperBound...].prefix { $0.isNumber || $0 == "." }) {
                return .reply(time)
            } else if process.terminationStatus == 2 {
                return .noReply
            } else {
                return .unavailable("ping を測定できません")
            }
        } catch {
            return .unavailable("ping を起動できません")
        }
    }

    private static func runDNS(host: String) -> Ping {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/dig")
        process.arguments = ["+noall", "+stats", "+tries=1", "+time=2", host, "A"]
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            if process.terminationStatus == 0, let marker = output.range(of: "Query time: ") {
                let raw = output[marker.upperBound...].prefix { $0.isNumber || $0 == "." }
                if let ms = Double(raw) {
                    return .reply(ms)
                }
            }
            if output.contains("timed out") || output.contains("no servers could be reached") {
                return .noReply
            }
            return .unavailable("DNS 測定不可")
        } catch {
            return .unavailable("dig を起動できません")
        }
    }

    static func sample(duringScan: Bool) -> Sample {
        let link = CWWiFiClient.shared().interface().map(WiFiLink.init)
        guard let link, link.poweredOn, link.channel != nil else {
            let reason = Ping.unavailable("Wi-Fi 未接続")
            return Sample(link: link, gateway: nil, ping: reason, wanPing: reason, dnsPing: reason, duringScan: duringScan)
        }

        let state = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        guard state?["PrimaryInterface"] as? String == link.interface,
              let gateway = state?["Router"] as? String else {
            let reason = Ping.unavailable("Wi-Fi の IPv4 ゲートウェイなし")
            return Sample(link: link, gateway: nil, ping: reason, wanPing: reason, dnsPing: reason, duringScan: duringScan)
        }

        var gatewayResult: Ping = .unavailable("未測定")
        var wanResult: Ping = .unavailable("未測定")
        var dnsResult: Ping = .unavailable("未測定")

        let group = DispatchGroup()
        let queue = DispatchQueue.global(qos: .utility)

        group.enter()
        queue.async {
            gatewayResult = runPing(interface: link.interface, host: gateway)
            group.leave()
        }

        group.enter()
        queue.async {
            wanResult = runPing(interface: link.interface, host: wanTarget)
            group.leave()
        }

        group.enter()
        queue.async {
            dnsResult = runDNS(host: dnsTarget)
            group.leave()
        }

        group.wait()
        return Sample(link: link, gateway: gateway, ping: gatewayResult, wanPing: wanResult,
                      dnsPing: dnsResult, duringScan: duringScan)
    }

    static func runNetworkQuality(interface: String?, link: WiFiLink?) -> NetworkQualityResult {
        struct Payload: Decodable {
            let dl_throughput: Double?
            let ul_throughput: Double?
            let responsiveness: Double?
            let dl_responsiveness: Double?
            let ul_responsiveness: Double?
            let base_rtt: Double?
            let interface_name: String?
        }

        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/networkQuality")
        var args = ["-c"]
        if let interface, !interface.isEmpty {
            args.append(contentsOf: ["-I", interface])
        }
        process.arguments = args
        process.standardOutput = stdout
        process.standardError = stderr

        do {
            try process.run()
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            let errData = stderr.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()

            if process.terminationStatus == 0,
               let payload = try? JSONDecoder().decode(Payload.self, from: data) {
                let dlRPM = payload.dl_responsiveness.map { Int($0.rounded()) }
                let ulRPM = payload.ul_responsiveness.map { Int($0.rounded()) }
                let overallRPM: Int?
                if let resp = payload.responsiveness {
                    overallRPM = Int(resp.rounded())
                } else if let dlRPM, let ulRPM {
                    overallRPM = min(dlRPM, ulRPM)
                } else {
                    overallRPM = dlRPM ?? ulRPM
                }
                return NetworkQualityResult(
                    id: UUID(),
                    date: Date(),
                    interfaceName: payload.interface_name ?? interface,
                    ssid: link?.ssid,
                    bssid: link?.bssid,
                    channel: link?.channel?.label,
                    dlMbps: payload.dl_throughput.map { $0 / 1_000_000 },
                    ulMbps: payload.ul_throughput.map { $0 / 1_000_000 },
                    responsivenessRPM: overallRPM,
                    dlRPM: dlRPM,
                    ulRPM: ulRPM,
                    baseRTTMs: payload.base_rtt,
                    error: nil
                )
            }
            let errText = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return NetworkQualityResult(
                id: UUID(), date: Date(), interfaceName: interface,
                ssid: link?.ssid, bssid: link?.bssid, channel: link?.channel?.label,
                dlMbps: nil, ulMbps: nil, responsivenessRPM: nil, dlRPM: nil, ulRPM: nil, baseRTTMs: nil,
                error: errText.isEmpty ? "networkQuality の実行に失敗しました（code \(process.terminationStatus)）" : errText
            )
        } catch {
            return NetworkQualityResult(
                id: UUID(), date: Date(), interfaceName: interface,
                ssid: link?.ssid, bssid: link?.bssid, channel: link?.channel?.label,
                dlMbps: nil, ulMbps: nil, responsivenessRPM: nil, dlRPM: nil, ulRPM: nil, baseRTTMs: nil,
                error: error.localizedDescription
            )
        }
    }

    static func switchNetwork(interface: String, target: SwitchTarget, currentSSID: String?, password: String?) -> Result<String, Error> {
        var coreWLANError: String?
        if let wifi = CWWiFiClient.shared().interface(), wifi.powerOn() {
            do {
                let found = try wifi.scanForNetworks(withSSID: Data(target.ssid.utf8))
                let matchingBand = found.filter { $0.wlanChannel?.channelBand.rawValue == target.band }
                if let best = matchingBand.max(by: { $0.rssiValue < $1.rssiValue }) {
                    let pass = (password?.isEmpty == false) ? password : nil
                    try wifi.associate(to: best, password: pass)
                    let bssid = accessPointID(best.bssid) ?? target.bandLabel
                    return .success("BSSID指定: \(bssid) / \(best.rssiValue) dBm")
                } else {
                    coreWLANError = "\(target.label) のアクセスポイントが見つかりませんでした"
                }
            } catch {
                coreWLANError = error.localizedDescription
            }
        }

        if target.ssid == currentSSID {
            let hint = (password?.isEmpty ?? true)
                ? "同一SSIDの帯域指定（\(target.label)）には起動中パスワード入力が必要です"
                : (coreWLANError ?? "\(target.label) への帯域指定接続に失敗しました")
            return .failure(SwitchError.failed(hint))
        }

        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
        var args = ["-setairportnetwork", interface, target.ssid]
        if let password, !password.isEmpty {
            args.append(password)
        }
        process.arguments = args
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            process.waitUntilExit()
            if process.terminationStatus == 0 && !output.localizedCaseInsensitiveContains("Could not find")
                && !output.localizedCaseInsensitiveContains("Failed") && !output.localizedCaseInsensitiveContains("Error") {
                return .success("SSID切替（networksetup）")
            }
            if output.contains("-3900") && (password?.isEmpty ?? true) {
                return .failure(SwitchError.failed("パスワード未設定のため切替できません（下の切替用パス欄に入力してください）"))
            }
            let message = output.isEmpty ? "networksetup が終了コード \(process.terminationStatus) で失敗しました" : output
            return .failure(SwitchError.failed(message))
        } catch {
            return .failure(error)
        }
    }

    private enum SwitchError: LocalizedError {
        case failed(String)
        var errorDescription: String? {
            if case .failed(let message) = self { return message }
            return nil
        }
    }

    static func watchRadio(_ receive: @escaping @MainActor (RadioMetrics) -> Void) async {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        process.arguments = ["stream", "--style", "compact", "--level", "info", "--predicate",
                             "process == \"airportd\" AND eventMessage CONTAINS \"LQM: rssi=\""]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return }

        await withTaskCancellationHandler {
            do {
                for try await line in pipe.fileHandleForReading.bytes.lines {
                    guard !Task.isCancelled else { break }
                    if let metrics = RadioMetrics(line) { await receive(metrics) }
                }
            } catch {
                // Unified logs can restrict this metric. Link and ping sampling continue.
            }
            if process.isRunning { process.terminate() }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    private enum ScanError: LocalizedError {
        case wifiUnavailable
        var errorDescription: String? { "Wi-Fi インターフェースを利用できません" }
    }
}

private extension NearbyNetwork {
    var bandSort: Int { channel.band == 0 ? Int.max : channel.band }
}

@MainActor
final class Monitor: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    enum Tab { case nearby, history, diagnostics, nest }

    @Published private(set) var scans: [ScanSnapshot] = []
    @Published private(set) var samples: [Sample] = []
    @Published private(set) var events: [NetworkEvent] = []
    @Published private(set) var snapshots: [SiteSnapshot] = []
    @Published private(set) var qualityTests: [NetworkQualityResult] = []
    @Published private(set) var runningQualityTest = false
    @Published private(set) var scanError: String?
    @Published private(set) var scanning = false
    @Published private(set) var locationStatus: CLAuthorizationStatus = .notDetermined
    @Published var paused = false {
        didSet {
            if paused {
                monitoringTask?.cancel()
                monitoringTask = nil
            } else {
                startMonitoring()
            }
        }
    }
    @Published var band = 0
    @Published var search = ""
    @Published var selectedTab: Tab = .nearby
    @Published var focusSearch = false
    @Published var selectedScan: UUID?
    @Published var showingGuide = false
    @Published var markerText = ""
    @Published var snapshotLocation = ""
    @Published var snapshotNote = ""
    @Published var autoSwitchEnabled = false {
        didSet {
            if !autoSwitchEnabled { degradedStreak = 0 }
            if !restoringSession { persistSessionState() }
        }
    }
    @Published var autoSwitchTargets: Set<SwitchTarget> = []
    @Published var passwordTargetSSID = ""
    @Published var passwordInput = ""
    @Published private(set) var ssidPasswords: [String: String] = [:]
    @Published private(set) var switchingTarget: SwitchTarget?
    @Published private(set) var lastSwitchStatus: String?

    private let location = CLLocationManager()
    private let logStore = TmpLogStore()
    private var monitoringTask: Task<Void, Never>?
    private var radio: RadioMetrics?
    private var refreshAfterPermission = false
    private var lastAutoSwitchAt: Date?
    private var degradedStreak = 0
    private var restoringSession = false
    private let autoSwitchCooldown: TimeInterval = 90

    override init() {
        super.init()
        location.delegate = self
        locationStatus = location.authorizationStatus
        restoreSessionState()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        locationStatus = manager.authorizationStatus
        if locationStatus == .authorizedAlways {
            selectedScan = nil
            if scanning {
                refreshAfterPermission = true
            } else {
                Task { await scan() }
            }
        }
    }

    func requestLocation() { location.requestWhenInUseAuthorization() }

    func scan() async {
        guard !scanning else { return }
        scanning = true
        defer {
            scanning = false
            if refreshAfterPermission {
                refreshAfterPermission = false
                Task { await scan() }
            }
        }
        do {
            let snapshot = try await Task.detached(priority: .utility) { try WiFiProbe.scan() }.value
            scans.append(snapshot)
            if scans.count > 180 {
                let removed = scans.removeFirst()
                if removed.id == selectedScan { selectedScan = nil }
            }
            scanError = nil
            logStore.appendScan(ScanLogRecord(
                date: snapshot.date,
                connectedBSSID: snapshot.connectedBSSID,
                count: snapshot.networks.count,
                networks: snapshot.networks.map {
                    ScanAPRecord(
                        ssid: $0.ssid, bssid: $0.bssid, security: $0.security,
                        band: $0.channel.bandLabel, channel: $0.channel.number,
                        width: $0.channel.width, occupied: $0.occupied,
                        rssi: $0.rssi, noise: $0.noise, snr: $0.snr,
                        phy: $0.phy, utilization: $0.utilization, dfs: $0.channel.usesDFSBand
                    )
                }
            ))
            writeLatestSnapshot()
        } catch {
            scanError = error.localizedDescription
        }
    }

    func startMonitoring() {
        guard !paused, monitoringTask == nil else { return }
        monitoringTask = Task {
            async let nearby: () = monitorNearby()
            async let link: () = monitorLink()
            async let radio: () = monitorRadio()
            _ = await (nearby, link, radio)
        }
    }

    private func monitorNearby() async {
        while !Task.isCancelled {
            if !paused { await scan() }
            try? await Task.sleep(for: .seconds(60))
        }
    }

    private func monitorLink() async {
        while !Task.isCancelled {
            if !paused {
                let duringScan = scanning
                var current = await Task.detached(priority: .utility) {
                    WiFiProbe.sample(duringScan: duringScan)
                }.value
                if Task.isCancelled { return }
                let previous = samples.last
                if current.link?.channel != nil, previous?.link?.identity == current.link?.identity,
                   let radio, (0..<15).contains(current.date.timeIntervalSince(radio.timestamp)) {
                    current.radio = radio
                } else if previous?.link?.identity != current.link?.identity {
                    radio = nil
                }
                samples.append(current)
                if samples.count > 4_320 { samples.removeFirst(samples.count - 4_320) }

                detectTransitionEvents(from: previous, to: current)
                logStore.appendSample(current.logRecord(wanTarget: WiFiProbe.wanTarget, dnsTarget: WiFiProbe.dnsTarget))
                writeLatestSnapshot()
                await evaluateAutoSwitch(for: current)
            }
            try? await Task.sleep(for: .seconds(5))
        }
    }

    private func monitorRadio() async {
        await WiFiProbe.watchRadio { [weak self] metrics in
            if self?.paused == false { self?.radio = metrics }
        }
    }

    func recordEvent(kind: String, summary: String, detail: String? = nil) {
        let event = NetworkEvent(kind: kind, summary: summary, detail: detail)
        events.append(event)
        if events.count > 500 { events.removeFirst(events.count - 500) }
        logStore.appendEvent(event)
        writeLatestSnapshot()
    }

    func addMarker(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let context = [latest?.link?.ssid, latest?.link?.bssid, latest?.link?.channel?.label]
            .compactMap { $0 }.joined(separator: " · ")
        recordEvent(kind: "marker", summary: trimmed, detail: context.isEmpty ? nil : context)
    }

    func captureSnapshot(location: String, note: String = "") {
        let loc = location.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !loc.isEmpty else { return }
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let current = latest
        let gw = quality
        let wan = wanQuality
        let snap = SiteSnapshot(
            id: UUID(),
            date: Date(),
            location: loc,
            note: trimmedNote.isEmpty ? nil : trimmedNote,
            ssid: current?.link?.ssid,
            bssid: current?.link?.bssid,
            channel: current?.link?.channel?.label,
            phy: current?.link?.phy,
            rssi: current?.link?.rssi,
            noise: current?.link?.noise,
            snr: current?.link?.snr,
            txRate: current?.link?.rate,
            rxRate: current?.radio?.receiveRate,
            ccaBusy: current?.radio?.busy,
            gatewayRTT: current?.ping.rtt,
            wanRTT: current?.wanPing.rtt,
            dnsRTT: current?.dnsPing.rtt,
            gatewayLoss5m: gw.loss,
            gatewayP95_5m: gw.p95,
            wanLoss5m: wan.loss,
            wanP95_5m: wan.p95
        )
        snapshots.append(snap)
        if snapshots.count > 200 { snapshots.removeFirst(snapshots.count - 200) }
        logStore.appendSnapshot(snap)
        let summary = "地点スナップショット: \(loc)"
        let detail = [snap.bssid, snap.channel, snap.rssi.map { "\($0) dBm" }]
            .compactMap { $0 }.joined(separator: " · ")
        recordEvent(kind: "snapshot", summary: summary, detail: detail.isEmpty ? nil : detail)
    }

    func removeSnapshot(_ id: UUID) {
        snapshots.removeAll { $0.id == id }
    }

    func runNetworkQualityTest() async {
        guard !runningQualityTest else { return }
        runningQualityTest = true
        let currentLink = latest?.link
        let interface = currentLink?.interface
        defer { runningQualityTest = false }

        let result = await Task.detached(priority: .utility) {
            WiFiProbe.runNetworkQuality(interface: interface, link: currentLink)
        }.value

        qualityTests.append(result)
        if qualityTests.count > 50 { qualityTests.removeFirst(qualityTests.count - 50) }
        logStore.appendNetworkQuality(result)

        if let error = result.error {
            recordEvent(kind: "network_quality", summary: "networkQuality 失敗", detail: error)
        } else {
            let dl = result.dlMbps.map { String(format: "DL %.1f Mbps", $0) } ?? "DL —"
            let ul = result.ulMbps.map { String(format: "UL %.1f Mbps", $0) } ?? "UL —"
            let rpm = result.responsivenessRPM.map { "RPM \($0)" } ?? "RPM —"
            recordEvent(kind: "network_quality", summary: "\(dl) / \(ul) / \(rpm)", detail: result.channel)
        }
    }

    var autoSwitchSSIDList: [String] {
        Array(Set(autoSwitchTargets.map(\.ssid))).sorted()
    }

    func toggleAutoSwitchTarget(_ target: SwitchTarget) {
        if autoSwitchTargets.contains(target) {
            autoSwitchTargets.remove(target)
        } else {
            autoSwitchTargets.insert(target)
            if passwordTargetSSID.isEmpty {
                passwordTargetSSID = target.ssid
            }
        }
        if !autoSwitchSSIDList.contains(passwordTargetSSID) {
            passwordTargetSSID = autoSwitchSSIDList.first ?? ""
        }
        degradedStreak = 0
        persistSessionState()
    }

    func setSessionPassword(for ssid: String, password: String) {
        guard !ssid.isEmpty else { return }
        if password.isEmpty {
            ssidPasswords.removeValue(forKey: ssid)
            lastSwitchStatus = "\(ssid) の一時パスワードを消去しました"
        } else {
            ssidPasswords[ssid] = password
            lastSwitchStatus = "\(ssid) のパスワードを設定しました（ローカル暗号化保存）"
        }
        persistSessionState()
    }

    private func persistSessionState() {
        let state = AutoSwitchSessionState(
            autoSwitchEnabled: autoSwitchEnabled,
            targets: autoSwitchTargets.sorted().map { SwitchTargetDTO(ssid: $0.ssid, band: $0.band) },
            passwords: ssidPasswords
        )
        logStore.saveSessionState(state)
    }

    private func restoreSessionState() {
        guard let state = logStore.loadSessionState() else { return }
        restoringSession = true
        autoSwitchTargets = Set(state.targets.map { SwitchTarget(ssid: $0.ssid, band: $0.band) })
        ssidPasswords = state.passwords
        passwordTargetSSID = autoSwitchSSIDList.first ?? ""
        autoSwitchEnabled = state.autoSwitchEnabled
        restoringSession = false
    }

    func switchToTarget(_ target: SwitchTarget, automatic: Bool, reason: String) async {
        guard switchingTarget == nil else { return }
        let interface = latest?.link?.interface ?? CWWiFiClient.shared().interface()?.interfaceName ?? "en0"
        guard !interface.isEmpty else { return }

        let currentSSID = latest?.link?.ssid
        let currentBandLabel = latest?.link?.channel?.bandLabel
        let currentDesc = currentSSID.map { ssid in
            currentBandLabel.map { "\(ssid) (\($0))" } ?? ssid
        } ?? "未接続"
        let password = ssidPasswords[target.ssid]

        switchingTarget = target
        lastSwitchStatus = "\(target.label) へ切替中…"
        defer { switchingTarget = nil }

        let result = await Task.detached(priority: .utility) {
            WiFiProbe.switchNetwork(interface: interface, target: target, currentSSID: currentSSID, password: password)
        }.value

        let kind = automatic ? "auto_switch" : "manual_switch"
        switch result {
        case .success(let method):
            if automatic { lastAutoSwitchAt = Date() }
            degradedStreak = 0
            lastSwitchStatus = "\(target.label) へ切替完了（\(method)）"
            recordEvent(kind: kind, summary: "\(currentDesc) → \(target.label)", detail: "\(reason) / \(method)")
        case .failure(let error):
            if automatic { lastAutoSwitchAt = Date() }
            degradedStreak = 0
            lastSwitchStatus = "\(target.label) への切替失敗: \(error.localizedDescription)"
            recordEvent(kind: kind, summary: "\(target.label) への切替失敗", detail: error.localizedDescription)
        }
    }

    private func candidateScore(for ap: NearbyNetwork) -> Int {
        let bonus = ap.channel.band == 3 ? 30 : (ap.channel.band == 2 ? 25 : 0)
        return ap.rssi + bonus
    }

    private func bestCandidate(excluding currentTarget: SwitchTarget?, currentSSID: String?) -> (target: SwitchTarget, ap: NearbyNetwork, score: Int)? {
        guard let latestScan = scans.last else { return nil }
        var best: (target: SwitchTarget, ap: NearbyNetwork, score: Int)?
        for ap in latestScan.networks {
            guard let ssid = ap.ssid else { continue }
            let target = SwitchTarget(ssid: ssid, band: ap.channel.band)
            guard autoSwitchTargets.contains(target), target != currentTarget else { continue }
            let minRSSI = ap.channel.band >= 2 ? -76 : -78
            guard ap.rssi >= minRSSI else { continue }
            // Skip same-SSID band switch in auto mode if no in-memory password is set.
            if ssid == currentSSID && (ssidPasswords[ssid]?.isEmpty ?? true) {
                continue
            }
            let score = candidateScore(for: ap)
            if best == nil || score > best!.score {
                best = (target, ap, score)
            }
        }
        return best
    }

    private func evaluateAutoSwitch(for sample: Sample) async {
        guard autoSwitchEnabled, !autoSwitchTargets.isEmpty, switchingTarget == nil,
              !runningQualityTest, !sample.duringScan else { return }
        if let last = lastAutoSwitchAt, Date().timeIntervalSince(last) < autoSwitchCooldown {
            return
        }

        let connected = sample.link?.poweredOn == true && sample.link?.channel != nil
        let currentSSID = sample.link?.ssid
        let currentBand = sample.link?.channel?.band ?? 0
        let currentTarget: SwitchTarget? = (connected && currentSSID != nil && currentBand > 0)
            ? SwitchTarget(ssid: currentSSID!, band: currentBand)
            : nil

        if !connected {
            degradedStreak += 1
            if degradedStreak >= 2, let candidate = bestCandidate(excluding: nil, currentSSID: nil) {
                let reason = "未接続のため \(candidate.target.label) \(candidate.ap.rssi) dBm へ切替"
                await switchToTarget(candidate.target, automatic: true, reason: reason)
            }
            return
        }

        guard let candidate = bestCandidate(excluding: currentTarget, currentSSID: currentSSID) else {
            degradedStreak = 0
            return
        }

        let currentRSSI = sample.link?.rssi ?? -90
        let currentBonus = currentBand == 3 ? 30 : (currentBand == 2 ? 25 : 0)
        let currentScore = currentRSSI + currentBonus
        let currentUnchecked = currentTarget.map { !autoSwitchTargets.contains($0) } ?? true
        let hasLoss = (sample.ping.statusCode == "no_reply" || sample.wanPing.statusCode == "no_reply")
        let highGWRTT = (sample.ping.rtt ?? 0) >= 80
        let stuckOn24WhileBetter5G = (currentBand == 1 && candidate.target.band >= 2 && candidate.ap.rssi >= -68)
        let muchStrongerOther = (currentRSSI <= -76 && candidate.score >= currentScore + 12)

        let degradedReason: String?
        if currentUnchecked {
            degradedReason = "現在接続（\(currentTarget?.label ?? "—")）が候補外（候補 \(candidate.target.label) \(candidate.ap.rssi) dBm）"
        } else if hasLoss {
            degradedReason = "応答なし（ロス検知）"
        } else if highGWRTT {
            degradedReason = String(format: "GW遅延 %.0f ms", sample.ping.rtt ?? 0)
        } else if stuckOn24WhileBetter5G {
            degradedReason = "2.4GHz停滞（候補 \(candidate.target.label) \(candidate.ap.rssi) dBm）"
        } else if muchStrongerOther {
            degradedReason = "電波弱 \(currentRSSI) dBm（候補 \(candidate.target.label) \(candidate.ap.rssi) dBm）"
        } else {
            degradedReason = nil
        }

        if let reason = degradedReason {
            degradedStreak += 1
            if degradedStreak >= 3 {
                await switchToTarget(candidate.target, automatic: true, reason: reason)
            }
        } else {
            degradedStreak = 0
        }
    }

    private func detectTransitionEvents(from previous: Sample?, to current: Sample) {
        guard let previous else { return }
        let prevConnected = previous.link?.poweredOn == true && previous.link?.channel != nil
        let currConnected = current.link?.poweredOn == true && current.link?.channel != nil

        if prevConnected && !currConnected {
            let prevDesc = [previous.link?.ssid, previous.link?.bssid, previous.link?.channel?.label]
                .compactMap { $0 }.joined(separator: " · ")
            recordEvent(kind: "disconnect", summary: "Wi-Fi 切断", detail: prevDesc.isEmpty ? nil : "直前: \(prevDesc)")
            return
        }
        if !prevConnected && currConnected {
            let currDesc = [current.link?.ssid, current.link?.bssid, current.link?.channel?.label]
                .compactMap { $0 }.joined(separator: " · ")
            recordEvent(kind: "reconnect", summary: "Wi-Fi 再接続", detail: currDesc.isEmpty ? nil : currDesc)
            return
        }
        guard prevConnected && currConnected, let prevLink = previous.link, let currLink = current.link else { return }

        if let prevBSSID = prevLink.bssid, let currBSSID = currLink.bssid, prevBSSID != currBSSID {
            let chChange = prevLink.channel?.label == currLink.channel?.label
                ? (currLink.channel?.label ?? "—")
                : "\(prevLink.channel?.label ?? "—") → \(currLink.channel?.label ?? "—")"
            recordEvent(kind: "roam", summary: "BSSID 切替: \(prevBSSID) → \(currBSSID)", detail: chChange)
        } else if let prevCh = prevLink.channel, let currCh = currLink.channel {
            if prevCh.band != currCh.band {
                recordEvent(kind: "band_change",
                            summary: "帯域切替: \(prevCh.bandLabel) → \(currCh.bandLabel)",
                            detail: "\(prevCh.label) → \(currCh.label)")
            } else if prevCh.number != currCh.number || prevCh.width != currCh.width {
                let dfsNote = currCh.usesDFSBand ? " (DFS)" : ""
                recordEvent(kind: "channel_change",
                            summary: "チャネル変更: \(prevCh.label) → \(currCh.label)\(dfsNote)",
                            detail: currLink.bssid)
            }
        }

        if previous.gateway != current.gateway, (previous.gateway != nil || current.gateway != nil) {
            recordEvent(kind: "gateway_change",
                        summary: "ゲートウェイ変更: \(previous.gateway ?? "なし") → \(current.gateway ?? "なし")",
                        detail: currLink.bssid)
        }
    }

    private func writeLatestSnapshot() {
        let gw = quality
        let wan = wanQuality
        let dns = dnsQuality
        let state = LatestStateSnapshot(
            updatedAt: Date(),
            logDirectory: TmpLogStore.directoryURL.path,
            sample: latest?.logRecord(wanTarget: WiFiProbe.wanTarget, dnsTarget: WiFiProbe.dnsTarget),
            gatewayLoss5m: gw.loss,
            gatewayMedian5m: gw.median,
            gatewayP95_5m: gw.p95,
            gatewayMax5m: gw.maximum,
            wanLoss5m: wan.loss,
            wanMedian5m: wan.median,
            wanP95_5m: wan.p95,
            wanMax5m: wan.maximum,
            dnsMedian5m: dns.median,
            dnsP95_5m: dns.p95,
            latestScanCount: scans.last?.networks.count ?? 0,
            recentEvents: Array(events.suffix(20))
        )
        logStore.writeLatest(state)
    }

    var latest: Sample? { samples.last }

    var displayedScan: ScanSnapshot? {
        scans.first { $0.id == selectedScan } ?? scans.last
    }

    var nearby: [NearbyNetwork] { displayedScan?.networks ?? [] }

    var quality: QualitySummary {
        QualitySummary(samples: samples, since: Date().addingTimeInterval(-300), gateway: latest?.gateway, selector: \.ping)
    }

    var wanQuality: QualitySummary {
        QualitySummary(samples: samples, since: Date().addingTimeInterval(-300), gateway: latest?.gateway, selector: \.wanPing)
    }

    var dnsQuality: QualitySummary {
        QualitySummary(samples: samples, since: Date().addingTimeInterval(-300), gateway: latest?.gateway, selector: \.dnsPing)
    }
}
