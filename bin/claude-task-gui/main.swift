// claude-task の一覧 GUI。`claude-task ls --board-json` (一覧のビューモデル) を読んで描き、行のクリックで該当 session へ移動する (tmux の pane / T3 Code の thread)。
// 区分・並び・状態ラベル・補足・起動可否・最後の応答時刻の並びは claude-task が組み立てる (ターミナルの出力や T3 Code 向けの `ls --board` と同じモデル)。
// 起動・移動・移動先 (locator) の判定も claude-task に委譲する (`add` / `launch` / `focus`)。
// この GUI に残るのは、行の描画と開閉の状態、tmux の client を持つ端末アプリの前面化、T3 Code の URL を開く処理だけ。
// 状態は持たず 3 秒ごとに導出し直す (claude-task の「保存せず導出する」方針に揃える)。
import AppKit
import SwiftUI

// MARK: - claude-task JSON (ls --board-json)

/// 移動先 (`ls --json` の locator)。backend は tmux (target) か t3 (threadId / link / webLink)
struct Locator: Decodable, Equatable {
    var backend = "", target = "", threadId = "", link = "", webLink = ""
    enum K: String, CodingKey { case backend, target, link, threadId = "thread_id", webLink = "web_link" }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        func s(_ k: K) -> String { (try? c.decodeIfPresent(String.self, forKey: k)) ?? "" }
        backend = s(.backend); target = s(.target); threadId = s(.threadId); link = s(.link); webLink = s(.webLink)
    }
}

// MARK: - 外部コマンド

let toolPath = "/opt/homebrew/opt/coreutils/libexec/gnubin:/opt/homebrew/opt/findutils/libexec/gnubin:/opt/homebrew/opt/gnu-sed/libexec/gnubin:/opt/homebrew/opt/grep/libexec/gnubin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + NSHomeDirectory() + "/dotfiles/bin"

@discardableResult
func run(_ exe: String, _ args: [String]) -> (out: String, err: String, ok: Bool) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = toolPath + ":" + (env["PATH"] ?? "")
    // GUI は settings.json の env を受け取らないので、起動先は T3 を既定にする (使えなければ tmux へ fallback)
    if env["CLAUDE_TASK_BACKENDS"] == nil { env["CLAUDE_TASK_BACKENDS"] = "t3,tmux" }
    p.environment = env
    let pipe = Pipe(), errPipe = Pipe()
    p.standardOutput = pipe
    p.standardError = errPipe
    do { try p.run() } catch { return ("", "\(error)", false) }
    // stderr は別 queue で読む (どちらかのパイプが詰まって子がブロックするのを避ける)。stdout を wait より先に読む (出力が大きいとブロックするため)
    var errData = Data()
    let group = DispatchGroup()
    group.enter()
    DispatchQueue.global(qos: .utility).async { errData = errPipe.fileHandleForReading.readDataToEndOfFile(); group.leave() }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    group.wait()
    p.waitUntilExit()
    return (String(decoding: data, as: UTF8.self), String(decoding: errData, as: UTF8.self), p.terminationStatus == 0)
}

let taskBin: String = ProcessInfo.processInfo.environment["CLAUDE_TASK_BIN"] ?? NSHomeDirectory() + "/dotfiles/bin/claude-task"

// MARK: - 移動・起動 (claude-task に委譲し、返った JSON で端末アプリの前面化 / URL を開く)

