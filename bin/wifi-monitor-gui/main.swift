import AppKit
import SwiftUI

private enum Field: String, CaseIterable, Identifiable {
    case ssid = "SSID", bssid = "BSSID", security = "認証", channel = "チャネル"
    case width = "チャネル幅", occupied = "占有 ch", rssi = "受信強度（RSSI）", noise = "ノイズ"
    case snr = "信号とノイズの差（SNR）", phy = "PHY", busy = "チャネル使用率", dfs = "DFS"
    case tx = "送信リンク", rx = "受信リンク", retries = "送信再送回数", gateway = "ゲートウェイ"
    case rtt = "GW RTT", loss = "GW 5分ロス", median = "GW 中央値", p95 = "GW p95", maximum = "GW 最大"
    case wanRTT = "WAN RTT", wanLoss = "WAN 5分ロス", wanP95 = "WAN p95"
    case dnsRTT = "DNS 応答", dnsMedian = "DNS 中央値"
    case scan = "スキャン", timestamp = "時刻"

    var id: Self { self }

    var detail: String {
        switch self {
        case .ssid: return "接続メニューに表示されるWi-Fiの名前。同じ名前を複数のアクセスポイントが出すことがあります。"
        case .bssid: return "アクセスポイントの無線を識別するID。同じSSIDの親機・子機や帯域を見分ける手掛かりです。"
        case .security: return "検出した認証の区分。保護ありはパスワードなどが必要な接続です。オープン・OWEでもインターネットに接続できるかは未確認です。"
        case .channel: return "2.4・5・6 GHz帯の中で、通信に使う主チャネル。番号は同じ帯域の中で比較します。"
        case .width: return "電波が占める幅。幅が広いほど複数のチャネルを使うため、近隣の電波と重なりやすくなります。"
        case .occupied: return "幅も含めて使うチャネルの範囲。範囲が重なる電波は競合の候補です。"
        case .rssi: return "Macに届くWi-Fiの強さ（dBm）。0に近いほど強く、−50は強め、−70は弱め、−80はかなり弱い目安です。"
        case .noise: return "背景の電波レベル（dBm）。数値がよりマイナスほど静かです。−95は−85より低いノイズです。"
        case .snr: return "信号とノイズの差（dB）。RSSI −60 dBm、ノイズ −95 dBmならSNRは35 dB。大きいほど受信に余裕があります。"
        case .phy: return "Wi-Fiの無線規格。周辺一覧は各アクセスポイントが公開する対応規格です。"
        case .busy: return "チャネルが使用中と判定された時間の割合。上段はMacの測定、周辺一覧はアクセスポイントの公開値です。"
        case .dfs: return "レーダーと共用する5 GHz帯の区分。表示はレーダー検知の記録を示しません。"
        case .tx: return "Macからアクセスポイントへの無線リンク速度。ダウンロードやアップロードの実効速度とは異なります。"
        case .rx: return "アクセスポイントからMacへの無線リンク速度。Macのドライバーログから取得します。"
        case .retries: return "直近のドライバー集計での再送回数と送信フレーム数。同じフレームの再送が続くと100%以上に相当することもあります。"
        case .gateway: return "Macから見た最初のIPv4ルーター。ここへの測定で宅内側の遅延やロスを観察できます。"
        case .rtt: return "Macから自宅ゲートウェイへの往復時間。小さいほど応答が速く、急な上昇は遅延の手掛かりです。"
        case .loss: return "直近5分間で、ゲートウェイが応答しなかったpingの割合。スキャン中や測定不能の回は除きます。"
        case .median: return "直近5分間のゲートウェイRTTの真ん中の値。普段の応答時間の目安です。"
        case .p95: return "直近5分間のゲートウェイ応答のうち約95%がこの時間以内。ときどき発生する遅延を見つけやすい値です。"
        case .maximum: return "直近5分間に応答が返ったゲートウェイpingのうち、最も長かった往復時間。"
        case .wanRTT: return "外部（\(WiFiProbe.wanTarget)）へのping往復時間。GWが正常でWANだけ悪化していれば回線・ルーター外側の問題と切り分けられます。"
        case .wanLoss: return "直近5分間で外部（\(WiFiProbe.wanTarget)）から応答がなかったpingの割合。"
        case .wanP95: return "直近5分間の外部（\(WiFiProbe.wanTarget)）RTTの95パーセンタイル。"
        case .dnsRTT: return "システムのDNSで \(WiFiProbe.dnsTarget) を名前解決するのにかかった時間（dig）。"
        case .dnsMedian: return "直近5分間のDNS解決時間の中央値。"
        case .scan: return "この測定が周辺Wi-Fiのスキャンと重なったかを示します。重なった測定は5分間の集計から除きます。"
        case .timestamp: return "Macが通信品質を測定したローカル時刻。"
        }
    }
}

