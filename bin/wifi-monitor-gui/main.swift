import AppKit
import SwiftUI

private enum Field: String, CaseIterable, Identifiable {
    case ssid = "SSID", bssid = "BSSID", security = "認証", channel = "チャネル"
    case width = "チャネル幅", occupied = "占有 ch", rssi = "受信強度（RSSI）", noise = "ノイズ"
    case snr = "信号とノイズの差（SNR）", phy = "PHY", busy = "チャネル使用率", dfs = "DFS"
    case tx = "送信リンク", rx = "受信リンク", retries = "送信再送回数", gateway = "ゲートウェイ"
    case rtt = "最新 RTT", loss = "5分間のロス", median = "RTT 中央値", p95 = "RTT p95", maximum = "RTT 最大"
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
        case .median: return "直近5分間のRTTの真ん中の値。普段の応答時間の目安です。"
        case .p95: return "直近5分間の有効な応答のうち約95%がこの時間以内。ときどき発生する遅延を見つけやすい値です。"
        case .maximum: return "直近5分間に応答が返ったpingのうち、最も長かった往復時間。"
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
                NestRequestsView(gateway: model.latest?.gateway)
                    .tabItem { Label("Nest リクエスト", systemImage: "network") }
                    .tag(Monitor.Tab.nest)
            }
            .padding(12)
        }
        .frame(minWidth: 900, minHeight: 520)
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
        .task(id: model.paused) {
            guard !model.paused else { return }
            async let nearby: () = model.monitorNearby()
            async let link: () = model.monitorLink()
            async let radio: () = model.monitorRadio()
            _ = await (nearby, link, radio)
        }
    }

    private var overview: some View {
        let current = model.latest
        let link = current?.link
        let quality = model.quality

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
            HStack(spacing: 20) {
                metric(.loss, quality.loss)
                metric(.p95, quality.p95)
                metric(.rtt, current?.ping.label ?? "—")
                metric(.median, quality.median)
                metric(.maximum, quality.maximum)
                metric(.gateway, current?.gateway ?? "—")
                Spacer(minLength: 0)
            }
            Divider()
            HStack(spacing: 20) {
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
            Table(rows) {
                TableColumn("Wi-Fi名（SSID）") { row in
                    HStack(spacing: 6) {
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
                }.width(min: 125, ideal: 170)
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

    private var historyTab: some View {
        VStack(alignment: .leading, spacing: 9) {
            Table(Array(model.samples.reversed())) {
                TableColumn("時刻") { row in
                    Text(row.date, format: .dateTime.month().day().hour().minute().second())
                        .monospacedDigit()
                        .help(Field.timestamp.detail)
                }.width(min: 96, ideal: 133)
                TableColumn("SSID / BSSID") { row in
                    Text(row.link?.ssid ?? row.link?.bssid ?? "—").textSelection(.enabled)
                        .help([row.link?.ssid, row.link?.bssid, Field.bssid.detail].compactMap { $0 }.joined(separator: "\n"))
                }.width(min: 115, ideal: 152)
                TableColumn("接続チャネル") { row in
                    Text(row.link?.channel?.label ?? "—").monospacedDigit().help(Field.channel.detail)
                }.width(min: 133, ideal: 159)
                TableColumn("RSSI") { row in Text(measured(row.link?.rssi, unit: "dBm")).help(Field.rssi.detail) }.width(70)
                TableColumn("送信リンク") { row in Text(rate(row.link?.rate)).monospacedDigit().help(Field.tx.detail) }.width(91)
                TableColumn("使用率") { row in Text(percent(row.radio?.busy)).monospacedDigit().help(Field.busy.detail) }.width(58)
                TableColumn("ゲートウェイ RTT") { row in
                    Text(row.ping.label)
                        .monospacedDigit()
                        .foregroundStyle(row.ping.rtt.map { $0 >= 100 } ?? false ? Color.orange : Color.primary)
                        .help(Field.rtt.detail)
                }.width(min: 121, ideal: 170)
                TableColumn("スキャン") { row in Text(row.duringScan ? "実行中" : "—").help(Field.scan.detail) }.width(62)
            }
            .background(TableHeaderHelp(tooltips: [
                "時刻": Field.timestamp.detail, "SSID / BSSID": "\(Field.ssid.detail) \(Field.bssid.detail)",
                "接続チャネル": Field.channel.detail, "RSSI": Field.rssi.detail, "送信リンク": Field.tx.detail,
                "使用率": Field.busy.detail, "ゲートウェイ RTT": Field.rtt.detail, "スキャン": Field.scan.detail
            ]).allowsHitTesting(false))
            Text("約5秒ごとに測定。5分間の集計からはスキャン中の測定を除外します。履歴は起動中の直近4,320件です。リンク速度は端末とAPの間の値です。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(8)
    }
}

@main
struct WiFiMonitorApp: App {
    @StateObject private var model = Monitor()

    var body: some Scene {
        Window("Wi-Fi Monitor", id: "monitor") {
            MonitorView(model: model)
        }
        .defaultSize(width: 1120, height: 660)
    }
}