func ancestorApp(of pid: Int32) -> NSRunningApplication? {
    var cur = pid
    for _ in 0..<12 {
        if let app = NSRunningApplication(processIdentifier: cur), app.activationPolicy == .regular { return app }
        let pp = Int32(run("/bin/ps", ["-o", "ppid=", "-p", String(cur)]).out.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        if pp <= 1 { return nil }
        cur = pp
    }
    return nil
}

func jsonObject(_ text: String) -> [String: Any]? {
    try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
}

/// 失敗したコマンドの stderr を 1 行にしたもの (空なら fallback)
func failureText(_ r: (out: String, err: String, ok: Bool), _ fallback: String) -> String {
    let lines = r.err.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    return lines.isEmpty ? fallback : lines.joined(separator: " / ")
}

/// claude-task が返した移動先 (focus / launch / spawn の JSON) を画面に出す。tmux は client を持つ端末アプリ
/// (Terminal.app なら該当 tab) を前面に、t3 は web_link を開く。tmux の pane の選択と client の切り替えは claude-task focus が済ませている。
func present(_ j: [String: Any]) -> String {
    switch j["backend"] as? String {
    case "tmux":
        let target = j["target"] as? String ?? ""
        if let pid = j["client_pid"] as? Int, let app = ancestorApp(of: Int32(pid)) {
            if app.bundleIdentifier == "com.apple.Terminal", let tty = j["client_tty"] as? String { raiseTerminalTab(tty: tty) }
            app.activate(options: NSApplication.ActivationOptions.activateAllWindows)
        }
        return "→ tmux \(target)"
    case "t3":
        let link = (j["web_link"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        guard let url = link.flatMap(URL.init(string:)) else { return "T3 Code の thread のリンクを作れない (environment id 未設定?)" }
        DispatchQueue.main.async { NSWorkspace.shared.open(url) }
        return "→ T3 Code thread \(j["thread_id"] as? String ?? "")"
    default:
        return "移動先が不明: \(j)"
    }
}

/// `claude-task focus <args>` を実行して移動する。失敗時は claude-task のメッセージを返す。
func focus(_ args: [String]) -> String {
    let r = run(taskBin, ["focus"] + args)
    guard r.ok, let j = jsonObject(r.out) else { return failureText(r, "claude-task focus が失敗") }
    return present(j)
}

/// 起動 (launch / spawn) が返した JSON の移動先へ移る。tmux は起動直後でまだ session が紐付いていないので target を直接指定する。
func presentLaunched(_ r: (out: String, err: String, ok: Bool), label: String) -> String {
    guard r.ok, let j = jsonObject(r.out) else { return failureText(r, "\(label) を起動できない") }
    if j["backend"] as? String == "tmux", let target = j["target"] as? String {
        return "起動: \(label) " + focus(["--tmux", target])
    }
    return "起動: \(label) " + present(j)
}

/// 未起動のタスクを claude-task launch で起動し (backend は CLAUDE_TASK_BACKENDS の順)、その session へ移る。
func launchTask(_ id: String) -> String {
    presentLaunched(run(taskBin, ["launch", id]), label: id)
}

/// 単独 session の作業ディレクトリ。~/.claude/CLAUDE.local.md の `- session_dir: <path>` (org 名を dotfiles に書かないため) を読み、無ければホーム。
func sessionDir() -> String {
    let home = NSHomeDirectory()
    let text = (try? String(contentsOfFile: home + "/.claude/CLAUDE.local.md", encoding: .utf8)) ?? ""
    for line in text.split(separator: "\n") where line.hasPrefix("- session_dir:") {
        let v = line.dropFirst("- session_dir:".count).trimmingCharacters(in: .whitespaces)
        if v.hasPrefix("~") { return home + v.dropFirst() }
        if !v.isEmpty { return v }
    }
    return home
}

/// session_dir 直下の git repo (名前 → 本体パス)。haiku に対象 repo を選ばせる候補。
func candidateRepos() -> [(name: String, path: String)] {
    let base = sessionDir()
    let names = (try? FileManager.default.contentsOfDirectory(atPath: base)) ?? []
    return names.sorted().compactMap { n in
        FileManager.default.fileExists(atPath: base + "/" + n + "/.git") ? (n, base + "/" + n) : nil
    }
}

struct Intake { var repo = "", type = "work", title = "" }

/// 指示から対象 repo・種別・タスク名を haiku で特定する (hook・skill・tool・session 保存なしの 1 回きりの呼び出し)。
/// 失敗や不正な出力のときは nil。
func classifyInstruction(_ instruction: String, repos: [String]) -> Intake? {
    let prompt = """
    次の指示を実行するタスクについて、対象の repo・種別・タスク名を決め、JSON 1 行だけを返してください (説明やコードフェンスは不要)。

    repo の候補: \(repos.joined(separator: ", "))
    - repo: 候補から 1 つ選ぶ。指示から決められないとき、または repo をまたぐときは空文字
    - type: 成果物が PR / コード変更なら "work"、調査・質問への回答など結論で閉じるなら "analysis"。不具合の報告 (「おかしい」「動かない」「エラーになる」) は、質問形でも "work" (調べて直すまでが依頼)。迷ったら "work"
    - title: 日本語 10-30 字の名詞句 (issue / PR 番号・repo 名は入れない)

    出力形式: {"repo":"","type":"work","title":""}

    指示:
    \(instruction)
    """
    let claude = ["/opt/homebrew/bin/claude", "/usr/local/bin/claude", NSHomeDirectory() + "/.local/bin/claude"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }
    guard let claude else { return nil }
    let r = run(claude, ["-p", "--model", "haiku", "--no-session-persistence", "--disable-slash-commands",
                         "--tools", "", "--settings", "{\"disableAllHooks\":true}", "--output-format", "text", prompt])
    guard r.ok, let open = r.out.firstIndex(of: "{"), let close = r.out.lastIndex(of: "}"), open < close,
          let j = jsonObject(String(r.out[open...close])) else { return nil }
    var i = Intake()
    i.repo = (j["repo"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if let t = j["type"] as? String, ["work", "analysis"].contains(t) { i.type = t }
    i.title = (j["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    return i
}

/// 指示から起動する。haiku で対象 repo を特定し、必ずタスクとして積んで (claude-task add)、起動 dir を決めてから
/// claude-task launch に渡す (backend は CLAUDE_TASK_BACKENDS の順)。repo を決められないときは session_dir で起動する。
func launchSession(_ instruction: String) -> String {
    let repos = candidateRepos()
    let intake = classifyInstruction(instruction, repos: repos.map { $0.name })
    let dir = repos.first { $0.name == intake?.repo }?.path ?? sessionDir()
    let type = intake?.type ?? "work"
    var title = intake?.title ?? ""
    if title.isEmpty { title = String(instruction.split(separator: "\n").first?.prefix(30) ?? "作業") }
    let body = instruction + "\n\n確認は挟まず、合意が要る場面だけ聞き返す。"
    let added = run(taskBin, ["add", "--type", type, "--dir", dir, "--priority", "4", "--customer", "全体", "--body", body, "--", title])
    let id = added.out.trimmingCharacters(in: .whitespacesAndNewlines)
    guard added.ok, id.hasPrefix("T-") else { return failureText(added, "タスクを積めない") }
    return presentLaunched(run(taskBin, ["launch", id]), label: "\(id) \(title)")
}

func raiseTerminalTab(tty: String) {
    let src = """
    tell application "Terminal"
      repeat with w in windows
        repeat with t in tabs of w
          if tty of t is "\(tty)" then
            set selected of t to true
            set index of w to 1
          end if
        end repeat
      end repeat
    end tell
    """
    var err: NSDictionary?
    NSAppleScript(source: src)?.executeAndReturnError(&err)
}

// MARK: - 表示モデル (ls --board-json の row / 区分)

/// 1 行。タスク・session の区別なく claude-task が作った値をそのまま持つ (id は row の key)
struct Row: Identifiable, Decodable {
    var id = ""
    var taskId = ""         // タスク外は ""
    var title = "", sub = ""
    var prio = 0            // 0 = なし
    var kind = ""
    var live = ""           // idle / waiting / busy / exited / ""
    var state = ""          // claude-task の状態ラベル
    var sessionId = ""
    var locator: Locator?   // 移動先 (claude-task の locator)。nil = 移動できない
    var depth = 0           // epic の子は 1
    var parentId = ""
    var hasKids = false
    var isLastKid = false   // epic の最後の子 (└─ にする)
    var openByDefault = false
    var launchable = false
    var prs: [String] = []  // owner/repo#N

    /// タスクに紐付いた session は生きているのに移動先が無い (起動すると二重になるので launchable にならない)
    var stuck: Bool { !taskId.isEmpty && locator == nil && !launchable && !live.isEmpty && live != "exited" }

    enum K: String, CodingKey {
        case key, task, title, sub, priority, kind, live, state, depth, parent, launchable, open, prs, locator
        case sessionId = "session_id", hasKids = "has_kids", isLastKid = "last_kid"
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        func s(_ k: K) -> String { (try? c.decodeIfPresent(String.self, forKey: k)) ?? "" }
        func b(_ k: K) -> Bool { (try? c.decodeIfPresent(Bool.self, forKey: k)) ?? false }
        func i(_ k: K) -> Int { (try? c.decodeIfPresent(Int.self, forKey: k)) ?? 0 }
        id = s(.key); taskId = s(.task); title = s(.title); sub = s(.sub); prio = i(.priority); kind = s(.kind); live = s(.live); state = s(.state)
        sessionId = s(.sessionId); depth = i(.depth); parentId = s(.parent)
        hasKids = b(.hasKids); isLastKid = b(.isLastKid); openByDefault = b(.open); launchable = b(.launchable)
        locator = try? c.decodeIfPresent(Locator.self, forKey: .locator)
        prs = (try? c.decodeIfPresent([String].self, forKey: .prs)) ?? []
    }
}

struct TaskSection: Identifiable, Decodable {
    var id: String { title }
    var title: String
    var rows: [Row]
    var collapsedByDefault: Bool

    enum K: String, CodingKey { case title, rows, collapsed }
    init(title: String, rows: [Row], collapsedByDefault: Bool) {
        self.title = title; self.rows = rows; self.collapsedByDefault = collapsedByDefault
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
        rows = (try? c.decodeIfPresent([Row].self, forKey: .rows)) ?? []
        collapsedByDefault = (try? c.decodeIfPresent(Bool.self, forKey: .collapsed)) ?? false
    }
}

/// `claude-task ls --board-json`。structure は「構造全体」の区分、sessions は起動済み session の平らな一覧
struct Board: Decodable {
    var structure: [TaskSection] = []
    var sessions: [Row] = []
}

// MARK: - Model

final class Model: ObservableObject {
    @Published var sections: [TaskSection] = []
    @Published var message = ""
    @Published var error = ""
    @Published var query = ""
    @Published var expanded: [String: Bool] = [:]
    @Published var hoverId = ""
    @Published var ordering = false   // @State は CLT 単体だと macro plugin が無くビルドできないので Model に持つ
    @Published var orderText = ""
    @Published var showUnmovable = false { didSet { refresh() } }   // true: 移動できない session (locator なし) も出す
    @Published var liveOnly = false { didSet { refresh() } }   // true: 起動済み session の一覧に切り替える
    private var timer: Timer?

    func isEpicOpen(_ r: Row) -> Bool { expanded[r.id] ?? r.openByDefault }

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        let showUnmovable = self.showUnmovable, liveOnly = self.liveOnly
        DispatchQueue.global(qos: .utility).async {
            // 起動済み session の一覧は移動先の有無で絞らない (「移動できない session も表示」は構造全体の側のトグル)
            let r = run(taskBin, ["ls", "--board-json"] + (showUnmovable || liveOnly ? ["--all-sessions"] : []))
            var secs: [TaskSection] = []
            var err = ""
            if let board = try? JSONDecoder().decode(Board.self, from: Data(r.out.utf8)) {
                secs = liveOnly
                    ? (board.sessions.isEmpty ? [] : [TaskSection(title: "起動済み session", rows: board.sessions, collapsedByDefault: false)])
                    : board.structure
            } else {
                err = "claude-task ls --board-json を読めない (\(taskBin))"
            }
            DispatchQueue.main.async {
                guard self.showUnmovable == showUnmovable, self.liveOnly == liveOnly else { return }
                if err.isEmpty { self.sections = secs }
                self.error = err
            }
        }
    }

    func order(_ text: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            let m = launchSession(text)
            DispatchQueue.main.async { self.message = m }
        }
    }

    /// 移動先 (tmux の pane / T3 Code の thread) があればそこへ、session の無いタスクなら起動して移る
    func act(_ r: Row) {
        DispatchQueue.global(qos: .userInitiated).async {
            let m: String
            if r.locator != nil { m = focus([r.taskId.isEmpty ? r.sessionId : r.taskId]) }
            else if r.launchable { m = launchTask(r.taskId) }
            else if r.stuck { m = "「\(r.title)」に紐付いた session は生きているが、移動先 (T3 Code の thread / tmux) を特定できない。二重起動を避けるため起動しない" }
            else { m = "「\(r.title)」は tmux / T3 Code 上の生きた session が無く、起動できる状態でもない" }
            DispatchQueue.main.async { self.message = m }
        }
    }
}

// MARK: - View

func liveColor(_ live: String) -> Color {
    switch live {
    case "busy": return .green
    case "idle", "waiting": return .orange
    case "exited": return .red
    default: return .gray.opacity(0.4)
    }
}

func liveLabel(_ live: String) -> String {
    switch live {
    case "busy": return "実行中"
    case "idle": return "idle"
    case "waiting": return "入力待ち"
    case "exited": return "終了"
    default: return ""
    }
}

/// 行右端のボタン。tmux は terminal、T3 Code は別アプリを開く矢印、未起動は play。
func locatorIcon(_ l: Locator?, launchable: Bool) -> String {
    switch l?.backend {
    case "t3": return "arrow.up.right.square"
    case "tmux": return "terminal"
    default: return launchable ? "play.circle" : "terminal"
    }
}

func locatorHelp(_ l: Locator?, launchable: Bool, stuck: Bool = false) -> String {
    switch l?.backend {
    case "t3": return "T3 Code の thread を開く"
    case "tmux": return "tmux の session に移動"
    default:
        if stuck { return "session は生きているが移動先を特定できない (二重起動を避けるため起動しない)" }
        return launchable ? "session を起動して開始 (tmux window / T3 Code thread)" : ""
    }
}

func prioLabel(_ p: Int) -> String { ["", "復旧", "優先", "目標", "その他"][min(max(p, 0), 4)] }
func prioColor(_ p: Int) -> Color { [.clear, .red, .orange, .blue, .gray][min(max(p, 0), 4)] }
func kindIcon(_ k: String) -> String { ["analysis": "🔍", "work": "🔧", "request": "📨", "epic": "📦", "session": "💬"][k] ?? "" }

/// epic の子の枝線。縦棒は epic の開閉 chevron (幅 14) の真下。最後の子は中央で止めて └ にする。
/// GeometryReader だと LazyVStack の再利用・開閉アニメーション中に寸法が古いまま残って崩れるため、Shape で描く
struct BranchLine: Shape {
    var isLast: Bool
    func path(in r: CGRect) -> Path {
        var p = Path()
        let x: CGFloat = 17, mid = r.midY
        p.move(to: CGPoint(x: x, y: r.minY))
        p.addLine(to: CGPoint(x: x, y: isLast ? mid : r.maxY))
        p.move(to: CGPoint(x: x, y: mid))
        p.addLine(to: CGPoint(x: x + 28, y: mid))
        return p
    }
}

/// 人の番の状態だけ色を付けて行に出す (nil = 出さない)
func stateColor(_ state: String) -> Color? { ["ユーザー確認": .orange, "PR確認": .purple][state] }

func prURL(_ pr: String) -> URL? {
    let p = pr.split(separator: "#")
    guard p.count == 2, Int(p[1]) != nil else { return nil }
    return URL(string: "https://github.com/\(p[0])/pull/\(p[1])")
}

struct RowView: View {
    let row: Row
    @ObservedObject var model: Model
    var body: some View {
        HStack(spacing: 8) {
          // 行本体 (epic では開閉のタップ領域)。右端の起動ボタンはタップ領域の外に置く
          HStack(spacing: 8) {
            if row.depth > 0 {
                // 枝線は行の背景に Path で描く (文字だと行間の padding で縦棒が途切れ、フォント差で幅もずれる)
                Spacer().frame(width: 38)
            } else if row.kind == "epic" {
                Button { model.expanded[row.id] = !model.isEpicOpen(row) } label: {
                    Image(systemName: model.isEpicOpen(row) ? "chevron.down" : "chevron.right").font(.caption2)
                        .frame(width: 14, height: 14).opacity(row.hasKids ? 1 : 0.25)
                }.buttonStyle(.plain)
            } else {
                Spacer().frame(width: 14)
            }
            Circle().fill(liveColor(row.live)).frame(width: 9, height: 9)
            Text(kindIcon(row.kind))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(row.title).lineLimit(1)
                    if row.prio > 0 {
                        Text(prioLabel(row.prio)).font(Font.caption2.monospaced()).padding(.horizontal, 5).padding(.vertical, 1)
                            .background(prioColor(row.prio).opacity(0.18)).foregroundColor(prioColor(row.prio)).cornerRadius(4)
                    }
                    if let c = stateColor(row.state) {
                        Text(row.state).font(Font.caption2).padding(.horizontal, 5).padding(.vertical, 1)
                            .background(c.opacity(0.18)).foregroundColor(c).cornerRadius(4)
                    }
                }
                if !row.sub.isEmpty { Text(row.sub).font(Font.caption.monospaced()).foregroundColor(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 4)
            ForEach(row.prs, id: \.self) { pr in
                if let u = prURL(pr) {
                    Button { NSWorkspace.shared.open(u) } label: {
                        Text("#" + (pr.split(separator: "#").last.map(String.init) ?? pr)).font(Font.caption.monospaced()).foregroundColor(.accentColor)
                    }.buttonStyle(.plain).help(pr)
                }
            }
            if !liveLabel(row.live).isEmpty { Text(liveLabel(row.live)).font(Font.caption.monospaced()).foregroundColor(.secondary) }
            if !row.taskId.isEmpty { Text(row.taskId).font(Font.caption.monospaced()).foregroundColor(.secondary) }
          }
          .contentShape(Rectangle())
          .onTapGesture { if row.kind == "epic" { model.expanded[row.id] = !model.isEpicOpen(row) } }
            Button { model.act(row) } label: {
                Image(systemName: locatorIcon(row.locator, launchable: row.launchable))
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(row.locator == nil && !row.launchable)
            .opacity(row.locator != nil || row.launchable ? 0.85 : 0.15)
            .help(locatorHelp(row.locator, launchable: row.launchable, stuck: row.stuck))
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(row.depth > 0 ? BranchLine(isLast: row.isLastKid).stroke(Color.secondary.opacity(0.6), lineWidth: 1) : nil)
        .background(model.hoverId == row.id ? Color.primary.opacity(0.06) : Color.clear)
        .contentShape(Rectangle())
        .onHover { if $0 { model.hoverId = row.id } else if model.hoverId == row.id { model.hoverId = "" } }
    }
}

private struct TaskSearchField: NSViewRepresentable {
    @Binding var query: String

    func makeCoordinator() -> Coordinator { Coordinator(query: $query) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = "検索 (タイトル / session / repo / T-n / PR / 状態)"
        field.sendsSearchStringImmediately = true
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.changed(_:))
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.query = $query
        if field.stringValue != query { field.stringValue = query }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var query: Binding<String>

        init(query: Binding<String>) { self.query = query }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSSearchField { changed(field) }
        }

        @objc func changed(_ field: NSSearchField) {
            if query.wrappedValue != field.stringValue { query.wrappedValue = field.stringValue }
        }
    }
}

struct ContentView: View {
    @ObservedObject var model: Model

    func isOpen(_ s: TaskSection) -> Bool { !model.query.isEmpty || (model.expanded[s.title] ?? !s.collapsedByDefault) }
    /// epic の子は epic が畳まれていると隠す。検索中は一致した行と、その子を持つ epic / 一致した epic の子を出す
    func filtered(_ s: TaskSection) -> [Row] {
        let q = model.query.lowercased()
        func hit(_ r: Row) -> Bool { (r.title + r.sub + r.taskId + " " + r.state + " " + r.prs.joined(separator: " ")).lowercased().contains(q) }
        if q.isEmpty {
            let epics = Dictionary(s.rows.filter { $0.kind == "epic" }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            return s.rows.filter { r in
                guard r.depth > 0, let e = epics[r.parentId] else { return true }
                return model.isEpicOpen(e)
            }
        }
        return s.rows.filter { r in
            hit(r) || s.rows.contains { $0.parentId == r.id && r.kind == "epic" && hit($0) }
                || (r.depth > 0 && s.rows.contains { $0.id == r.parentId && hit($0) })
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                TaskSearchField(query: $model.query)
                Button { model.ordering = true } label: { Image(systemName: "plus") }
                    .help("指示を書いて単独の session を起動する (単発で終わる / 内容次第で session 自体がタスク・epic になる)")
            }.padding(8)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(model.sections) { s in
                        let rows = filtered(s)
                        if !rows.isEmpty {
                            Button { model.expanded[s.title] = !isOpen(s) } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: isOpen(s) ? "chevron.down" : "chevron.right").font(.caption2).frame(width: 14, height: 14)
                                    Rectangle().fill(Color.secondary.opacity(0.5)).frame(width: 16, height: 1)
                                    Text(s.title).bold()
                                    Text("\(rows.filter { $0.depth == 0 }.count)件").foregroundColor(.secondary)
                                    Rectangle().fill(Color.secondary.opacity(0.5)).frame(height: 1)
                                }
                                .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 3).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            if isOpen(s) {
                                ForEach(rows) { r in
                                    RowView(row: r, model: model)
                                }
                            }
                        }
                    }
                }
            }
            Divider()
            HStack {
                Text(model.error.isEmpty ? model.message : model.error)
                    .font(.caption).foregroundColor(model.error.isEmpty ? .secondary : .red).lineLimit(1)
                Spacer()
                Toggle("起動済み session 一覧", isOn: $model.liveOnly).toggleStyle(.checkbox).controlSize(.small)
                    .help("区分や移動先の有無にかかわらず、起動済み session を応答が新しい順に並べる")
                if !model.liveOnly {
                    Toggle("移動できない session も表示", isOn: $model.showUnmovable).toggleStyle(.checkbox).controlSize(.small)
                        .help("tmux / T3 Code のどちらでも動いていない session (Claude app 等) も、タスク外・完了済みに出す")
                }
                Button("更新") { model.refresh() }.controlSize(.small)
            }.padding(.horizontal, 10).padding(.vertical, 5)
        }
        .font(.system(.body, design: .monospaced))
        .frame(minWidth: 460, minHeight: 360)
        .sheet(isPresented: $model.ordering) {
            VStack(alignment: .leading, spacing: 8) {
                Text("新しい session への指示").bold()
                TextEditor(text: $model.orderText)
                    .font(.system(.body, design: .monospaced)).frame(width: 440, height: 160)
                    .border(Color.secondary.opacity(0.4))
                Text("例: 〇〇 repo の△△を調べて / 請求画面の文言修正をして PR まで / T-12 を T-30 の子に移して").font(.caption).foregroundColor(.secondary)
                HStack {
                    Spacer()
                    Button("キャンセル") { model.ordering = false }.keyboardShortcut(.cancelAction)
                    Button("送る") {
                        let t = model.orderText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !t.isEmpty { model.order(t); model.orderText = "" }
                        model.ordering = false
                    }.keyboardShortcut(.return, modifiers: .command)
                }
            }.padding(16)
        }
    }
}

@main
struct ClaudeTaskGUI: App {
    @StateObject private var model = Model()
    var body: some Scene {
        WindowGroup("claude-task") { ContentView(model: model) }
            .defaultSize(width: 620, height: 760)
        Settings {
            Form { LaunchAtLoginToggle() }
                .padding(20)
                .frame(width: 340)
        }
    }
}
