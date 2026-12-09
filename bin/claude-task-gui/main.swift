// claude-task の一覧 GUI。`claude-task ls --json` と ~/.claude/sessions を読み、行のクリックで該当 session の tmux pane を前面に出す。
// 状態は持たず 3 秒ごとに導出し直す (claude-task の「保存せず導出する」方針に揃える)。
import AppKit
import SwiftUI

// MARK: - claude-task JSON

struct TaskItem: Decodable {
    var id = "", title = "", status = "", type = "work", live = "", sessionName = "", sessionId = ""
    var parent = "", repo = "", group = "", gate = "", gateNote = "", waitingOn = "", cron = ""
    var priority = 4, keysDone = 0
    var blocking: [String] = []
    var prs: [String] = []
    var kids: [String] = []
    var kidsOpen: [String] = []
    var kidsDone = 0

    enum K: String, CodingKey {
        case id, title, status, type, live, parent, repo, group, gate, priority, blocking, kids, cron, prs
        case sessionName = "session_name", sessionId = "session_id", gateNote = "gate_note"
        case waitingOn = "waiting_on", kidsOpen = "kids_open", kidsDone = "kids_done"
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        func s(_ k: K, _ def: String = "") -> String { (try? c.decodeIfPresent(String.self, forKey: k)) ?? def }
        id = s(.id); title = s(.title); status = s(.status); type = s(.type, "work"); live = s(.live)
        parent = s(.parent); repo = s(.repo); group = s(.group); gate = s(.gate); gateNote = s(.gateNote)
        sessionName = s(.sessionName); sessionId = s(.sessionId); waitingOn = s(.waitingOn); cron = s(.cron)
        priority = (try? c.decodeIfPresent(Int.self, forKey: .priority)) ?? 4
        blocking = (try? c.decodeIfPresent([String].self, forKey: .blocking)) ?? []
        prs = (try? c.decodeIfPresent([String].self, forKey: .prs)) ?? []
        kids = (try? c.decodeIfPresent([String].self, forKey: .kids)) ?? []
        kidsOpen = (try? c.decodeIfPresent([String].self, forKey: .kidsOpen)) ?? []
        kidsDone = (try? c.decodeIfPresent(Int.self, forKey: .kidsDone)) ?? 0
    }
}

struct Untracked: Decodable {
    var sessionId = "", name = "", status = "", repo = "", group = "", task = "", taskTitle = "", parent = ""
    var priority = 0
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        task = (try? c.decode(String.self, forKey: .task)) ?? ""
        sessionId = (try? c.decode(String.self, forKey: .sessionId)) ?? ""
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        status = (try? c.decode(String.self, forKey: .status)) ?? ""
        repo = (try? c.decode(String.self, forKey: .repo)) ?? ""
        group = (try? c.decode(String.self, forKey: .group)) ?? ""
        taskTitle = (try? c.decode(String.self, forKey: .taskTitle)) ?? ""
        parent = (try? c.decode(String.self, forKey: .parent)) ?? ""
        priority = (try? c.decode(Int.self, forKey: .priority)) ?? 0
    }
    enum CodingKeys: String, CodingKey { case sessionId, name, status, repo, group, task, parent, priority; case taskTitle = "task_title" }
}

struct Snapshot: Decodable {
    var tasks: [TaskItem] = []
    var untracked: [Untracked] = []
    var finished: [Untracked] = []   // 閉じたタスクの live session (task = 閉じたタスク ID)
}

// MARK: - session registry (~/.claude/sessions/<pid>.json、非公式フォーマット)

struct RegSession {
    var cwd: String
    var tmux: String?   // "<session>:<@window>.<%pane>"
    var alive: Bool
}

func readRegistry() -> [String: RegSession] {
    let dir = claudeConfig.appendingPathComponent("sessions").path
    var out: [String: RegSession] = [:]
    for f in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where f.hasSuffix(".json") {
        guard let data = FileManager.default.contents(atPath: dir + "/" + f),
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sid = j["sessionId"] as? String, let pid = j["pid"] as? Int else { continue }
        out[sid] = RegSession(cwd: j["cwd"] as? String ?? "", tmux: j["tmux"] as? String, alive: kill(Int32(pid), 0) == 0)
    }
    return out
}

// MARK: - 外部コマンド

let toolPath = "/opt/homebrew/opt/coreutils/libexec/gnubin:/opt/homebrew/opt/findutils/libexec/gnubin:/opt/homebrew/opt/gnu-sed/libexec/gnubin:/opt/homebrew/opt/grep/libexec/gnubin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + NSHomeDirectory() + "/dotfiles/bin"