private let noiseAndSNRHelp = "左はノイズ（dBm）、右はSNR（dB）。「−95 / 35」なら、ノイズは−95 dBmで、Wi-Fiの信号はノイズより35 dB強いという意味です。\n\(Field.noise.detail)"

// SwiftUI Table accepts Text titles but does not expose the native header tooltip.
private struct TableHeaderHelp: NSViewRepresentable {
    let tooltips: [String: String]

    func makeNSView(context: Context) -> Anchor {
        Anchor(frame: .zero)
    }

    func updateNSView(_ view: Anchor, context: Context) {
        view.tooltips = tooltips
        view.scheduleUpdate()
    }

    final class Anchor: NSView {
        var tooltips: [String: String] = [:]
        private var scheduled = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            scheduleUpdate()
        }

        override func layout() {
            super.layout()
            scheduleUpdate()
        }

        func scheduleUpdate() {
            guard !scheduled else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scheduled = false
                if let content = self.window?.contentView { self.installTooltips(in: content) }
            }
        }

        private func installTooltips(in view: NSView) {
            if let table = view as? NSTableView,
               Set(tooltips.keys).isSubset(of: table.tableColumns.map(\.title)) {
                for column in table.tableColumns {
                    guard let tooltip = tooltips[column.title], column.headerToolTip != tooltip else { continue }
                    column.headerToolTip = tooltip
                }
                return
            }
            for child in view.subviews { installTooltips(in: child) }
        }
    }
}

private struct NearbySearchField: NSViewRepresentable {
    @Binding var text: String
    @Binding var focusRequested: Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> FieldView {
        let field = FieldView(frame: .zero)
        field.placeholderString = "SSID / BSSID を検索"
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.search(_:))
        field.sendsSearchStringImmediately = true
        return field
    }

    func updateNSView(_ field: FieldView, context: Context) {
        let coordinator = context.coordinator
        coordinator.owner = self
        if field.currentEditor() == nil, field.stringValue != text { field.stringValue = text }
        guard focusRequested, !coordinator.focusScheduled else { return }
        coordinator.focusScheduled = true
        DispatchQueue.main.async { [weak field, weak coordinator] in
            guard let coordinator else { return }
            coordinator.focusScheduled = false
            guard coordinator.owner.focusRequested, let field, let window = field.window,
                  !field.isHiddenOrHasHiddenAncestor else { return }
            field.activateWindow()
            if window.makeFirstResponder(field) {
                field.selectText(nil)
                coordinator.owner.focusRequested = false
            }
        }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var owner: NearbySearchField
        var focusScheduled = false

        init(_ owner: NearbySearchField) { self.owner = owner }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSSearchField { search(field) }
        }

        @objc func search(_ field: NSSearchField) {
            if owner.text != field.stringValue { owner.text = field.stringValue }
        }
    }

    final class FieldView: NSSearchField {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            activateWindow()
            super.mouseDown(with: event)
        }

        func activateWindow() {
            if !NSApp.isActive {
                if #available(macOS 14, *) { NSApp.activate() }
                else { NSApp.activate(ignoringOtherApps: true) }
            }
            if let window, !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
        }
    }
}

private func measured(_ value: Int?, unit: String) -> String {
    value.map { "\($0) \(unit)" } ?? "—"
}

private func rate(_ value: Double?) -> String {
    guard let value, value > 0 else { return "—" }
    return String(format: "%.1f Mbps", value)
}

private func percent(_ value: Double?) -> String {
    value.map { String(format: "%.0f%%", $0) } ?? "—"
}

struct MonitorView: View {
    @ObservedObject var model: Monitor

