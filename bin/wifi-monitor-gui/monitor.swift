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
                busy = Double(elements[start + 2]) / 255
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
    let duringScan: Bool
    var radio: RadioMetrics?
}

struct QualitySummary {
    let loss: String
    let median: String
    let p95: String
    let maximum: String

    init(samples: [Sample], since cutoff: Date, gateway: String?) {
        let recent = samples.reversed().prefix { $0.date >= cutoff }.filter {
            !$0.duringScan && gateway != nil && $0.gateway == gateway
        }
        let rtt = recent.compactMap(\.ping.rtt).sorted()
        let missed = recent.filter { if case .noReply = $0.ping { return true }; return false }.count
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
    static func scan() throws -> ScanSnapshot {
        guard let wifi = CWWiFiClient.shared().interface(), wifi.powerOn() else {
            throw ScanError.wifiUnavailable
        }
        let networks = try wifi.scanForNetworks(withSSID: nil).compactMap(NearbyNetwork.init)
            .sorted { ($0.bandSort, $0.channel.number, -$0.rssi) < ($1.bandSort, $1.channel.number, -$1.rssi) }
        return ScanSnapshot(networks: networks, connectedBSSID: accessPointID(wifi.bssid()))
    }

    static func sample(duringScan: Bool) -> Sample {
        let link = CWWiFiClient.shared().interface().map(WiFiLink.init)
        guard let link, link.poweredOn, link.channel != nil else {
            return Sample(link: link, gateway: nil, ping: .unavailable("Wi-Fi 未接続"), duringScan: duringScan)
        }

        let state = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        guard state?["PrimaryInterface"] as? String == link.interface,
              let gateway = state?["Router"] as? String else {
            return Sample(link: link, gateway: nil, ping: .unavailable("Wi-Fi の IPv4 ゲートウェイなし"), duringScan: duringScan)
        }

        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/sbin/ping")
        process.arguments = ["-n", "-b", link.interface, "-c", "1", "-t", "2", "-W", "1200", gateway]
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            let ping: Ping
            if process.terminationStatus == 0, let marker = output.range(of: "time="),
               let time = Double(output[marker.upperBound...].prefix { $0.isNumber || $0 == "." }) {
                ping = .reply(time)
            } else if process.terminationStatus == 2 {
                ping = .noReply
            } else {
                ping = .unavailable("ping を測定できません")
            }
            return Sample(link: link, gateway: gateway, ping: ping, duringScan: duringScan)
        } catch {
            return Sample(link: link, gateway: gateway, ping: .unavailable("ping を起動できません"), duringScan: duringScan)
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
    enum Tab { case nearby, history, nest }

    @Published private(set) var scans: [ScanSnapshot] = []
    @Published private(set) var samples: [Sample] = []
    @Published private(set) var scanError: String?
    @Published private(set) var scanning = false
    @Published private(set) var locationStatus: CLAuthorizationStatus = .notDetermined
    @Published var paused = false
    @Published var band = 0
    @Published var search = ""
    @Published var selectedTab: Tab = .nearby
    @Published var focusSearch = false
    @Published var selectedScan: UUID?
    @Published var showingGuide = false

    private let location = CLLocationManager()
    private var radio: RadioMetrics?
    private var refreshAfterPermission = false

    override init() {
        super.init()
        location.delegate = self
        locationStatus = location.authorizationStatus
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
        } catch {
            scanError = error.localizedDescription
        }
    }

    func monitorNearby() async {
        while !Task.isCancelled {
            if !paused { await scan() }
            try? await Task.sleep(for: .seconds(60))
        }
    }

    func monitorLink() async {
        while !Task.isCancelled {
            if !paused {
                let duringScan = scanning
                var current = await Task.detached(priority: .utility) {
                    WiFiProbe.sample(duringScan: duringScan)
                }.value
                if Task.isCancelled { return }
                if current.link?.channel != nil, samples.last?.link?.identity == current.link?.identity,
                   let radio, (0..<15).contains(current.date.timeIntervalSince(radio.timestamp)) {
                    current.radio = radio
                } else if samples.last?.link?.identity != current.link?.identity {
                    radio = nil
                }
                samples.append(current)
                if samples.count > 4_320 { samples.removeFirst(samples.count - 4_320) }
            }
            try? await Task.sleep(for: .seconds(5))
        }
    }

    func monitorRadio() async {
        await WiFiProbe.watchRadio { [weak self] metrics in
            if self?.paused == false { self?.radio = metrics }
        }
    }

    var latest: Sample? { samples.last }

    var displayedScan: ScanSnapshot? {
        scans.first { $0.id == selectedScan } ?? scans.last
    }

    var nearby: [NearbyNetwork] { displayedScan?.networks ?? [] }

    var quality: QualitySummary {
        QualitySummary(samples: samples, since: Date().addingTimeInterval(-300), gateway: latest?.gateway)
    }
}