@discardableResult
func run(_ exe: String, _ args: [String]) -> (out: String, ok: Bool) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = toolPath + ":" + (env["PATH"] ?? "")
    p.environment = env
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = Pipe()
    do { try p.run() } catch { return ("\(error)", false) }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()  // wait より先に読む (出力が大きいとブロックするため)
    p.waitUntilExit()
    return (String(decoding: data, as: UTF8.self), p.terminationStatus == 0)
}

let tmuxBin: String = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"]
    .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/opt/homebrew/bin/tmux"
let taskBin: String = ProcessInfo.processInfo.environment["CLAUDE_TASK_BIN"] ?? NSHomeDirectory() + "/dotfiles/bin/claude-task"

func tmux(_ args: [String]) -> (out: String, ok: Bool) { run(tmuxBin, args) }

// MARK: - tmux へのフォーカス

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

/// 該当 pane を tmux 内で選択し、その client を持つ端末アプリ (Terminal.app なら該当 tab) を前面に出す。失敗時はメッセージを返す。
func focusTmux(_ target: String) -> String {
    guard let colon = target.firstIndex(of: ":") else { return "tmux 情報が不正: \(target)" }
    let session = String(target[..<colon])
    let parts = target[target.index(after: colon)...].split(separator: ".").map(String.init)
    guard parts.count == 2 else { return "tmux 情報が不正: \(target)" }
    let (window, pane) = (parts[0], parts[1])

    guard tmux(["select-window", "-t", window]).ok, tmux(["select-pane", "-t", pane]).ok else {
        return "tmux の \(window)/\(pane) が見つからない (session 終了済み?)"
    }
    // 最後に操作した client を対象にする
    let listed = tmux(["list-clients", "-F", "#{client_activity} #{client_pid} #{client_name}"]).out
    var clients: [[String]] = []
    for line in listed.split(separator: "\n") {
        let f = line.split(separator: " ", maxSplits: 2).map(String.init)
        if f.count == 3 { clients.append(f) }
    }
    clients.sort { (Int($0[0]) ?? 0) > (Int($1[0]) ?? 0) }
    guard let cl = clients.first else { return "tmux client が無い (tmux に attach した端末が必要)" }
    _ = tmux(["switch-client", "-c", cl[2], "-t", "=" + session])

    if let app = ancestorApp(of: Int32(cl[1]) ?? 0) {
        if app.bundleIdentifier == "com.apple.Terminal" { raiseTerminalTab(tty: cl[2]) }
        app.activate(options: NSApplication.ActivationOptions.activateAllWindows)
    }
    return "→ \(session) \(window) \(pane)"
}

func shq(_ x: String) -> String { "'" + x.replacingOccurrences(of: "'", with: "'\\''") + "'" }

private func sessionName(_ preferred: String) -> String {
    let windows = Set(tmux(["list-windows", "-a", "-F", "#{window_name}"]).out.split(separator: "\n").map(String.init))
    if !preferred.isEmpty, !windows.contains(preferred) { return preferred }

    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyyMMdd't'HHmmssSSS'z'"
    let base = (preferred.isEmpty ? "work" : preferred) + "-" + formatter.string(from: Date())
    var name = base
    var index = 2
    while windows.contains(name) {
        name = "\(base)-\(index)"
        index += 1
    }
    return name
}