    private var networks: [NearbyNetwork] {
        let query = model.search.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.nearby.filter { row in
            (model.band == 0 || row.channel.band == model.band) &&
                (query.isEmpty || row.ssid?.localizedCaseInsensitiveContains(query) == true ||
                    row.bssid?.localizedCaseInsensitiveContains(query) == true)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            overview
                .padding(16)
            Divider()
            TabView(selection: $model.selectedTab) {
                nearbyTab
                    .tabItem { Label("周辺 Wi-Fi", systemImage: "wifi") }
                    .tag(Monitor.Tab.nearby)
                historyTab
                    .tabItem { Label("品質履歴", systemImage: "clock") }
                    .tag(Monitor.Tab.history)
                diagnosticsTab
                    .tabItem { Label("検証・イベント", systemImage: "waveform.path.ecg") }
                    .tag(Monitor.Tab.diagnostics)
                NestRequestsView(gateway: model.latest?.gateway) { label in
                    model.recordEvent(kind: "nest_reboot", summary: "Nest 再起動リクエスト受理", detail: label)
                }
                .tabItem { Label("Nest リクエスト", systemImage: "network") }
                .tag(Monitor.Tab.nest)
            }
            .padding(12)
        }
        .frame(minWidth: 960, minHeight: 560)
        .toolbar {
            ToolbarItemGroup {
                Button {
                    model.selectedTab = .nearby
                    model.focusSearch = true
                } label: {
                    Label("SSIDを検索", systemImage: "magnifyingglass")
                }
                .keyboardShortcut("f")
                .help("周辺 Wi-Fi の検索欄にカーソルを移します（⌘F）。")
                Button {
                    model.paused.toggle()
                } label: {
                    Label(model.paused ? "監視を再開" : "監視を一時停止",
                          systemImage: model.paused ? "play.fill" : "pause.fill")
                }
                Button {
                    Task { await model.scan() }
                } label: {
                    Label("今すぐスキャン", systemImage: "arrow.clockwise")
                }
                .disabled(model.scanning)
                .keyboardShortcut("r")
                Button {
                    model.showingGuide.toggle()
                } label: {
                    Label("項目の見方", systemImage: "questionmark.circle")
                }
                .help("画面の項目と数値の見方を表示します。")
                .popover(isPresented: $model.showingGuide, arrowEdge: .bottom) { fieldGuide }
            }
        }
    }

