import Foundation
import SwiftUI

private struct NestStatus: Decodable {
    struct System: Decodable {
        let modelId: String?
        let groupRole: String?
        let uptime: Int?
    }

    struct Software: Decodable {
        let softwareVersion: String?
    }

    let system: System
    let software: Software?

    var description: String {
        let runtime = system.uptime.map { seconds in
            "\(seconds / 86_400)日 \(seconds / 3_600 % 24)時間 \(seconds / 60 % 60)分"
        }
        return [("機種", system.modelId), ("役割", system.groupRole),
                ("ファームウェア", software?.softwareVersion), ("再起動からの経過", runtime)]
            .compactMap { label, value in value.map { "\(label) \($0)" } }
            .joined(separator: "  ·  ")
    }
}

struct NestGroup: Decodable, Identifiable {
    struct Settings: Decodable {
        struct LAN: Decodable {
            let networkName: String?
        }

        let name: String?
        let lanSettings: LAN?
    }

    let id: String
    let groupSettings: Settings?

    // An ID is a single path segment in the Foyer API.
    var validID: Bool { id.range(of: #"\A[A-Za-z0-9_-]{1,128}\z"#, options: .regularExpression) != nil }

    var label: String {
        let name = groupSettings?.lanSettings?.networkName ?? groupSettings?.name ?? "名前未取得"
        return "\(name) · \(id.suffix(8))"
    }
}

private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
final class NestRequests: ObservableObject {
    @Published var token = "" {
        didSet {
            if token != oldValue {
                groups = []
                selectedID = ""
                response = nil
            }
        }
    }

    @Published var selectedID = ""
    @Published private(set) var groups: [NestGroup] = []
    @Published private(set) var response: String?
    @Published private(set) var statusResponse: String?
    @Published private(set) var busy = false
    @Published private(set) var checkingStatus = false

    private let configuration: URLSessionConfiguration
    private let redirects = RejectRedirects()

    init(configuration: URLSessionConfiguration = .ephemeral) {
        self.configuration = configuration
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
    }

    var selected: NestGroup? { groups.first { $0.id == selectedID } }

    var canList: Bool { !busy && accessToken != nil }

    private var accessToken: String? {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        return value
    }

    static func localStatusURL(_ gateway: String?) -> URL? {
        guard let gateway else { return nil }
        let octets = gateway.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        guard octets.count == 4, gateway == octets.map(String.init).joined(separator: "."),
              octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1])) ||
              (octets[0] == 192 && octets[1] == 168) else { return nil }
        return URL(string: "http://\(gateway)/api/v1/status")
    }

    func checkStatus(at gateway: String?) async {
        guard let url = Self.localStatusURL(gateway), !checkingStatus else { return }
        checkingStatus = true
        defer { checkingStatus = false }
        do {
            let data = try await send(URLRequest(url: url, timeoutInterval: 5))
            let status = try JSONDecoder().decode(NestStatus.self, from: data)
            let details = status.description
            statusResponse = details.isEmpty ? "状態を取得しました。" : details
        } catch {
            statusResponse = error.localizedDescription
        }
    }

    func list() async {
        guard !busy, let accessToken else { return }
        busy = true
        groups = []
        selectedID = ""
        defer { busy = false }
        do {
            let data = try await send(foyerRequest("GET", path: "/v2/groups", token: accessToken))
            struct Envelope: Decodable { let groups: [NestGroup]? }
            groups = (try JSONDecoder().decode(Envelope.self, from: data).groups ?? []).filter(\.validID)
            response = groups.isEmpty ? "再起動対象のメッシュが見つかりませんでした。" : "\(groups.count) 件のメッシュを取得しました。"
        } catch {
            response = error.localizedDescription
        }
    }

    func reboot(_ group: NestGroup) async -> Bool {
        guard !busy, let accessToken, selected?.id == group.id, group.validID else { return false }
        busy = true
        selectedID = ""
        defer { busy = false }
        do {
            let request = foyerRequest("POST", path: "/v2/groups/\(group.id)/reboot", token: accessToken)
            let data = try await send(request)
            struct Reply: Decodable {
                struct Operation: Decodable { let operationState: String? }
                let operation: Operation?
            }
            let state = (try? JSONDecoder().decode(Reply.self, from: data))?.operation?.operationState
            let accepted = state == "CREATED"
            response = accepted
                ? "\(group.label) の再起動リクエストが受理されました。復帰は品質履歴で確認できます。"
                : "Googleから応答がありましたが、再起動の受理は確認できませんでした。再送する前にGoogle Homeで状態を確認してください。"
            return accepted
        } catch {
            response = "\(error.localizedDescription) 再送する前にGoogle Homeで状態を確認してください。"
            return false
        }
    }

    private func foyerRequest(_ method: String, path: String, token: String) -> URLRequest {
        var url = URLComponents()
        url.scheme = "https"
        url.host = "googlehomefoyer-pa.googleapis.com"
        url.path = path
        url.queryItems = [URLQueryItem(name: "prettyPrint", value: "false")]
        // Scheme, host and paths are fixed above and the selected group ID is validated.
        var request = URLRequest(url: url.url!, timeoutInterval: 15)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if method == "POST" {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data("{}".utf8)
        }
        return request
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let session = URLSession(configuration: configuration, delegate: redirects, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw RequestError.noHTTPResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw RequestError.httpStatus(http.statusCode)
        }
        return data
    }

    private enum RequestError: LocalizedError {
        case noHTTPResponse
        case httpStatus(Int)

        var errorDescription: String? {
            switch self {
            case .noHTTPResponse: return "HTTP応答を確認できませんでした。"
            case .httpStatus(401), .httpStatus(403): return "認証またはアクセス権を確認してください。"
            case .httpStatus(let code): return "リクエストが失敗しました（HTTP \(code)）。"
            }
        }
    }
}