/// 未起動のタスクを、最後に操作した tmux client の session に新しい window として起動し (/delegate の task: 指定と同じ組み立て)、その window へ移る。
func launchTask(_ id: String) -> String {
    let r = run(taskBin, ["launch-spec", id])
    guard r.ok, let j = try? JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [String: Any],
          let dir = j["dir"] as? String, let prompt = j["prompt"] as? String else {
        return "\(id) を起動できない (claude-task launch-spec が失敗: dir 未定 / 開始待ち等)"
    }
    let listed = tmux(["list-clients", "-F", "#{client_activity} #{session_name}"]).out
    var best: (Int, String)?
    for line in listed.split(separator: "\n") {
        let f = line.split(separator: " ", maxSplits: 1).map(String.init)
        if f.count == 2, (Int(f[0]) ?? 0) >= (best?.0 ?? -1) { best = (Int(f[0]) ?? 0, f[1]) }
    }
    guard let session = best?.1 else { return "tmux client が無い (tmux に attach した端末が必要)" }
    let name = sessionName(j["session_name"] as? String ?? "")
    let model = (j["model"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "sonnet"  // 種別の既定は launch-spec が決める
    let cmd = "claude --name \(shq(name)) --model \(shq(model)) \(shq(prompt))"
    let w = tmux(["new-window", "-d", "-P", "-F", "#{session_name}:#{window_id}.#{pane_id}", "-t", "=" + session + ":",
                  "-n", name, "-c", dir, "-e", "CLAUDE_TASK_ID=" + id, cmd])
    guard w.ok else { return "tmux new-window に失敗 (dir: \(dir))" }
    let target = w.out.trimmingCharacters(in: .whitespacesAndNewlines)
    return "起動: \(id) " + focusTmux(target)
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

/// 指示を渡した単独の session を、最後に操作した tmux client の session に新しい window として起動する。
/// 単発で終えるか、session 自体をタスク / epic にするかは、起動された session が指示の内容で決める。
func launchSession(_ instruction: String) -> String {
    let listed = tmux(["list-clients", "-F", "#{client_activity} #{session_name}"]).out
    var best: (Int, String)?
    for line in listed.split(separator: "\n") {
        let f = line.split(separator: " ", maxSplits: 1).map(String.init)
        if f.count == 2, (Int(f[0]) ?? 0) >= (best?.0 ?? -1) { best = (Int(f[0]) ?? 0, f[1]) }
    }
    guard let session = best?.1 else { return "tmux client が無い (tmux に attach した端末が必要)" }
    let proposed = run(taskBin, ["session-name", instruction])
    let name = sessionName(proposed.ok ? proposed.out.trimmingCharacters(in: .whitespacesAndNewlines) : "")
    let sessionID = UUID().uuidString.lowercased()
    let prompt = """
    次の指示を、この session で実行してください。作業ディレクトリは複数 repo の親なので、対象の repo は指示から判断して移動・参照する (決まらないときだけ聞き返す)。

    指示:
    \(instruction)

    進め方は指示の内容で決める。確認は挟まず、合意が要る場面だけ聞き返す。
    - 単発で済む (調査・質問への回答・軽い修正・タスクの移動や drop など): そのまま実行して終える。タスクにしない
    - 追跡する価値がある (PR まで続く作業、日をまたぐ、後で見返す): この session 自体をタスクにする。`claude-task adopt \(sessionID) <title>` で取り込み (title は日本語 10-30 字の名詞句。issue / PR 番号・repo 名は入れない)、`claude-task set T-<n> type=<work|analysis> dir=<repo の本体パス (~ 始まり)> priority=<1-4> customer=<名前|全体> body=<自己完結した依頼文>` で整える。work なら作業内容だけを表す短い英語の kebab-case を考え、`claude-task worktree-name T-<n> <候補>` の出力を EnterWorktree の name に渡す。候補を作れないときは省略する。完了は種別ごとの手順 (work: PR 作成時に `claude-task set T-<n> prs=<owner/repo#N>`、analysis: `claude-task done T-<n> <結論>`)
    - 複数の独立した作業に割れる: この session を epic として取り込み (type=epic、summary 必須)、子は `claude-task add --parent T-<n> --type <...> --dir <dir> --priority <1-4> --body <依頼文> -- <title>` で積む (順序があれば --blocked-by)。epic の session は振り分けと進捗の親で、自分では実装しない
    - 自動で作るブランチ名と worktree 名は作業内容だけで決める。個人名、アカウント名、タスク番号は入れない。
    - 優先度は 1 復旧 / 2 優先 / 3 目標 / 4 その他。迷ったら 4 (格上げはユーザーが決める)
    - タスクファイルは直接編集せず、必ず claude-task 経由で読み書きする。積む前に `claude-task ls --all --json` で同じ内容の未完了タスクが無いか確認する
    """
    let cmd = "claude --name \(shq(name)) --session-id \(shq(sessionID)) --model sonnet \(shq(prompt))"
    let w = tmux(["new-window", "-d", "-P", "-F", "#{session_name}:#{window_id}.#{pane_id}", "-t", "=" + session + ":",
                  "-n", name, "-c", sessionDir(), cmd])
    guard w.ok else { return "tmux new-window に失敗" }
    return "起動: \(name) " + focusTmux(w.out.trimmingCharacters(in: .whitespacesAndNewlines))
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

// MARK: - 表示モデル

struct Row: Identifiable {
    var id: String
    var taskId: String      // タスク外は ""
    var title: String
    var sub: String
    var prio: Int           // 0 = なし
    var kind: String
    var live: String        // idle / waiting / busy / exited / ""
    var sessionId: String
    var tmuxTarget: String? // 生きていて tmux 内なら値あり
    var depth = 0           // epic の子は 1
    var parentId = ""
    var hasKids = false
    var isLastKid = false   // epic の最後の子 (└─ にする)
    var launchable: Bool { taskId != "" && tmuxTarget == nil && ["queued", "inbox", "running", "waiting"].contains(status) }
    var status = ""
    var openByDefault = false
    var prs: [String] = []   // owner/repo#N
    var hasSession = false
    var lastResponse: Date?

    var sessionOrder: (Int, Date) { (hasSession ? 1 : 0, lastResponse ?? .distantPast) }
}

struct TaskSection: Identifiable {
    var id: String { title }
    var title: String
    var rows: [Row]
    var collapsedByDefault: Bool
}

func buildTaskSections(_ s: Snapshot, reg: [String: RegSession], showNoTmux: Bool) -> [TaskSection] {
    let titles = Dictionary(s.tasks.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
    func tmuxTarget(_ sid: String) -> String? {
        guard !sid.isEmpty, let r = reg[sid], r.alive else { return nil }
        return r.tmux
    }
    func gated(_ t: TaskItem) -> Bool { t.gate != "" && (t.status != "running" || t.live == "exited" || t.live == "") }
    func row(_ t: TaskItem) -> Row {
        var sub: [String] = []
        if !t.sessionName.isEmpty { sub.append(t.sessionName) }
        if !t.repo.isEmpty { sub.append(t.group != "" && t.group != t.repo ? "\(t.group)/\(t.repo)" : t.repo) }
        if t.type == "epic" { sub.append("子 \(t.kidsDone + t.kids.count - t.kidsOpen.count)/\(t.kidsDone + t.kids.count)") }
        if t.type == "schedule" { sub.append("⏰ " + t.cron) }
        else if gated(t) { sub.append("⏸ " + t.gateNote) }
        else if !t.blocking.isEmpty { sub.append("⛔ " + t.blocking.map { titles[$0] ?? $0 }.joined(separator: "・") + " 待ち") }
        else if t.status == "waiting", !t.waitingOn.isEmpty { sub.append("📨 " + t.waitingOn + " 待ち") }
        return Row(id: t.id, taskId: t.id, title: t.title, sub: sub.joined(separator: " · "), prio: t.priority,
                   kind: t.type, live: t.status == "running" ? t.live : "", sessionId: t.sessionId, tmuxTarget: tmuxTarget(t.sessionId),
                   depth: t.type != "epic" && epicIds.contains(t.parent) ? 1 : 0, parentId: t.parent, hasKids: !t.kids.isEmpty, status: t.status, prs: t.prs)
    }
    // 2 層: 1 層目は区分 (タスク外 / 優先度 1〜4 / 保留)、2 層目は epic とタスク。epic だけ子を畳んで持つ
    //   epic の子は epic の区分に入る。区分は epic 自身の priority (epic に属さないタスクは自分の priority)。
    //   日付ゲート中の epic / タスクは 保留 に出す (session が生きている running は除く)
    let epicIds = Set(s.tasks.filter { $0.type == "epic" }.map { $0.id })
    let open = s.tasks.filter { $0.status != "done" && $0.status != "dropped" }
    // schedule は done しない常設なので優先度の区分に混ぜず、末尾の専用区分に出す
    let schedules = open.filter { $0.type == "schedule" }
    let units = open.filter { $0.type != "schedule" && ($0.type == "epic" || !epicIds.contains($0.parent)) }
    func isLive(_ x: TaskItem) -> Bool { x.status == "running" && ["idle", "waiting", "busy"].contains(x.live) }
    func num(_ x: TaskItem) -> Int { Int(x.id.dropFirst(2)) ?? 0 }
    func kidsOf(_ e: TaskItem) -> [TaskItem] {
        open.filter { $0.parent == e.id }.sorted {
            func rank(_ x: TaskItem) -> Int { isLive(x) ? 0 : x.blocking.isEmpty ? 1 : 2 }
            return (rank($0), $0.priority, num($0)) < (rank($1), $1.priority, num($1))
        }
    }
    // 完了済みタスクの session は元の位置に戻す: 親が未完了の epic ならその子、無ければ priority の段、どちらも分からなければ専用の段
    func finRow(_ u: Untracked, depth: Int) -> Row {
        Row(id: "f-" + u.sessionId, taskId: "", title: "✔ \(u.task) \(u.taskTitle)",
            sub: [u.name, u.group != "" && u.group != u.repo ? "\(u.group)/\(u.repo)" : u.repo].filter { !$0.isEmpty }.joined(separator: " · ") + " · 完了済み (session 終了してよい)",
            prio: 0, kind: "session", live: u.status, sessionId: u.sessionId, tmuxTarget: tmuxTarget(u.sessionId),
            depth: depth, parentId: u.parent)
    }
    let finAll = s.finished.filter(shown)
    let openEpicIds = Set(open.filter { $0.type == "epic" }.map { $0.id })
    let finByEpic = Dictionary(grouping: finAll.filter { openEpicIds.contains($0.parent) }, by: { $0.parent })
    let finPrio = finAll.filter { !openEpicIds.contains($0.parent) && (1...4).contains($0.priority) }
    let finRest = finAll.filter { !openEpicIds.contains($0.parent) && !(1...4).contains($0.priority) }
    func rows(_ items: [TaskItem]) -> [Row] {
        let sorted = items.sorted {
            func act(_ x: TaskItem) -> Int { isLive(x) || kidsOf(x).contains(where: isLive) ? 0 : 1 }
            return (act($0), num($0)) < (act($1), num($1))
        }
        var out: [Row] = []
        for u in sorted {
            var r = row(u)
            if u.type == "epic" {
                let kids = kidsOf(u)
                r.openByDefault = isLive(u) || kids.contains(where: isLive)
                out.append(r)
                var kr = kids.map(row)
                kr += (finByEpic[u.id] ?? []).map { finRow($0, depth: 1) }
                if !kr.isEmpty { kr[kr.count - 1].isLastKid = true }
                out.append(contentsOf: kr)
            } else { out.append(r) }
        }
        return out
    }
    let held = units.filter { gated($0) }
    var out: [TaskSection] = []
    // tmux 外 (Claude app / bg) の session は遷移できないので、既定ではタスク外・完了済みから隠す
    func shown(_ u: Untracked) -> Bool { showNoTmux || tmuxTarget(u.sessionId) != nil }
    let un = s.untracked.filter(shown).map { u in
        Row(id: "u-" + u.sessionId, taskId: "", title: u.name.isEmpty ? String(u.sessionId.prefix(8)) : u.name,
            sub: [u.group != "" && u.group != u.repo ? "\(u.group)/\(u.repo)" : u.repo].filter { !$0.isEmpty }.joined(),
            prio: 0, kind: "session", live: u.status, sessionId: u.sessionId, tmuxTarget: tmuxTarget(u.sessionId))
    }
    out.append(TaskSection(title: "タスク外", rows: un, collapsedByDefault: false))
    let fin = finRest.map { finRow($0, depth: 0) }
    out.append(TaskSection(title: "完了済みタスクの session (終了してよい)", rows: fin, collapsedByDefault: true))
    for p in 1...4 {
        out.append(TaskSection(title: "\(p) \(prioLabel(p))", rows: rows(units.filter { !gated($0) && $0.priority == p }) + finPrio.filter { $0.priority == p }.map { finRow($0, depth: 0) }, collapsedByDefault: false))
    }
    out.append(TaskSection(title: "保留 (日付待ち)",
                           rows: rows(held.sorted { ($0.gate == "due" ? 0 : 1, num($0)) < ($1.gate == "due" ? 0 : 1, num($1)) }),
                           collapsedByDefault: true))
    out.append(TaskSection(title: "スケジュール (起動している間 実行し続ける)", rows: rows(schedules), collapsedByDefault: false))
    return out.filter { !$0.rows.isEmpty }
}

func sortedBySession(_ sections: [TaskSection], registry: [String: RegSession], projects: URL, flat: Bool) -> [TaskSection] {
    func isActive(_ row: Row) -> Bool {
        !row.sessionId.isEmpty && (registry[row.sessionId]?.alive ?? ["idle", "waiting", "busy"].contains(row.live))
    }
    let ids = Set(sections.flatMap(\.rows).filter(isActive).map(\.sessionId))
    let responses = sessionResponses(ids: ids, registry: registry, projects: projects)
    func withResponse(_ row: Row) -> Row {
        var row = row
        row.hasSession = isActive(row)
        if row.hasSession { row.lastResponse = responses[row.sessionId] }
        return row
    }
    if flat {
        return liveSessionList(sections.flatMap(\.rows).map(withResponse))
    }
    return sections.map { section in
        var section = section
        var groups: [[Row]] = []
        for row in section.rows.map(withResponse) {
            if row.depth > 0, let root = groups.last?.first, root.kind == "epic", root.id == row.parentId {
                groups[groups.count - 1].append(row)
            } else {
                groups.append([row])
            }
        }
        let ordered = groups.map { group in
            (group, group.map(\.sessionOrder).max { $0 < $1 } ?? (0, .distantPast))
        }.sorted { $0.1 > $1.1 }
        section.rows = ordered.flatMap { group, _ -> [Row] in
            guard var root = group.first, group.count > 1 else { return group }
            var children = group.dropFirst().sorted { $0.sessionOrder > $1.sessionOrder }
            for index in children.indices {
                children[index].isLastKid = index == children.count - 1
            }
            root.hasKids = true
            root.openByDefault = root.hasSession || children[0].hasSession
            return [root] + children
        }
        return section
    }
}

/// 区分を外し、起動済み session を応答が新しい順に並べる。
private func liveSessionList(_ candidates: [Row]) -> [TaskSection] {
    var seen = Set<String>()
    var rows: [Row] = []
    for r in candidates where r.hasSession && seen.insert(r.sessionId).inserted {
        var x = r
        x.depth = 0; x.parentId = ""; x.hasKids = false; x.isLastKid = false
        rows.append(x)
    }
    rows.sort { $0.sessionOrder > $1.sessionOrder }
    return rows.isEmpty ? [] : [TaskSection(title: "起動済み session", rows: rows, collapsedByDefault: false)]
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
    @Published var showNoTmux = false { didSet { refresh() } }
    @Published var liveOnly = false { didSet { refresh() } }   // true: 起動済み session の一覧に切り替える
    private var timer: Timer?

    func isEpicOpen(_ r: Row) -> Bool { expanded[r.id] ?? r.openByDefault }

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        let showNoTmux = self.showNoTmux, liveOnly = self.liveOnly
        DispatchQueue.global(qos: .utility).async {
            let r = run(taskBin, ["ls", "--json"])
            let reg = readRegistry()
            var secs: [TaskSection] = []
            var err = ""
            if let snap = try? JSONDecoder().decode(Snapshot.self, from: Data(r.out.utf8)) {
                let grouped = buildTaskSections(snap, reg: reg, showNoTmux: showNoTmux || liveOnly)
                secs = sortedBySession(grouped, registry: reg, projects: claudeConfig.appendingPathComponent("projects"), flat: liveOnly)
            } else {
                err = "claude-task ls --json を読めない (\(taskBin))"
            }
            DispatchQueue.main.async {
                guard self.showNoTmux == showNoTmux, self.liveOnly == liveOnly else { return }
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

    /// 生きた session があればその pane へ、session の無いタスク なら window を起動して移る
    func act(_ r: Row) {
        DispatchQueue.global(qos: .userInitiated).async {
            let m: String
            if let target = r.tmuxTarget { m = focusTmux(target) }
            else if r.launchable { m = launchTask(r.taskId) }
            else { m = "「\(r.title)」は tmux 上の生きた session が無く、起動できる状態でもない" }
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

func prioLabel(_ p: Int) -> String { ["", "復旧", "優先", "目標", "その他"][min(max(p, 0), 4)] }
func prioColor(_ p: Int) -> Color { [.clear, .red, .orange, .blue, .gray][min(max(p, 0), 4)] }
func kindIcon(_ k: String) -> String { ["analysis": "🔍", "work": "🔧", "request": "📨", "epic": "📦", "schedule": "⏰", "session": "💬"][k] ?? "" }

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
                Image(systemName: row.tmuxTarget != nil ? "terminal" : row.launchable ? "play.circle" : "terminal")
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(row.tmuxTarget == nil && !row.launchable)
            .opacity(row.tmuxTarget != nil || row.launchable ? 0.85 : 0.15)
            .help(row.tmuxTarget != nil ? "tmux の session に移動" : row.launchable ? "tmux に window を起動して開始" : "")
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
        field.placeholderString = "検索 (タイトル / session / repo / T-n / PR)"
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
        func hit(_ r: Row) -> Bool { (r.title + r.sub + r.taskId + " " + r.prs.joined(separator: " ")).lowercased().contains(q) }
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
                    .help("区分や tmux の有無にかかわらず、起動済み session を応答が新しい順に並べる")
                if !model.liveOnly {
                    Toggle("tmux 外の session も表示", isOn: $model.showNoTmux).toggleStyle(.checkbox).controlSize(.small)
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