    private var overview: some View {
        let current = model.latest
        let link = current?.link
        let quality = model.quality
        let wan = model.wanQuality
        let dns = model.dnsQuality

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(link?.ssid ?? (link?.channel == nil ? "Wi-Fi 接続" : "接続中 · 名前未取得"))
                    .font(.title2.bold())
                    .help(Field.ssid.detail)
                Text(link?.channel?.label ?? (current == nil ? "測定待ち" : "接続情報なし"))
                    .font(.headline)
                    .help(Field.channel.detail)
                Text(link?.bssid ?? "")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .help(Field.bssid.detail)
                Spacer()
                if model.paused { Text("一時停止中").foregroundStyle(.secondary) }
            }
            HStack(spacing: 18) {
                metric(.loss, quality.loss)
                metric(.p95, quality.p95)
                metric(.rtt, current?.ping.label ?? "—")
                metric(.wanLoss, wan.loss)
                metric(.wanP95, wan.p95)
                metric(.wanRTT, current?.wanPing.label ?? "—")
                metric(.dnsRTT, current?.dnsPing.label ?? "—")
                metric(.dnsMedian, dns.median)
                metric(.gateway, current?.gateway ?? "—")
                Spacer(minLength: 0)
            }
            Divider()
            HStack(spacing: 18) {
                metric(.busy, percent(current?.radio?.busy))
                metric(.rssi, measured(link?.rssi, unit: "dBm"), label: "RSSI")
                metric(.noise, measured(link?.noise, unit: "dBm"))
                metric(.snr, measured(link?.snr, unit: "dB"), label: "SNR")
                metric(.tx, rate(link?.rate))
                metric(.rx, rate(current?.radio?.receiveRate))
                metric(.phy, link?.phy ?? "—")
                metric(.retries, current?.radio.map { "\($0.retries) / \($0.frames) フレーム" } ?? "—")
                Spacer(minLength: 0)
            }
        }
    }

    private func metric(_ field: Field, _ value: String, label: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label ?? field.rawValue).font(.caption).foregroundStyle(.secondary).help(field.detail)
            Text(value).monospacedDigit().lineLimit(1).help(field.detail)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .help(field.detail)
    }

    private var fieldGuide: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("項目の見方").font(.headline)
            Text("途切れを調べるときは、まず「5分間のロス」と「RTT p95」。周辺の電波と比べるときは、同じ帯域の「占有 ch」を見ます。")
                .font(.callout)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Field.allCases) { field in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(field.rawValue).fontWeight(.semibold)
                            Text(field.detail).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .font(.callout)
            }
        }
        .frame(width: 450, height: 380)
        .padding(16)
    }

    private var nearbyTab: some View {
        let rows = networks
        let named = rows.filter { $0.ssid != nil }.count
        let rowNumbers = Dictionary(uniqueKeysWithValues: model.nearby.enumerated().map { ($0.element.id, $0.offset + 1) })
        let snapshot = model.displayedScan

        return VStack(alignment: .leading, spacing: 9) {
            Text("このMacで検出したアクセスポイントです。接続できるかは確認していません。同じWi-Fi名でも無線ごとに表示します。")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Picker("帯域", selection: $model.band) {
                    Text("すべて").tag(0)
                    Text("2.4 GHz").tag(1)
                    Text("5 GHz").tag(2)
                    Text("6 GHz").tag(3)
                }
                .pickerStyle(.segmented)
                .fixedSize()
                NearbySearchField(text: $model.search, focusRequested: $model.focusSearch)
                    .frame(minWidth: 160, maxWidth: 230)
                    .frame(height: 24)
                Spacer()
                if model.scanning { ProgressView().controlSize(.small) }
                Text("\(rows.count) 件 · 名前あり \(named)")
                    .monospacedDigit()
                Picker("スキャン履歴", selection: $model.selectedScan) {
                    Text("最新").tag(nil as UUID?)
                    ForEach(model.scans.reversed()) { scan in
                        Text(scan.date, format: .dateTime.month().day().hour().minute().second())
                            .tag(Optional(scan.id))
                    }
                }
                .labelsHidden()
                .fixedSize()
                if let date = snapshot?.date {
                    Text(date, format: .dateTime.hour().minute().second())
                        .foregroundStyle(.secondary)
                }
            }
            if let error = model.scanError {
                Label("スキャンに失敗しました · \(error)", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .font(.callout)
            }
            if model.nearby.contains(where: { $0.ssid == nil || $0.bssid == nil }) ||
                (model.latest?.link?.channel != nil && model.latest?.link?.ssid == nil) {
                nameAvailability
            }
            autoSwitchBar
            Table(rows) {
                TableColumn("Wi-Fi名（SSID）") { row in
                    HStack(spacing: 6) {
                        if let ssid = row.ssid, row.channel.band > 0 {
                            let target = SwitchTarget(ssid: ssid, band: row.channel.band)
                            Toggle("", isOn: Binding(
                                get: { model.autoSwitchTargets.contains(target) },
                                set: { _ in model.toggleAutoSwitchTarget(target) }
                            ))
                            .labelsHidden()
                            .toggleStyle(.checkbox)
                            .help("「\(target.label)」を自動切替の候補に含めます（アプリ起動中のみ有効・保存されません）。")
                        }
                        if let connected = snapshot?.connectedBSSID, connected == row.bssid {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                                .accessibilityLabel("スキャン時に接続中")
                                .help("このスキャン時にMacが接続していたアクセスポイントです。")
                        }
                        Text(row.ssid ?? "名前未取得 #\(rowNumbers[row.id] ?? 0)")
                            .foregroundStyle(row.ssid == nil ? Color.secondary : Color.primary)
                            .textSelection(.enabled)
                            .help(row.ssid == nil ? "このスキャンではWi-Fi名を取得できませんでした。番号はスキャン内の表示順です。" : Field.ssid.detail)
                    }
                }.width(min: 145, ideal: 190)
                TableColumn("BSSID") { row in
                    Text(row.bssid ?? "未取得").monospaced().textSelection(.enabled).help(Field.bssid.detail)
                }
                    .width(min: 112, ideal: 145)
                TableColumn("認証") { row in Text(row.security).help(Field.security.detail) }.width(79)
                TableColumn("帯域 / 主 ch") { row in
                    Text("\(row.channel.bandLabel) / \(row.channel.number)").monospacedDigit().help(Field.channel.detail)
                }.width(95)
                TableColumn("幅") { row in Text(row.channel.widthLabel).help(Field.width.detail) }.width(64)
                TableColumn("占有 ch") { row in Text(row.occupied).monospacedDigit().help(Field.occupied.detail) }.width(66)
                TableColumn("RSSI") { row in
                    Text(measured(row.rssi < 0 ? row.rssi : nil, unit: "dBm")).help(Field.rssi.detail)
                }.width(66)
                TableColumn("ノイズ / SNR") { row in
                    Text("\(row.noise.map(String.init) ?? "—") / \(row.snr.map(String.init) ?? "—")")
                        .monospacedDigit()
                        .help(noiseAndSNRHelp)
                }.width(85)
                TableColumn("PHY") { row in Text(row.phy.isEmpty ? "—" : row.phy).help(Field.phy.detail) }.width(58)
                TableColumn("使用率 / DFS") { row in
                    Text("\(percent(row.utilization))\(row.channel.usesDFSBand ? " / DFS" : "")")
                        .help("\(Field.busy.detail) \(Field.dfs.detail)")
                }.width(87)
            }
            .background(TableHeaderHelp(tooltips: [
                "Wi-Fi名（SSID）": Field.ssid.detail, "BSSID": Field.bssid.detail, "認証": Field.security.detail,
                "帯域 / 主 ch": Field.channel.detail, "幅": Field.width.detail, "占有 ch": Field.occupied.detail,
                "RSSI": Field.rssi.detail, "ノイズ / SNR": noiseAndSNRHelp, "PHY": Field.phy.detail,
                "使用率 / DFS": "\(Field.busy.detail) \(Field.dfs.detail)"
            ]).allowsHitTesting(false))
            Text("約60秒ごとにスキャンします。［—］はデータ未取得です。列見出しや数値にポインタを合わせると説明が出ます。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(8)
    }

    private var nameAvailability: some View {
        HStack(alignment: .center, spacing: 12) {
            Label {
                if model.selectedScan != nil {
                    Text("この履歴には名前やBSSIDを取得できなかった行があります。最新の取得結果は［最新］で確認できます。")
                } else if model.locationStatus == .authorizedAlways {
                    Text("位置情報は許可済みです。macOSが名前やBSSIDを返さなかった行は「未取得」と表示します。")
                } else {
                    Text("Wi-Fi名・BSSIDを表示するには、このアプリにmacOSの位置情報サービスを許可してください。")
                }
            } icon: {
                Image(systemName: "info.circle")
            }
            Spacer(minLength: 0)
            if model.locationStatus == .notDetermined {
                Button("SSID表示を許可…") { model.requestLocation() }
                    .help("macOSの許可画面を開きます。アプリは位置座標を取得しません。")
            } else if model.locationStatus == .denied || model.locationStatus == .restricted {
                Button("位置情報設定を開く") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
        .padding(8)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
        .font(.callout)
    }

    private var autoSwitchBar: some View {
        let selected = model.autoSwitchTargets.sorted()
        let ssids = model.autoSwitchSSIDList
        let currentTarget: SwitchTarget? = {
            guard let ssid = model.latest?.link?.ssid, let band = model.latest?.link?.channel?.band, band > 0 else { return nil }
            return SwitchTarget(ssid: ssid, band: band)
        }()

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Toggle("自動切替", isOn: $model.autoSwitchEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .help("チェックした SSID＋帯域（2.4/5/6 GHz）間で、候補外帯域への落下・ロス・高遅延(80ms以上)・2.4GHz停滞が約15秒続いたときに自動で切り替えます（クールダウン90秒・設定はローカルに暗号化保存）。")
                if selected.isEmpty {
                    Text("下の表で候補（SSID＋帯域）にチェックを入れてください")
                        .foregroundStyle(.secondary)
                } else {
                    Text("候補:")
                        .foregroundStyle(.secondary)
                    ForEach(selected, id: \.self) { target in
                        let isCurrent = currentTarget == target
                        Button {
                            Task { await model.switchToTarget(target, automatic: false, reason: "手動切替") }
                        } label: {
                            Text(isCurrent ? "\(target.label) ✓" : "\(target.label)")
                        }
                        .controlSize(.small)
                        .disabled(isCurrent || model.switchingTarget != nil)
                    }
                }
                if model.switchingTarget != nil {
                    ProgressView().controlSize(.small)
                }
                Spacer(minLength: 0)
                if let status = model.lastSwitchStatus {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            if !ssids.isEmpty {
                HStack(spacing: 8) {
                    Text("切替用パス（ローカル暗号化保存）:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if ssids.count > 1 {
                        Picker("対象SSID", selection: $model.passwordTargetSSID) {
                            ForEach(ssids, id: \.self) { ssid in
                                Text(model.ssidPasswords[ssid] != nil ? "\(ssid)（設定済）" : ssid).tag(ssid)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .controlSize(.small)
                    } else if let only = ssids.first {
                        Text(model.ssidPasswords[only] != nil ? "\(only)（設定済）" : only)
                            .font(.caption.monospaced())
                    }
                    SecureField("WPA2/WPA3 切替時に必要", text: $model.passwordInput)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .frame(width: 210)
                        .onSubmit {
                            let ssid = model.passwordTargetSSID.isEmpty ? (ssids.first ?? "") : model.passwordTargetSSID
                            model.setSessionPassword(for: ssid, password: model.passwordInput)
                            model.passwordInput = ""
                        }
                    Button("設定") {
                        let ssid = model.passwordTargetSSID.isEmpty ? (ssids.first ?? "") : model.passwordTargetSSID
                        model.setSessionPassword(for: ssid, password: model.passwordInput)
                        model.passwordInput = ""
                    }
                    .controlSize(.small)
                    .disabled(model.passwordInput.isEmpty)
                    if let activeSSID = (model.passwordTargetSSID.isEmpty ? ssids.first : model.passwordTargetSSID),
                       model.ssidPasswords[activeSSID] != nil {
                        Button("消去") {
                            model.setSessionPassword(for: activeSSID, password: "")
                        }
                        .controlSize(.small)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
        .font(.callout)
    }

    private var historyTab: some View {
        VStack(alignment: .leading, spacing: 9) {
            Table(Array(model.samples.reversed())) {
                TableColumn("時刻") { row in
                    Text(row.date, format: .dateTime.month().day().hour().minute().second())
                        .monospacedDigit()
                        .help(Field.timestamp.detail)
                }.width(min: 96, ideal: 128)
                TableColumn("SSID / BSSID") { row in
                    Text(row.link?.ssid ?? row.link?.bssid ?? "—").textSelection(.enabled)
                        .help([row.link?.ssid, row.link?.bssid, Field.bssid.detail].compactMap { $0 }.joined(separator: "\n"))
                }.width(min: 105, ideal: 138)
                TableColumn("接続チャネル") { row in
                    Text(row.link?.channel?.label ?? "—").monospacedDigit().help(Field.channel.detail)
                }.width(min: 125, ideal: 148)
                TableColumn("RSSI") { row in Text(measured(row.link?.rssi, unit: "dBm")).help(Field.rssi.detail) }.width(64)
                TableColumn("送信リンク") { row in Text(rate(row.link?.rate)).monospacedDigit().help(Field.tx.detail) }.width(84)
                TableColumn("使用率") { row in Text(percent(row.radio?.busy)).monospacedDigit().help(Field.busy.detail) }.width(54)
                TableColumn("GW RTT") { row in
                    Text(row.ping.label)
                        .monospacedDigit()
                        .foregroundStyle(row.ping.rtt.map { $0 >= 100 } ?? false ? Color.orange : Color.primary)
                        .help(Field.rtt.detail)
                }.width(min: 74, ideal: 92)
                TableColumn("WAN RTT") { row in
                    Text(row.wanPing.label)
                        .monospacedDigit()
                        .foregroundStyle(row.wanPing.rtt.map { $0 >= 100 } ?? false ? Color.orange : Color.primary)
                        .help(Field.wanRTT.detail)
                }.width(min: 74, ideal: 92)
                TableColumn("DNS") { row in
                    Text(row.dnsPing.label)
                        .monospacedDigit()
                        .foregroundStyle(row.dnsPing.rtt.map { $0 >= 100 } ?? false ? Color.orange : Color.primary)
                        .help(Field.dnsRTT.detail)
                }.width(min: 68, ideal: 84)
                TableColumn("スキャン") { row in Text(row.duringScan ? "実行中" : "—").help(Field.scan.detail) }.width(56)
            }
            .background(TableHeaderHelp(tooltips: [
                "時刻": Field.timestamp.detail, "SSID / BSSID": "\(Field.ssid.detail) \(Field.bssid.detail)",
                "接続チャネル": Field.channel.detail, "RSSI": Field.rssi.detail, "送信リンク": Field.tx.detail,
                "使用率": Field.busy.detail, "GW RTT": Field.rtt.detail,
                "WAN RTT": Field.wanRTT.detail, "DNS": Field.dnsRTT.detail, "スキャン": Field.scan.detail
            ]).allowsHitTesting(false))
            Text("約5秒ごとに GW・WAN(\(WiFiProbe.wanTarget))・DNS(\(WiFiProbe.dnsTarget)) を並列測定。5分間集計からはスキャン中の測定を除外します。履歴は起動中の直近4,320件、/tmp ログは容量上限付きで自動ローテートします。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(8)
    }

    private var diagnosticsTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    TextField("実験メモ（例: 親機を棚の上へ移動 / 子機再配置）", text: $model.markerText)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            model.addMarker(model.markerText)
                            model.markerText = ""
                        }
                    Button("メモを記録") {
                        model.addMarker(model.markerText)
                        model.markerText = ""
                    }
                    .disabled(model.markerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Divider().frame(height: 18)
                    Button {
                        Task { await model.runNetworkQualityTest() }
                    } label: {
                        Label("速度・RPM 測定", systemImage: "speedometer")
                    }
                    .disabled(model.runningQualityTest)
                    .help("macOS標準の networkQuality を実行し、実効速度と負荷時の応答性（RPM）を測定します。")
                    if model.runningQualityTest {
                        ProgressView().controlSize(.small)
                    }
                }
                HStack(spacing: 8) {
                    TextField("場所（例: リビング / 書斎 / 寝室）", text: $model.snapshotLocation)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 210)
                    TextField("補足メモ（任意）", text: $model.snapshotNote)
                        .textFieldStyle(.roundedBorder)
                    Button("現在地をスナップショット") {
                        model.captureSnapshot(location: model.snapshotLocation, note: model.snapshotNote)
                        model.snapshotNote = ""
                    }
                    .disabled(model.snapshotLocation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Spacer(minLength: 8)
                    Text("一時ログ: \(TmpLogStore.directoryURL.path)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Button("開く") {
                        NSWorkspace.shared.open(TmpLogStore.directoryURL)
                    }
                    .controlSize(.small)
                }
            }

            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("イベント履歴（ローミング・チャネル変更・メモ） · \(model.events.count) 件")
                        .font(.subheadline.bold())
                    Table(Array(model.events.reversed())) {
                        TableColumn("時刻") { row in
                            Text(row.date, format: .dateTime.hour().minute().second()).monospacedDigit()
                        }.width(72)
                        TableColumn("種別") { row in
                            Text(row.kindLabel)
                                .foregroundStyle(["disconnect", "roam", "band_change"].contains(row.kind) ? Color.orange : Color.primary)
                        }.width(82)
                        TableColumn("内容") { row in
                            Text(row.summary).textSelection(.enabled)
                        }.width(min: 150, ideal: 210)
                        TableColumn("詳細") { row in
                            Text(row.detail ?? "—").foregroundStyle(.secondary).textSelection(.enabled)
                        }.width(min: 120, ideal: 170)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("速度・応答性テスト（networkQuality） · \(model.qualityTests.count) 件")
                        .font(.subheadline.bold())
                    Table(Array(model.qualityTests.reversed())) {
                        TableColumn("時刻") { row in
                            Text(row.date, format: .dateTime.hour().minute().second()).monospacedDigit()
                        }.width(68)
                        TableColumn("DL") { row in
                            Text(row.dlMbps.map { String(format: "%.1f Mbps", $0) } ?? "—").monospacedDigit()
                        }.width(84)
                        TableColumn("UL") { row in
                            Text(row.ulMbps.map { String(format: "%.1f Mbps", $0) } ?? "—").monospacedDigit()
                        }.width(84)
                        TableColumn("RPM") { row in
                            Text(row.responsivenessRPM.map(String.init) ?? "—").monospacedDigit()
                        }.width(54)
                        TableColumn("状態 / チャネル") { row in
                            Text(row.error ?? row.channel ?? "—")
                                .foregroundStyle(row.error != nil ? Color.orange : Color.secondary)
                                .textSelection(.enabled)
                        }.width(min: 110, ideal: 160)
                    }
                }
            }
            .frame(minHeight: 160)

            VStack(alignment: .leading, spacing: 4) {
                Text("地点スナップショット比較 · \(model.snapshots.count) 件")
                    .font(.subheadline.bold())
                Table(Array(model.snapshots.reversed())) {
                    TableColumn("時刻") { row in
                        Text(row.date, format: .dateTime.hour().minute().second()).monospacedDigit()
                    }.width(68)
                    TableColumn("場所") { row in
                        Text(row.location).fontWeight(.semibold).textSelection(.enabled)
                    }.width(min: 80, ideal: 100)
                    TableColumn("BSSID / チャネル") { row in
                        Text([row.bssid, row.channel].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }.width(min: 140, ideal: 190)
                    TableColumn("RSSI / SNR") { row in
                        Text("\(row.rssi.map { "\($0)" } ?? "—") / \(row.snr.map { "\($0)" } ?? "—")")
                            .monospacedDigit()
                    }.width(84)
                    TableColumn("Tx / Rx") { row in
                        let tx = row.txRate.map { String(format: "%.0f", $0) } ?? "—"
                        let rx = row.rxRate.map { String(format: "%.0f", $0) } ?? "—"
                        Text("\(tx) / \(rx) Mbps").monospacedDigit()
                    }.width(105)
                    TableColumn("使用率") { row in
                        Text(percent(row.ccaBusy)).monospacedDigit()
                    }.width(52)
                    TableColumn("GW / WAN / DNS") { row in
                        let gw = row.gatewayRTT.map { String(format: "%.0f", $0) } ?? "—"
                        let wan = row.wanRTT.map { String(format: "%.0f", $0) } ?? "—"
                        let dns = row.dnsRTT.map { String(format: "%.0f", $0) } ?? "—"
                        Text("\(gw) / \(wan) / \(dns) ms").monospacedDigit()
                    }.width(120)
                    TableColumn("5分 GW p95") { row in
                        Text("\(row.gatewayLoss5m) · \(row.gatewayP95_5m)").monospacedDigit()
                    }.width(min: 110, ideal: 140)
                    TableColumn("メモ") { row in
                        Text(row.note ?? "—").foregroundStyle(.secondary).textSelection(.enabled)
                    }.width(min: 80, ideal: 120)
                }
            }
            .frame(minHeight: 140)
        }
        .padding(8)
    }
}

@MainActor
private final class MonitorAppDelegate: NSObject, NSApplicationDelegate {
    let model = Monitor()

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.startMonitoring()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

private struct MonitorMenu: View {
    @ObservedObject var model: Monitor
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(model.paused ? "一時停止中" : "監視中")
        if let link = model.latest?.link, link.channel != nil {
            Text(link.ssid ?? "接続中 · 名前未取得")
            if let rssi = link.rssi {
                Text("RSSI \(rssi) dBm")
            }
        } else {
            Text(model.latest == nil ? "測定待ち" : "Wi-Fi 接続情報なし")
        }

        Divider()
        Button("モニターを開く") {
            openWindow(id: "monitor")
            if #available(macOS 14, *) { NSApp.activate() }
            else { NSApp.activate(ignoringOtherApps: true) }
        }
        Button(model.paused ? "監視を再開" : "監視を一時停止") {
            model.paused.toggle()
        }
        Button("今すぐスキャン") {
            Task { await model.scan() }
        }
        .disabled(model.scanning)
        Divider()
        LaunchAtLoginToggle()
        Divider()
        Button("Wi-Fi Monitor を終了") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

@main
struct WiFiMonitorApp: App {
    @NSApplicationDelegateAdaptor(MonitorAppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra("Wi-Fi Monitor", systemImage: "waveform.path.ecg") {
            MonitorMenu(model: appDelegate.model)
        }
        Window("Wi-Fi Monitor", id: "monitor") {
            MonitorView(model: appDelegate.model)
        }
        .defaultSize(width: 1120, height: 660)
    }
}