struct NestRequestsView: View {
    let gateway: String?
    var onRebootAccepted: ((String) -> Void)? = nil
    @StateObject private var model = NestRequests()
    @StateObject private var confirmation = Confirmation()

    private final class Confirmation: ObservableObject {
        @Published var showing = false
        var group: NestGroup?
    }

    var body: some View {
        Form {
            Section("接続中のルーター") {
                LabeledContent("IPv4 ゲートウェイ", value: gateway ?? "—")
                    .help("いま接続しているWi-Fiの最初のルーターです。")
                Button("ローカルの状態を取得") {
                    Task { await model.checkStatus(at: gateway) }
                }
                .disabled(NestRequests.localStatusURL(gateway) == nil || model.checkingStatus)
                .help("現在のルーターに読み取り専用で問い合わせ、機種や稼働時間を表示します。")
                if let status = model.statusResponse { Text(status).textSelection(.enabled) }
            }
            Section("Google Home の再起動リクエスト") {
                Text("非公開の Foyer REST API を使用します。すでに取得済みの有効なアクセストークンが必要です。トークンは保存されず、HTTPS で Google にだけ送信されます。")
                    .foregroundStyle(.secondary)
                SecureField("Foyer アクセストークン", text: $model.token)
                    .disabled(model.busy)
                    .help("Googleが発行した、このメッシュを管理するためのアクセストークンです。")
                HStack {
                    Button("自分のメッシュを取得") { Task { await model.list() } }
                        .disabled(!model.canList)
                        .help("入力したトークンで管理できるメッシュをGoogleから取得します。")
                    Button("トークンを消去") { model.token = "" }
                        .disabled(model.busy || model.token.isEmpty)
                    if model.busy { ProgressView().controlSize(.small) }
                }
                if !model.groups.isEmpty {
                    Picker("対象メッシュ", selection: $model.selectedID) {
                        Text("選択してください").tag("")
                        ForEach(model.groups) { group in Text(group.label).tag(group.id) }
                    }
                    .disabled(model.busy)
                    Button("メッシュを再起動…", role: .destructive) {
                        confirmation.group = model.selected
                        confirmation.showing = confirmation.group != nil
                    }
                    .disabled(model.busy || model.selected == nil)
                    .help("選んだメッシュ全体の再起動について、送信前に確認します。")
                }
                if let response = model.response { Text(response).textSelection(.enabled) }
                Link("Google Home での再起動手順", destination: URL(string: "https://support.google.com/googlehome/answer/6272001?hl=ja")!)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("メッシュを再起動しますか？", isPresented: $confirmation.showing,
                            titleVisibility: .visible, presenting: confirmation.group) { group in
            Button("再起動リクエストを送信", role: .destructive) {
                Task {
                    if await model.reboot(group) {
                        onRebootAccepted?(group.label)
                    }
                }
            }
            Button("キャンセル", role: .cancel) {}
        } message: { group in
            Text("\(group.label) の親機と全子機が一時的にオフラインになります。")
        }
    }
}
