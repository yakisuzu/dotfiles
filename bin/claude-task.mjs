#!/usr/bin/env node
//
// claude-task - Claude session をまたぐタスク管理 (/hadou で積む・起動する、/bankai で把握・振り分ける)
//
// 状態の正は ~/.claude/plans/.tasks/<id>.json。書き込みはこのスクリプト経由のみ (スキーマと状態遷移を固定する)。
// 置くのは未完了のタスクだけ。done / drop した時点でファイルを消し、closed/<id>.json に最小限 (title・種別・依存・PR・session) だけ残す。
// closed は一覧では読まず ID か session_id で 1 件だけ引き (statusline・show 用)、7 日で消す。結論は plan / issue / PR 側に書く。
// session の生死・返事待ち・ブロック中は保存せず、表示のたびに session registry とタスク間依存から導出する。
// 設計: dotfiles/claude/docs/task-system-design.md
//
// Usage:
//   claude-task add [--type T] [--parent T-n] [--dir D] [--priority 1-4] [--customer C] [--summary S]
//                   [--blocked-by T-1,T-2] [--waiting-on W] [--start-on YYYY-MM-DD] [--hold-until YYYY-MM-DD] [--cron "M H DoM Mon DoW"]
//                   [--body TEXT] <title...>
//                                    type (既定 work。成果物と完了条件で分ける):
//                                      analysis 分析  成果物は結論 (問題なし / issue / Slack)。worktree を切らない。done には結論が必須
//                                      work     作業  成果物は PR / issue / Slack 報告 (自分がするレビューも含む)。worktree を切る
//                                      request  依頼  他者に作業・回答・レビューを依頼して待つ。--waiting-on (相手・URL) で waiting になる
//                                      epic     epic  ユースケースごとの親。子 (--parent で指す) の完了が成果。子が残っていると done できない
//                                      schedule スケジュール  done しない常設タスク (drop のみ)。--cron 必須。session を起動している間、CronCreate で body を cron 式どおりに実行し続ける。
//                                               一覧では保留の下の「スケジュール」に分け、起動可能・Slack 報告には出さない。parent は持てない
//                                    parent: 所属 epic (1 段のみ)。epic 内の順序は blocked_by で表す。子の一覧は保存せず導出する
//                                    customer: お客さん名。プロダクト全体の作業は「全体」、未確認なら空 (Slack では「未確認」)
//                                    summary: 機能単位の概要。epic に属さないタスクだけ Slack 報告の段落になる (epic の子は epic 単位)。空なら title
//                                    priority (既定は epic の子なら epic と同じ、それ以外は 4):
//                                      1 復旧   アラート・脆弱性・e2e/CI などテスト復旧 (プロダクト継続に問題がある作業)
//                                      2 優先   問い合わせ対応・レビュー確認など (待っている人がいる作業)
//                                      3 目標   月目標・顧客約束を含む、戦略的にやるべき作業
//                                      4 その他 約束しておらず今ではない。着手するなら目標への格上げ調整が先 (自動起動しない)
//                                    日付ゲート (2 種類。前日までは一覧の通常セクションから外れ、起動・催促の提案対象にならない):
//                                      start_on   開始日。その日まで完全停止 (「開始待ち」。launch-spec も拒否)。当日から通常のタスクに戻る
//                                      hold_until 保留期限。その日まで保留 (「保留中」。依頼の催促をしない)。当日から「保留期限到来 (要判断)」として先頭に出す
//                                                 (リマインダー。催促する・done にする・hold_until= で延ばすのいずれかを人が決める)
//                                    タスクを追加し ID を出力。--waiting-on ありなら waiting、dir 指定ありなら queued、無しなら inbox
//   claude-task ls [--all] [--json|--slack|--board [--expand]|--board-json] [--all-sessions]
//                                    状態別に一覧 (返事待ち/実行中/要確認/依頼中/起動可能/ブロック中/inbox/タスク外 session)
//                                    --board-json は GUI・--board が描く一覧のビューモデル (区分・並び・状態ラベル・補足・起動可否を CLI が組み立てる):
//                                    {today, structure: [{title, collapsed, rows}], sessions: [row]}。structure は「構造全体」(区分 → epic と子)、
//                                    sessions は生きた session を最後の応答が新しい順に平らに並べたもの。row は {key, task, title, sub, priority, kind,
//                                    live, status, state, depth, parent, has_kids, last_kid, open, launchable, session_id, last_response (ISO 8601。無ければ ""),
//                                    locator, prs}。--all-sessions は移動先 (locator) の無い session も含める (既定は locator のある session だけ。
//                                    ただし構造全体のタスクの行は絞らない)
//                                    --board は同じモデルの Markdown (/hadou・/bankai の実行後表示用。T3 Code の thread にそのまま貼る)。
//                                    見出しは「起動済み session」「構造全体」。既定で畳む区分は件数だけ出し、--expand で全部展開する
//                                    --board では locator が T3 Code の行はタイトルが thread へのリンク (t3-thread://。T3 は Markdown のリンクだけが移動に使える)、
//                                    tmux の行は末尾に `tmux` の印、起動できる行は `/hadou <n>` を添える
//                                    --json の各タスクと untracked / finished の各 session には locator (移動先。移動できなければ null) が付く:
//                                    {"backend":"tmux","target"} | {"backend":"t3","thread_id","link","web_link"}。タスクは locate の先頭と同じ。
//                                    タスク外の session は registry の tmux、T3 Code の session はプロセスの T3CODE_THREAD_ID から引く。
//                                    session_alive / session_cwd (紐付いた session の生死と cwd) も付く
//                                    --slack は Slack 報告用 mrkdwn (優先度 (epic の子は epic の優先度) ごとの見出し + epic (無ければ概要) ごとの段落「お客さん名: 概要」。
//                                    優先度 4 (その他) は「4 その他 N件」に畳む。番号・session・状態は出さず、段落内のタスクは依存順に並べる。日付ゲート中のタスクは末尾の「保留」の段に日付付きで分ける)
//   claude-task tree [<epic>]        epic の子を依存順の木で表示 (省略時は未完了の全 epic)
//   claude-task show <id>            タスクの JSON を表示 (閉じたタスクは closed/ の最小限の記録)。t3_thread_id は T3 Code の thread id (ls --json は t3_link も出す)
//   claude-task set <id> key=value.. 変更可能キー: title type parent dir priority customer summary body blocked_by prs result cron
//                                    waiting_on start_on hold_until plan_topic t3_thread_id status
//                                    (body は起動時の最初のプロンプト。変更すると log に記録する)
//                                    (blocked_by/prs はカンマ区切り。inbox に dir を入れると queued になる。waiting_on を入れると waiting になる)
//                                    (start_on / hold_until は YYYY-MM-DD。空にすると外れる。変更は log に残す)
//                                    (cron は 5 フィールドの cron 式 (ローカル時刻)。schedule 種別の実行間隔。変更は log に残す)
//   claude-task log <id> <msg...>    ログ追記
//   claude-task link <id> <session_id> [session_name] [t3_thread_id]
//                                    session と紐付けて running にする (SessionStart hook が呼ぶ)
//   claude-task adopt <session名|session_id> [title...]
//                                    タスク外の live session を running タスクとして取り込む
//   claude-task done <id> [result...] / drop <id>
//                                    完了 / 取り下げ。タスクのファイルを消し、closed/ に最小限の記録を 7 日だけ残す
//                                    (analysis は result 必須、epic は子が残っていると拒否、schedule は done 不可で drop のみ)。
//                                    result は出力に表示するだけで保存しない。残したい結論は先に plan (research-*.md) / issue / PR に書く。
//                                    analysis の result が 100 字を超えるのに URL も plan のファイル名も含まなければ拒否する
//                                    直後に起動可能になったタスクと done 候補の epic を表示し、タスクの repo ルートで
//                                    delete_git_merged_branch.sh を実行して merge 済み branch と worktree を片付ける
//                                    (cwd が worktree 内なら実行せず案内のみ)
//   claude-task launch-spec <id>     起動仕様を JSON で出力 {id, dir, session_name, worktree, model, prompt}。dir は本体 repo のルート。
//   claude-task spawn --name N --dir D [--model alias] [--task T-n] [--session-id UUID] [--backend tmux|t3] -- <prompt>
//                                    session を backend (tmux window / T3 Code thread) で起動し、1 行の JSON を出す。
//                                    {"backend":"tmux","name","target":"<session>:<@window>.<%pane>"} または
//                                    {"backend":"t3","name","thread_id","link" (アプリ内 t3-thread://),"web_link"}。
//                                    backend は CLAUDE_TASK_BACKENDS (カンマ区切り tmux,t3) の順に「使えるか」を見て最初に起動できたもの。
//                                    未設定時は T3CODE_THREAD_ID があれば t3,tmux、無ければ tmux,t3。--backend 指定時はその 1 つだけ試す。
//                                    tmux は起動中の tmux client があるときだけ使える (起動先は $TMUX 内ならその session、無ければ最後に操作した client の session)。
//                                    t3 は未登録の dir なら t3 project add して 1 回だけ再試行する。--session-id は t3 では無視。
//                                    --task を渡すと tmux は CLAUDE_TASK_ID を渡し、t3 はプロンプトにタスク行を足して t3_thread_id を記録する。
//                                    外部コマンドは CLAUDE_TASK_TMUX_BIN / CLAUDE_TASK_T3_BIN で差し替えられる (テスト用)
//   claude-task launch <id> [--backend tmux|t3] [--fresh]
//                                    既に移動先がある (session が生きている / T3 の thread がある) なら起動せず、その移動先に "existing":true を付けて返す。
//                                    紐付いた session が終了済みで transcript が残っていれば、tmux では claude --resume で再開する
//                                    (出力に "resumed":true。プロンプトは渡さない)。--fresh で常に新規。T3 は session id で再開できないので新規
//                                    launch-spec の dir / session_name / model / prompt で spawn する。出力は spawn の JSON に "id" を足したもの
//   claude-task id-of-thread <thread_id>
//                                    その t3_thread_id を持つ未完了タスクの ID を出力 (無ければ終了コード 1)
//   claude-task locate <id>          移動先の候補を JSON 配列で出力 (生きている session 側が先、同条件なら CLAUDE_TASK_BACKENDS の順。無ければ [])
//                                    [{"backend":"tmux","target"} | {"backend":"t3","thread_id","link","web_link"}]
//   claude-task focus <T-n | session_id> | --tmux <target>
//                                    移動する。<T-n> は locate の先頭、<session_id> は registry の session (タスク外でよい) の移動先へ。
//                                    --tmux は target ("<session>:<@window>.<%pane>") を直接指定する (起動直後でまだ session が紐付いていないとき用)。
//                                    tmux: select-window / select-pane を行い、client_activity が最大の client をその session に switch-client して
//                                    {"backend":"tmux","target","client_tty","client_pid"} を出す (端末アプリの前面化は呼び出し側)。
//                                    window / pane が無い・client が無いときは失敗。
//                                    t3: 何も操作せず {"backend":"t3","thread_id","link","web_link"} を出す (開くのは呼び出し側)。
//                                    移動先が無ければ理由を出して終了コード 1
//   claude-task session-name <title> 作業名から session 名を生成。空や長すぎる名前には UTC のミリ秒付き日時を使う。
//   claude-task worktree-name <id> [slug]  内容に沿った worktree 名を返す。名前の重複時は UTC のミリ秒付き日時を足す。
//                                    (work 以外と git 外の dir では worktree 指示なし)。/hadou <n> (内部で /delegate task:) はこれをそのまま使う
//   claude-task armed <id> [<job_id>]
//                                    schedule の CronCreate 登録の記録と点検。引数なしで登録の経過日数と再登録の要否を出し、
//                                    <job_id> を渡すと「いま登録した」と記録する (別 session の記録は未登録扱い)
//   claude-task prs [--close] [<id>]
//                                    未完了タスクの PR の状態を gh で取得して JSON で出す (チーム運用に依存しない事実だけ):
//                                    タスクごとに {id, title, session_name, live, all_merged, prs: [{ref, url, state, merged, draft, ci (pass|fail|pending|none),
//                                    last_comments (直近 2 件の issue comment: author / at / body 先頭 1500 字)}]}。
//                                    チーム固有のテスト報告・テスト結果など運用依存の判断は載せず、last_comments を読んだ側が判断する。
//                                    --close は、PR がすべて merge 済みのタスクを done にして branch / worktree を片付ける (未 merge の close は報告のみ)
//   claude-task brief <id>           担当 session に注入する 1 行 (種別ごとの完了手順と親 epic)。SessionStart hook が使う
//   claude-task id-of-session <session_id>
//                                    session に紐付くタスク ID を出力 (無ければ空)
//   claude-task line <id|session_id> 1 タスクを 1 行で表示 (ls --board と同じ状態判定)。session_id に紐付くタスクが無ければ終了コード 1
//   claude-task statusline           statusLine 用。stdin の JSON の session_id から担当タスクを 1 行で出す (タスク外は session 名)


// Node 版の方針: bash + jq 版 (bin/claude-task) と同じ入出力・ファイル形式・ロックを保ったまま、外部コマンドの起動を
// git / gh / tmux / t3 / ps など本当に要るものだけに減らす (bash 版は jq を 1 回の ls で 100 回以上起動していた)。
// jq の意味論 (ソート順・// ・文字列のコードポイント単位の扱い・数値の出力) はここで再現する。

import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { spawnSync, execFile } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const SCRIPT = fileURLToPath(import.meta.url);
const BIN_DIR = path.dirname(SCRIPT);
const env = process.env;
const HOME = env.HOME || os.homedir();

const CLAUDE_DIR = env.CLAUDE_CONFIG_DIR || `${HOME}/.claude`;
// 個人ローカルの設定 (git 管理外。org 固有の値を置く: workRunner と、dotfiles-privacy の確認が使う privacyTermsDeny)。テンプレートは dotfiles の claude/local.json
const LOCAL_CONFIG = env.CLAUDE_LOCAL_CONFIG || `${CLAUDE_DIR}/local.json`;
const TASKS_DIR = `${CLAUDE_DIR}/plans/.tasks`;
const SESSIONS_DIR = `${CLAUDE_DIR}/sessions`;
const LOCAL_MD = `${CLAUDE_DIR}/CLAUDE.local.md`;
const SEQ_FILE = `${TASKS_DIR}/.seq`;
const LOCK_DIR = `${TASKS_DIR}/.lock`;
// 閉じたタスクの最小限の記録。一覧 (T-*.json) には入らない。by-session/<session_id> は ID への索引
const CLOSED_DIR = `${TASKS_DIR}/closed`;
const CLOSED_KEEP_DAYS = 7;

const TYPES = 'analysis work request epic schedule';
const STATUSES = 'inbox queued running waiting done dropped';
// 分析の result をそのまま通す長さの上限 (字)。超える結論は plan / issue に置かせる
const RESULT_INLINE_MAX = 100;
// CronCreate の再登録 (= session の再起動) を促す経過日数
const ARMED_RENEW_DAYS = 5;
const T3_NO_PROJECT_MSG = 'No T3 Code project matches';

// bash の文字数 (${#var}) と [^A-Za-z0-9] の置換はロケール依存 (UTF-8 なら文字単位、C ならバイト単位)
const LOCALE = env.LC_ALL || env.LC_CTYPE || env.LANG || '';
const UTF8 = /utf-?8/i.test(LOCALE);

// jq (Oniguruma) の \s / [[:space:]] は Unicode の White_Space (JS の \s とは U+0085 / U+FEFF が違う)
const WS = '\\t\\n\\v\\f\\r \\u0085\\u00a0\\u1680\\u2000-\\u200a\\u2028\\u2029\\u202f\\u205f\\u3000';

// ---------------------------------------------------------------------------
// 入出力・終了
// ---------------------------------------------------------------------------
function sleepMs(ms) { Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms); }

// stdout / stderr は同期で書く (macOS のパイプは process.stdout が非同期で、exit で欠けるため)
function writeFd(fd, s) {
  const b = Buffer.from(s);
  let off = 0;
  while (off < b.length) {
    try {
      off += fs.writeSync(fd, b, off);
    } catch (e) {
      if (e.code === 'EAGAIN') { sleepMs(1); continue; }
      if (e.code === 'EPIPE') process.exit(141);
      throw e;
    }
  }
}
const STDOUT = { fd: 1 };
const STDERR = { fd: 2 };
const say = (o, s) => writeFd(o.fd, s + '\n');
const out = s => writeFd(1, s + '\n');
const err = s => writeFd(2, s + '\n');
function die(msg) { err(`claude-task: ${msg}`); process.exit(1); }

// jq がエラーで止まる入力 (空の title など) は bash 版と同じメッセージ・終了コードで止める
class JqError extends Error {
  constructor(msg, code = 5) { super(msg); this.code = code; }
}
function jqFail(e) {
  if (e instanceof JqError) { err(e.message); process.exit(e.code); }
  throw e;
}

function run(cmd, args, opts = {}) {
  const r = spawnSync(cmd, args, { encoding: 'utf8', maxBuffer: 1 << 28, ...opts });
  return { code: r.error ? 127 : (r.status ?? 1), stdout: r.stdout ?? '', stderr: r.stderr ?? '', error: r.error };
}
function runAsync(cmd, args, opts = {}) {
  return new Promise(resolve => {
    execFile(cmd, args, { encoding: 'utf8', maxBuffer: 1 << 28, ...opts }, (e, stdout, stderr) => {
      resolve({ code: e ? (typeof e.code === 'number' ? e.code : 127) : 0, stdout: stdout ?? '', stderr: stderr ?? '' });
    });
  });
}
// $(...) と同じく末尾の改行を落とす
const chomp = s => s.replace(/\n+$/, '');

function isFile(f) { try { return fs.statSync(f).isFile(); } catch { return false; } }
function isDir(f) { try { return fs.statSync(f).isDirectory(); } catch { return false; } }
function isExec(f) { try { fs.accessSync(f, fs.constants.X_OK); return fs.statSync(f).isFile(); } catch { return false; } }
// bash の glob と同じく、ドットファイルを除いてバイト順に並べる
function listDir(d) {
  try { return fs.readdirSync(d).filter(n => !n.startsWith('.')).sort(cmpBytes); } catch { return []; }
}
function cmpBytes(a, b) { return Buffer.compare(Buffer.from(a), Buffer.from(b)); }
// command -v 相当 (パスなら実行可能か、名前なら PATH から探す)
function commandV(name) {
  if (!name) return '';
  if (name.includes('/')) return isExec(name) ? name : '';
  for (const d of (env.PATH || '').split(':')) {
    const p = `${d || '.'}/${name}`;
    if (isExec(p)) return p;
  }
  return '';
}

// ---------------------------------------------------------------------------
// jq の意味論
// ---------------------------------------------------------------------------
const isNull = v => v === null || v === undefined;
// jq の `a // b` (null と false を代替する)
const alt = (a, b) => (a === null || a === undefined || a === false) ? b : a;
const cps = s => Array.from(s);
const cpLen = s => cps(s).length;
const cpSlice = (s, a, b) => cps(s).slice(a, b).join('');
const bashLen = s => UTF8 ? cpLen(s) : Buffer.byteLength(s);
// jq の split: 空文字は []
const jqSplit = (s, sep) => s === '' ? [] : s.split(sep);

// jq の文字列比較はコードポイント順 (UTF-16 のコードユニット順とはサロゲートで食い違う)
function cmpStr(a, b) {
  if (a === b) return 0;
  const n = Math.min(a.length, b.length);
  for (let i = 0; i < n; i++) {
    const x = a.charCodeAt(i), y = b.charCodeAt(i);
    if (x !== y) {
      const xs = x >= 0xd800 && x <= 0xdfff, ys = y >= 0xd800 && y <= 0xdfff;
      if (xs === ys) return x - y;
      return xs ? 1 : -1;
    }
  }
  return a.length - b.length;
}
function typeRank(v) {
  if (isNull(v)) return 0;
  if (v === false) return 1;
  if (v === true) return 2;
  if (typeof v === 'number') return 3;
  if (typeof v === 'string') return 4;
  if (Array.isArray(v)) return 5;
  return 6;
}
// jq の全順序: null < false < true < 数値 < 文字列 < 配列 < オブジェクト
function cmp(a, b) {
  const ra = typeRank(a), rb = typeRank(b);
  if (ra !== rb) return ra - rb;
  switch (ra) {
    case 3: return a < b ? -1 : a > b ? 1 : 0;
    case 4: return cmpStr(a, b);
    case 5: {
      const n = Math.min(a.length, b.length);
      for (let i = 0; i < n; i++) { const c = cmp(a[i], b[i]); if (c) return c; }
      return a.length - b.length;
    }
    case 6: {
      const ka = Object.keys(a).sort(cmpStr), kb = Object.keys(b).sort(cmpStr);
      const c = cmp(ka, kb);
      if (c) return c;
      for (const k of ka) { const d = cmp(a[k], b[k]); if (d) return d; }
      return 0;
    }
  }
  return 0;
}
const jqEq = (a, b) => cmp(a, b) === 0;
// 安定ソート (jq の sort_by)
function sortBy(arr, f) {
  return arr.map((v, i) => [f(v), i, v]).sort((x, y) => cmp(x[0], y[0]) || x[1] - y[1]).map(x => x[2]);
}
// jq の group_by (キー順にグループを並べる)
function groupBy(arr, f) {
  const groups = [];
  let lastKey;
  for (const v of sortBy(arr, f)) {
    const k = f(v);
    if (groups.length && jqEq(lastKey, k)) groups[groups.length - 1].push(v);
    else { groups.push([v]); lastKey = k; }
  }
  return groups;
}
function unique(arr) {
  const r = [];
  for (const v of sortBy(arr, x => x)) if (!r.length || !jqEq(r[r.length - 1], v)) r.push(v);
  return r;
}
function maxOf(arr) { let m = null; for (const v of arr) if (cmp(v, m) >= 0) m = v; return m; }
function minOf(arr) { if (!arr.length) return null; let m = arr[0]; for (const v of arr) if (cmp(v, m) < 0) m = v; return m; }
// 降順の安定ソート (同じキーは元の順を保つ)
function sdesc(arr, f) {
  return arr.map((v, i) => [f(v), i, v]).sort((x, y) => cmp(y[0], x[0]) || x[1] - y[1]).map(x => x[2]);
}

// jq の JSON 出力 (pretty は 2 スペース、DEL は \u007f)
function encStr(s) { return JSON.stringify(s).replace(/\u007f/g, '\\u007f'); }
function numStr(n) {
  if (Number.isNaN(n)) return 'null';
  if (!Number.isFinite(n)) return n > 0 ? '1.7976931348623157e+308' : '-1.7976931348623157e+308';
  return String(n);
}
function toJSON(v, pretty = true, lvl = 0) {
  if (isNull(v)) return 'null';
  if (typeof v === 'string') return encStr(v);
  if (typeof v === 'number') return numStr(v);
  if (typeof v === 'boolean') return String(v);
  const ind = '  '.repeat(lvl + 1), end = '  '.repeat(lvl);
  if (Array.isArray(v)) {
    if (!v.length) return '[]';
    if (!pretty) return '[' + v.map(x => toJSON(x, false)).join(',') + ']';
    return '[\n' + v.map(x => ind + toJSON(x, true, lvl + 1)).join(',\n') + '\n' + end + ']';
  }
  const ks = Object.keys(v).filter(k => v[k] !== undefined);
  if (!ks.length) return '{}';
  if (!pretty) return '{' + ks.map(k => encStr(k) + ':' + toJSON(v[k], false)).join(',') + '}';
  return '{\n' + ks.map(k => ind + encStr(k) + ': ' + toJSON(v[k], true, lvl + 1)).join(',\n') + '\n' + end + '}';
}
// 文字列補間 "\(x)" / tostring
function ts(v) {
  if (isNull(v)) return 'null';
  if (typeof v === 'string') return v;
  return toJSON(v, false);
}
// jq -r の出力 (文字列はそのまま、それ以外は JSON)
function jqRaw(v) { return typeof v === 'string' ? v : toJSON(v, true); }
// jq の文字列 + (null は単位元)
const s0 = v => isNull(v) ? '' : ts(v);
// @uri (英数字と -_.~ 以外を %XX)
function uri(s) {
  return Array.from(Buffer.from(s)).map(b => {
    const c = String.fromCharCode(b);
    return /[A-Za-z0-9\-_.~]/.test(c) ? c : '%' + b.toString(16).toUpperCase().padStart(2, '0');
  }).join('');
}

// ---------------------------------------------------------------------------
// 日付・時刻
// ---------------------------------------------------------------------------
const p2 = n => String(n).padStart(2, '0');
function ymd(d) { return `${String(d.getFullYear()).padStart(4, '0')}-${p2(d.getMonth() + 1)}-${p2(d.getDate())}`; }
function now() {
  const d = new Date();
  const off = -d.getTimezoneOffset(), a = Math.abs(off);
  return `${ymd(d)}T${p2(d.getHours())}:${p2(d.getMinutes())}:${p2(d.getSeconds())}${off >= 0 ? '+' : '-'}${p2(Math.floor(a / 60))}${p2(a % 60)}`;
}
// 日付ゲートの判定に使う今日 (YYYY-MM-DD)。テスト用に CLAUDE_TASK_TODAY で差し替えられる
function today() { return env.CLAUDE_TASK_TODAY || ymd(new Date()); }
const epochNow = () => Math.floor(Date.now() / 1000);
function nameTimestamp() {
  const d = new Date();
  return `${d.getUTCFullYear()}${p2(d.getUTCMonth() + 1)}${p2(d.getUTCDate())}t${p2(d.getUTCHours())}${p2(d.getUTCMinutes())}${p2(d.getUTCSeconds())}${String(d.getUTCMilliseconds()).padStart(3, '0')}z`;
}

// YYYY-MM-DD の実在する日付か (02-30 のような丸められる日付は拒否する)
function checkDate(key, val) {
  if (val === '') return;
  if (!/^[0-9]{4}-[0-9]{2}-[0-9]{2}$/.test(val)) die(`${key} は YYYY-MM-DD で指定します: ${val}`);
  const [y, m, d] = val.split('-').map(Number);
  const dim = new Date(Date.UTC(2000, m, 0)).getUTCDate();
  const leap = (y % 4 === 0 && y % 100 !== 0) || y % 400 === 0;
  const max = m === 2 ? (leap ? 29 : 28) : dim;
  if (m < 1 || m > 12 || d < 1 || d > max) die(`${key} が実在する日付ではありません: ${val}`);
}

// ---------------------------------------------------------------------------
// 書き込みロック (mkdir はアトミック。bash 版と相互排他する)。古いロック (60秒超) は残骸とみなして奪う
// ---------------------------------------------------------------------------
// 終了時の後始末は外し忘れの保険。自分が持っているロックだけを外す (返した後に他のプロセスが取ったロックは消さない)
let lockHeld = false;
process.on('exit', () => { if (lockHeld) unlock(); });
function lock() {
  let i = 0;
  for (;;) {
    try { fs.mkdirSync(LOCK_DIR); break; } catch { /* 取得失敗 */ }
    let stale = false;
    try { stale = Date.now() - fs.statSync(LOCK_DIR).mtimeMs > 60000; } catch { /* 消えた */ }
    if (stale) {
      try { fs.rmdirSync(LOCK_DIR); } catch { /* 他が消した */ }
      continue;
    }
    i++;
    if (i > 100) die(`ロックを取得できません: ${LOCK_DIR}`);
    sleepMs(100);
  }
  lockHeld = true;
}
function unlock() {
  if (!lockHeld) return;
  lockHeld = false;
  try { fs.rmdirSync(LOCK_DIR); } catch { /* 無い */ }
}

// ---------------------------------------------------------------------------
// タスクファイル
// ---------------------------------------------------------------------------
const taskFile = id => `${TASKS_DIR}/${id}.json`;
const closedFile = id => `${CLOSED_DIR}/${id}.json`;
const readJson = f => JSON.parse(fs.readFileSync(f, 'utf8'));
function writeJson(f, v) { fs.writeFileSync(f, toJSON(v) + '\n'); }
// 一時ファイルに書いてから rename (読み手が途中の内容を見ない)
function writeJsonAtomic(f, v) {
  const tmp = `${f}.tmp.${process.pid}`;
  fs.writeFileSync(tmp, toJSON(v) + '\n');
  fs.renameSync(tmp, f);
}

function requireTask(id) {
  if (!/^T-[0-9]+$/.test(id)) die(`不正なタスク ID: ${id}`);
  if (!isFile(taskFile(id))) die(`タスクが存在しません: ${id}`);
}

// 変更を適用して updated を付け、アトミックに書き戻す (呼び出し側でロック済みであること)
function updateTask(id, fn) {
  const f = taskFile(id);
  const t = readJson(f);
  const at = now();
  fn(t, at);
  t.updated = at;
  writeJsonAtomic(f, t);
}
function pushLog(t, at, msg) { t.log = [...(Array.isArray(t.log) ? t.log : []), { at, msg }]; }

function callerTag() {
  return env.CLAUDE_CODE_SESSION_ID ? ` (from session ${cpSlice(env.CLAUDE_CODE_SESSION_ID, 0, 8)})` : '';
}

// title は /bankai の報告でタスクを呼ぶ名前。日本語 10-30 字の目安を外れたら警告だけ出す
// (adopt の仮タイトルは session 名になるため拒否はしない)
function warnTitle(t) {
  const n = cpLen(t);
  if (n < 10 || n > 30) err(`claude-task: warning: title は 10-30 字が目安です (${n} 字): ${t}`);
}

function csvToArr(s) {
  const re = new RegExp(`^[${WS}]+|[${WS}]+$`, 'g');
  return jqSplit(s, ',').map(x => x.replace(re, '')).filter(x => x !== '');
}
// bash の for b in $(...) と同じく空白で分割する (検証用)
const words = arr => arr.flatMap(x => x.split(/[ \t\n]+/)).filter(x => x !== '');

// kids_done は epic が持つ「閉じた子の数」(子は閉じると消えるため、進捗の分子として保存する)。
// 種別追加前のタスクは type / parent / result / waiting_on を、日付ゲート追加前のタスクは start_on / hold_until を持たないため、
// 読むときに既定値で補う (ファイルは書き換えない)
function norm(t) {
  return {
    ...t,
    type: alt(t.type, 'work'), parent: alt(t.parent, ''), result: alt(t.result, ''), waiting_on: alt(t.waiting_on, ''),
    start_on: alt(t.start_on, ''), hold_until: alt(t.hold_until, ''), cron: alt(t.cron, ''), armed: alt(t.armed, {}),
    kids_done: alt(t.kids_done, 0), t3_thread_id: alt(t.t3_thread_id, ''),
  };
}
const readTask = id => norm(readJson(taskFile(id)));
// bash 版の task_field (jq -r の値を $(...) で受けたもの)
const field = (t, k) => chomp(jqRaw(t[k]));
function taskField(id, k) {
  let t;
  try { t = readTask(id); } catch {
    throw new JqError(`jq: error: Could not open file ${taskFile(id)}: No such file or directory`, 2);
  }
  return field(t, k);
}

function checkType(t) {
  if (!TYPES.split(' ').includes(t)) die(`type は ${TYPES} のいずれか (analysis 分析 / work 作業 / request 依頼 / epic / schedule スケジュール)`);
}

// parent は epic に限り、epic 自身は parent を持てない (1 段のみ)
function checkParent(id, type, parent) {
  if (!parent) return;
  requireTask(parent);
  if (parent === id) die('自分自身を parent にはできません');
  const pt = taskField(parent, 'type');
  if (pt !== 'epic') die(`parent は epic のみ: ${parent} は ${pt}`);
  if (type === 'epic') die('epic は parent を持てません (epic は 1 段のみ)');
  if (type === 'schedule') die('schedule は parent を持てません (常設のため epic の完了には含めない)');
}

// cron 式は 5 フィールド (M H DoM Mon DoW)。構文の厳密な検証は CronCreate に任せ、形だけ確認する
function checkCron(c) {
  if (!c) return;
  if (!new RegExp(`^[^${WS}]+([${WS}]+[^${WS}]+){4}$`).test(c)) die(`cron は 5 フィールド (M H DoM Mon DoW) で指定します: ${c}`);
}

// ---------------------------------------------------------------------------
// 表示時の導出に使う入力
// ---------------------------------------------------------------------------
function loadTasks() {
  let names;
  try { names = fs.readdirSync(TASKS_DIR); } catch { return []; }
  return names.filter(n => /^T-.*\.json$/.test(n)).sort(cmpBytes).map(n => readJson(`${TASKS_DIR}/${n}`));
}

// 閉じたタスクの session 索引 {<session_id>: {id, title, parent, status, priority}} (priority は記録に無い古いものは 0)
function closedSessions() {
  const m = new Map();
  const d = `${CLOSED_DIR}/by-session`;
  for (const sid of listDir(d)) {
    if (!isFile(`${d}/${sid}`)) continue;
    const id = chomp(fs.readFileSync(`${d}/${sid}`, 'utf8'));
    if (!isFile(closedFile(id))) continue;
    try {
      const c = readJson(closedFile(id));
      m.set(sid, { id: c.id ?? null, title: c.title ?? null, parent: c.parent ?? null, status: c.status ?? null, priority: alt(c.priority, 0) });
    } catch { /* 壊れた記録は飛ばす */ }
  }
  return m;
}

// registry の session 一覧。alive は pid が生きているか (kill -0。registry に残った死んだ session を見分ける)
function liveSessions() {
  const files = listDir(SESSIONS_DIR).filter(n => n.endsWith('.json'));
  let raw;
  try { raw = files.map(n => readJson(`${SESSIONS_DIR}/${n}`)); } catch { return []; }
  const out = [];
  for (const s of raw) {
    if (s === null || typeof s !== 'object' || Array.isArray(s)) return [];
    if (isNull(s.sessionId)) continue;
    out.push({
      sessionId: s.sessionId, name: alt(s.name, ''), cwd: alt(s.cwd, ''), status: alt(s.status, '?'), pid: s.pid ?? null,
      tmux: alt(s.tmux, ''), entrypoint: alt(s.entrypoint, ''),
    });
  }
  // pid 0 / null は kill -0 がプロセスグループに効いてしまうので数値で正のものだけ調べる
  for (const s of out) {
    let alive = false;
    if (typeof s.pid === 'number' && s.pid > 0) {
      try { process.kill(s.pid, 0); alive = true; } catch { alive = false; }
    }
    s.alive = alive;
  }
  return out;
}

// CLAUDE.local.md の Plan Group mapping ("- <pattern>: <group>") を [{pattern, group}] に
function groupMap() {
  let text;
  try { text = fs.readFileSync(LOCAL_MD, 'utf8'); } catch { return []; }
  const re = new RegExp(`^- ([^:${WS}][^:]*): ([A-Za-z0-9_-]+)$`);
  const r = [];
  for (const line of text.split('\n')) {
    const m = re.exec(line);
    if (m) r.push({ pattern: m[1], group: m[2] });
  }
  return r;
}

// 保存時はホームを ~ に畳む (フルパスにユーザー名を残さない。表示・比較も ~ 形式で揃う)
function foldHome(p) {
  if (p === HOME) return '~';
  if (p.startsWith(HOME + '/')) return '~' + p.slice(HOME.length);
  return p;
}
function expandDir(p) {
  if (p === '~') return HOME;
  if (p.startsWith('~/')) return `${HOME}/${p.slice(2)}`;
  return p;
}
function shellBasename(p) {
  if (p === '') return '';
  const t = p.replace(/\/+$/, '');
  if (t === '') return '/';
  return t.slice(t.lastIndexOf('/') + 1);
}

// dir → 本体 repo のルート (git 外なら空)。worktree の中でも本体側を返すよう、git-common-dir が "<repo>/.git" ならその親を使う。
// submodule は git-common-dir が "<super>/.git/modules/<name>" になるため toplevel に落とす。
// 同じ dir の呼び出しは 1 回の実行内でまとめる
const repoRootMemo = new Map();
function repoRootOfDir(dir) {
  const d = expandDir(dir);
  if (!repoRootMemo.has(d)) repoRootMemo.set(d, repoRootCompute(d));
  return repoRootMemo.get(d);
}
async function repoRootCompute(d) {
  const r = await runAsync('git', ['-C', d, 'rev-parse', '--path-format=absolute', '--git-common-dir']);
  if (r.code !== 0) return '';
  const common = chomp(r.stdout);
  if (common.endsWith('/.git')) return path.dirname(common);
  // submodule: 本体側のチェックアウト位置は common dir の core.worktree (common dir からの相対) にある。
  // submodule 内の worktree で toplevel を使うと worktree 自身を返してしまうため、こちらを優先する
  const c = await runAsync('git', [`--git-dir=${common}`, 'config', 'core.worktree']);
  const wt = c.code === 0 ? chomp(c.stdout) : '';
  if (wt) {
    const p = path.resolve(common, wt);
    if (isDir(p)) { try { return fs.realpathSync(p); } catch { /* 下へ */ } }
  }
  const t = await runAsync('git', ['-C', d, 'rev-parse', '--show-toplevel']);
  if (t.stderr) writeFd(2, t.stderr);
  return chomp(t.stdout);
}
async function repoOfDir(dir) {
  const root = await repoRootOfDir(dir);
  return shellBasename(root || expandDir(dir));
}

// タスクと live session の全 dir について {dir: repo} を作る (git は並行に呼ぶ)
async function repoMap(tasks, live) {
  const dirs = unique([...tasks.map(t => t.dir ?? null), ...live.map(l => l.cwd)]).map(jqRaw).filter(d => d !== '');
  const repos = await Promise.all(dirs.map(repoOfDir));
  return new Map(dirs.map((d, i) => [d, repos[i]]));
}

// T3 Code の environment id (1 行の UUID)。無ければ空
function t3EnvId() {
  const f = `${env.T3CODE_HOME || `${HOME}/.t3`}/userdata/environment-id`;
  if (!isFile(f)) return '';
  return fs.readFileSync(f, 'utf8').split('\n')[0].replace(/[\t\n\v\f\r ]/g, '');
}

// pid → T3CODE_THREAD_ID の対応 (Map "<pid>" → thread id)。
// T3 Code の session のプロセス環境変数を ps eww で読む (同一ユーザーの pid のみ。ps は pid をまとめて 1 回だけ呼ぶ)
function t3Threads(pids) {
  const m = new Map();
  if (!pids.length) return m;
  const r = run('ps', ['eww', '-p', pids.join(',')]);
  for (const line of r.stdout.split('\n')) {
    const x = /^ *([0-9]+) .*T3CODE_THREAD_ID=([^ ]*)/.exec(line);
    if (x) m.set(x[1], x[2]);
  }
  return m;
}

// CLAUDE_TASK_BACKENDS (カンマ区切り) の順。未設定時は T3 の session 内なら t3,tmux、そうでなければ tmux,t3。
// bash 版と同じく、不正な backend の手前までは並びとして返し、理由を error に入れる
function backendOrder() {
  let raw;
  if (env.CLAUDE_TASK_BACKENDS) raw = env.CLAUDE_TASK_BACKENDS;
  else if (env.T3CODE_THREAD_ID) raw = 't3,tmux';
  else raw = 'tmux,t3';
  const list = [];
  for (let b of raw.split(',')) {
    b = b.replace(/^[ \t\n]+|[ \t\n]+$/g, '');
    if (!b) continue;
    if (b !== 'tmux' && b !== 't3') return { list, error: `不明な backend: ${b} (CLAUDE_TASK_BACKENDS は tmux / t3 のカンマ区切り)` };
    list.push(b);
  }
  if (!list.length) return { list, error: `CLAUDE_TASK_BACKENDS に backend がありません: ${raw}` };
  return { list, error: '' };
}

// ---------------------------------------------------------------------------
// 移動先 (locator) の導出。タスクは locate / ls --json (locator)、タスク外の session は ls --json / focus が同じ定義を使う。
//   t3Links:  thread id と environment id からアプリ内リンクと web リンクを作る (environment id が無ければ空文字)
//   liveThread: 生きている T3 Code の session のプロセスから引いた thread id (T3CODE_THREAD_ID。引けなければ '')。threads は pid → thread id
//   locators: タスクの移動先候補。生きている session 側が先、同条件なら order (backend の順)。tmux は紐付いた session が生きているときだけ。
//             紐付いた session が生きた T3 Code の session なら、記録済みの t3_thread_id が空でも食い違っていても liveThread を優先する
//   sessionLocator: タスクに紐付かない session の移動先 (1 つ、無ければ null)。
//             T3 Code の session は registry の tmux があっても thread を優先する (T3 は tmux の外の pane ではないため)
// ---------------------------------------------------------------------------
function t3Links(tid, e) {
  if (tid === '' || e === '') return { link: '', web_link: '' };
  return { link: `t3-thread://v2/${e}/${tid}`, web_link: `https://app.t3.codes/threads/${e}/${uri(tid)}` };
}
function liveThread(s, threads) {
  if (!s || !alt(s.alive, false) || alt(s.entrypoint, '') !== 't3-code') return '';
  return alt(threads.get(ts(s.pid)), '');
}
function locators(s, tid, e, order, live = '') {
  const rank = b => { const i = order.indexOf(b); return i < 0 ? 99 : i; };
  const alive = alt(s?.alive, false);
  const c = [];
  if (alive && alt(s?.tmux, '') !== '') c.push({ backend: 'tmux', target: s.tmux, alive: true, rank: rank('tmux') });
  const t3tid = live !== '' ? live : tid;
  if (t3tid !== '') {
    c.push({ backend: 't3', thread_id: t3tid, ...t3Links(t3tid, e), alive: !!(alive && alt(s?.entrypoint, '') === 't3-code'), rank: rank('t3') });
  }
  return sortBy(c, x => [x.alive ? 0 : 1, x.rank]).map(({ alive: _a, rank: _r, ...rest }) => rest);
}
function sessionLocator(s, threads, e) {
  if (!alt(s.alive, false)) return null;
  const tid = liveThread(s, threads);
  if (tid !== '') return { backend: 't3', thread_id: tid, ...t3Links(tid, e) };
  if (alt(s.tmux, '') !== '') return { backend: 'tmux', target: s.tmux };
  return null;
}

// ---------------------------------------------------------------------------
// 状態の導出 (enriched)。全タスクに live / blocked / repo / group 等を付けた配列と、タスク外 session を返す
// ---------------------------------------------------------------------------
function expandHomeStr(d) { return d.startsWith('~/') ? HOME + d.slice(1) : d === '~' ? HOME : d; }
function groupOf(dir, gmap) {
  const d = expandHomeStr(dir);
  const ms = gmap.filter(m => d.endsWith('/' + m.pattern) || d.includes('/' + m.pattern + '/'));
  if (!ms.length) return '';
  return alt(sortBy(ms, m => cpLen(m.pattern)).at(-1).group, '');
}
// 日付の短い表示 (今年なら M/D、別の年なら YYYY/M/D)
function dshort(d, td) {
  const lt0 = s => s.startsWith('0') ? s.slice(1) : s;
  return (cpSlice(d, 0, 4) === cpSlice(td, 0, 4) ? '' : cpSlice(d, 0, 4) + '/') + lt0(cpSlice(d, 5, 7)) + '/' + lt0(cpSlice(d, 8, 10));
}
// 日付ゲート (保存した start_on / hold_until と今日から導出)。ISO 形式なので文字列比較でよい
//   start: 開始日前 (完全停止)  hold: 保留期限前 (催促しない)  due: 保留期限到来 (要判断。hold_until を外すか done するまで残る)
function gateOf(t, td) {
  if (t.status === 'done' || t.status === 'dropped' || t.type === 'schedule') return '';
  if (t.start_on !== '' && cmp(t.start_on, td) > 0) return 'start';
  if (t.hold_until !== '' && cmp(t.hold_until, td) > 0) return 'hold';
  if (t.hold_until !== '') return 'due';
  return '';
}
function gateNoteOf(t, td) {
  const g = gateOf(t, td);
  if (g === 'start') return dshort(t.start_on, td) + ' から';
  if (g === 'hold') return dshort(t.hold_until, td) + ' まで保留';
  if (g === 'due') return dshort(t.hold_until, td) + ' 期限';
  return '';
}

// repos: 'all' (全 dir の repo 名を求める) / dir 文字列 (その dir だけ。line / statusline 用) / 'none' (repo を使わない表示用)。
// git をタスク・session の dir ごとに呼ぶのが一番重いため、要らない表示では省く
async function enriched({ repos = 'all' } = {}) {
  const raw = loadTasks();
  const cmap = closedSessions();
  const live = liveSessions();
  const gmap = groupMap();
  // backend の順が不正でも一覧は出す (locator の並びが既定になるだけ)
  const bo = backendOrder();
  const order = bo.error ? ['tmux', 't3'] : bo.list;
  // タスク外 session の T3 thread は環境変数からしか引けない。ps を呼ぶので ls --json / --board のときだけ求める (ENRICH_THREADS)
  const threads = env.ENRICH_THREADS
    ? t3Threads(live.filter(s => s.alive && s.entrypoint === 't3-code').map(s => ts(s.pid)))
    : new Map();
  let rmap;
  if (repos === 'none') rmap = new Map();
  else if (repos !== 'all' && repos) rmap = new Map([[repos, await repoOfDir(repos)]]);
  else rmap = await repoMap(raw, live);
  const t3env = t3EnvId();
  const self = env.CLAUDE_CODE_SESSION_ID || '';
  const td = today();
  const nowe = epochNow();

  const tasks = raw.map(norm);
  const st = new Map(tasks.map(t => [t.id, t.status]));
  const linked = tasks.filter(t => t.session_id !== '').map(t => t.session_id ?? null);
  const all = tasks.map(t => {
    const s = live.find(l => jqEq(l.sessionId, t.session_id ?? null)) ?? null;
    const kids = tasks.filter(x => jqEq(x.parent, t.id)).map(x => x.id);
    const done = x => x === 'done' || x === 'dropped';
    const a = t.armed;
    return {
      ...t,
      live: t.session_id === '' ? '' : s ? s.status : 'exited',
      // session 名は registry の現在値を優先する (SessionStart の link 時点では registry に name が未登録のことがある)
      session_name: alt(s?.name, '') !== '' ? s.name : (t.session_name ?? null),
      // 閉じたタスクは消えるので、存在しない待ち先は完了済みとして扱う
      blocking: (t.blocked_by ?? []).filter(b => !done(alt(st.get(b), 'done'))),
      // epic の子 (保存せず parent から導出)。kids_open は未完了の子
      kids,
      kids_open: kids.filter(k => !done(st.get(k))),
      repo: t.dir === '' ? '' : alt(rmap.get(t.dir), ''),
      group: t.dir === '' ? '' : groupOf(t.dir, gmap),
      // schedule の CronCreate 登録からの経過日数 (7 日で失効。登録した session が今の session のときだけ)
      armed_days: (t.type === 'schedule' && alt(a?.session, '') !== '' && jqEq(a.session, t.session_id) && !isNull(a.epoch) && a.epoch !== false)
        ? Math.floor((nowe - a.epoch) / 86400) : null,
      t3_link: t.t3_thread_id !== '' && t3env !== '' ? `t3-thread://v2/${t3env}/${t.t3_thread_id}` : '',
      // 移動先 (locate の先頭と同じ。移動できなければ null)。session_alive / session_cwd は GUI の表示用
      locator: locators(s, t.t3_thread_id, t3env, order, liveThread(s, threads))[0] ?? null,
      session_alive: alt(s?.alive, false),
      session_cwd: alt(s?.cwd, ''),
      gate: gateOf(t, td),
      gate_note: gateNoteOf(t, td),
    };
  });
  const isLinked = i => linked.some(x => jqEq(x, i));
  const cid = i => alt(alt(cmap.get(i), {}).id, '');
  return {
    today: td,
    tasks: all,
    // タスク外 = 未完了タスクにも閉じたタスクにも紐付かない live session。閉じたタスクの session は finished に分ける
    untracked: live.filter(s => !isLinked(s.sessionId) && cid(s.sessionId) === '' && s.sessionId !== self)
      .map(s => ({ ...s, repo: alt(rmap.get(s.cwd), ''), group: groupOf(s.cwd, gmap), locator: sessionLocator(s, threads, t3env) })),
    finished: live.filter(s => !isLinked(s.sessionId) && cid(s.sessionId) !== '' && s.sessionId !== self)
      .map(s => {
        const c = cmap.get(s.sessionId);
        return {
          ...s, task: c.id, task_title: c.title, parent: c.parent, priority: c.priority, closed_status: c.status,
          repo: alt(rmap.get(s.cwd), ''), group: groupOf(s.cwd, gmap), locator: sessionLocator(s, threads, t3env),
        };
      }),
  };
}

// ---------------------------------------------------------------------------
// 表示用の共通定義 (board / slack / line / tree / ls)
// ---------------------------------------------------------------------------
function plabel(p) { return { 1: '1 復旧', 2: '2 優先', 3: '3 目標', 4: '4 その他' }[ts(p)] ?? ('P' + ts(p)); }
function tlabel(t) {
  if (typeof t !== 'string') return t;
  return alt({ analysis: '🔍 分析', work: '🔧 作業', request: '📨 依頼', epic: '📦 epic', schedule: '⏰ スケジュール' }[t], t);
}
function typeLabel(t) {
  return { analysis: '分析', request: '依頼', epic: 'epic', schedule: 'スケジュール' }[t] ?? '作業';
}
const titlesOf = tasks => new Map(tasks.map(t => [t.id, t.title]));
const titleOr = (titles, id) => alt(titles.get(id), id);

// 端末での表示幅 (全角 = 2)。ls の桁揃えに使う。主要な全角範囲を判定する
function dwidth(s) {
  let w = 0;
  for (const ch of s) {
    const c = ch.codePointAt(0);
    w += (c >= 4352 && (c <= 4447 || (c >= 11904 && c <= 42191) || (c >= 44032 && c <= 55203)
      || (c >= 63744 && c <= 64255) || (c >= 65072 && c <= 65103) || (c >= 65280 && c <= 65376)
      || (c >= 65504 && c <= 65510) || (c >= 127744 && c <= 129791) || c >= 131072)) ? 2 : 1;
  }
  return w;
}
function pad(s, w) { const n = w - dwidth(s); return n > 0 ? s + ' '.repeat(n) : s; }

// 日付ゲート (gate) は、session が生きている running (返事待ち / 実行中) 以外のすべてに優先する
const gated = t => t.gate !== '' && (t.status !== 'running' || t.live === 'exited' || t.live === '');
const LIVE_ON = ['idle', 'waiting', 'busy'];
// 表示用の状態判定。[並び順, 状態ラベル, 補足]。補足はブロック先のタイトル
// (開始待ち・保留中は通常の状態より後ろ、保留期限到来は返事待ちと同じ先頭)
function stateOf(t, titles) {
  const bl = t.blocking.map(b => '「' + s0(titleOr(titles, b)) + '」').join('・') + ' 待ち';
  const blk = t.blocking.length > 0;
  // running でも blocked_by が未完了なら補足に待ち先を出す (session が先に動いていても依存は残っている)
  if (t.type === 'schedule') {
    // 常設のスケジュール。session が生きている間だけ実行されるため、状態は稼働中 / 停止中の 2 つだけ (保留の下に並べる)
    if (t.status === 'running' && LIVE_ON.includes(t.live)) {
      return [4.7, '稼働中', s0(t.cron) + (t.armed_days !== null && t.armed_days >= 5
        ? ` ⚠ 登録 ${ts(t.armed_days)} 日前: 7 日で失効するので session を再起動` : '')];
    }
    return [4.7, '停止中', `/hadou ${ltrim(t.id, 'T-')} で起動`];
  }
  if (t.status === 'running' && (t.live === 'idle' || t.live === 'waiting')) return [0, '返事待ち', blk ? bl : ''];
  if (t.status === 'running' && t.live !== 'exited' && t.live !== '') return [2, '実行中', blk ? bl : ''];
  if (t.gate === 'due') return [0, '保留期限到来 (要判断)', t.gate_note];
  if (t.gate === 'start') return [4.5, '開始待ち', t.gate_note];
  if (t.gate === 'hold') return [4.6, '保留中', t.gate_note];
  // session が終了していて待ち先が残っているものは、確認より先に待ち先の完了が要るためブロック中に寄せる
  if (t.status === 'running') return blk ? [4, 'ブロック中', bl] : [1, '要確認 (session 終了)', ''];
  if (t.status === 'waiting') return [2.5, '依頼中', t.waiting_on !== '' ? s0(t.waiting_on) + ' 待ち' : '相手待ち'];
  if ((t.status === 'queued' || t.status === 'inbox') && blk) return [4, 'ブロック中', bl];
  // epic の「起動可能」は着手可ではなく、振り分け・進捗の親 session が未起動という意味なので分ける
  if (t.type === 'epic' && t.status === 'queued') return [3.2, '親 session 未起動', `/hadou ${ltrim(t.id, 'T-')} で起動`];
  if (t.status === 'queued' && t.priority === 4) return [3.5, '保留 (着手するなら目標へ格上げ)', ''];
  if (t.status === 'queued') return [3, '起動可能', ''];
  if (t.status === 'inbox') return [5, 'inbox (dir 未定)', ''];
  if (t.status === 'done') return [6, '完了', ''];
  return [7, '取り下げ', ''];
}
function ltrim(s, p) { return typeof s === 'string' && s.startsWith(p) ? s.slice(p.length) : s; }
// タスクに紐付かない session (タスク外・完了済み) の状態ラベル
const sessionState = s => (s.status === 'idle' || s.status === 'waiting') ? '返事待ち' : '実行中';
function where(x) {
  if (x.repo === '') return '';
  return x.group !== '' && x.group !== x.repo ? ` [${x.group}/${x.repo}]` : ` [${x.repo}]`;
}
// epic は子の進捗、子は所属 epic を概要に添える
function kidsProgress(t) {
  const total = t.kids_done + t.kids.length;
  return [total - t.kids_open.length, total];
}
function rel(t, titles) {
  if (t.type === 'epic') { const [d, n] = kidsProgress(t); return ` (子 ${ts(d)}/${ts(n)} 完了)`; }
  if (t.parent !== '') return ' ⊂「' + s0(titleOr(titles, t.parent)) + '」';
  return '';
}

// ---------------------------------------------------------------------------
// subcommands: 追加・変更
// ---------------------------------------------------------------------------
function cmdAdd(args, { quiet = false } = {}) {
  let dir = '', priority = '', blocked = '', body = '', customer = '', summary = '', type = 'work', parent = '';
  let waitingOn = '', startOn = '', holdUntil = '', cron = '';
  const opts = {
    '--type': v => { type = v; }, '--parent': v => { parent = v; }, '--waiting-on': v => { waitingOn = v; },
    '--start-on': v => { startOn = v; }, '--hold-until': v => { holdUntil = v; }, '--cron': v => { cron = v; },
    '--dir': v => { dir = v; }, '--priority': v => { priority = v; }, '--blocked-by': v => { blocked = v; },
    '--body': v => { body = v; }, '--customer': v => { customer = v; }, '--summary': v => { summary = v; },
  };
  let i = 0;
  while (i < args.length) {
    const a = args[i];
    if (opts[a]) {
      if (i + 1 >= args.length) die(`add: ${a} に値が必要です`);
      opts[a](args[i + 1]); i += 2;
    } else if (a === '--') { i++; break; } else if (a.startsWith('-')) die(`add: 不明なオプション ${a}`);
    else break;
  }
  const title = args.slice(i).join(' ');
  if (!title) die('add: title が必要です');
  warnTitle(title);
  checkType(type);
  checkParent('', type, parent);
  // 未指定なら epic の子は epic の priority を引き継ぎ、それ以外は 4
  if (priority === '') {
    const pp = parent ? taskField(parent, 'priority') : '';
    priority = /^[1-4]$/.test(pp) ? pp : '4';
  }
  if (!/^[1-4]$/.test(priority)) die('add: priority は 1-4 (1 復旧 / 2 優先 / 3 目標 / 4 その他)');
  checkDate('--start-on', startOn);
  checkDate('--hold-until', holdUntil);
  checkCron(cron);
  if (type === 'schedule') {
    if (!cron) die('add: schedule は --cron が必須です (例: --cron "7 9 * * 1-5")');
    if (waitingOn) die('add: schedule は --waiting-on を持てません');
  } else if (cron) die('add: --cron は schedule 種別だけです');
  if (!body) body = title;
  if (dir) {
    if (!isDir(expandDir(dir))) die(`add: dir が存在しません: ${dir}`);
    dir = foldHome(dir.replace(/\/$/, ''));
  }
  const blockedArr = csvToArr(blocked);
  for (const b of words(blockedArr)) requireTask(b);

  lock();
  let cur = 0;
  try { cur = parseInt(fs.readFileSync(SEQ_FILE, 'utf8').trim(), 10) || 0; } catch { cur = 0; }
  const seq = cur + 1;
  fs.writeFileSync(SEQ_FILE, `${seq}\n`);
  const id = `T-${seq}`;
  const status = waitingOn ? 'waiting' : dir ? 'queued' : 'inbox';
  const at = now();
  writeJson(taskFile(id), {
    id, type, parent, title, status, dir, priority: Number(priority),
    customer, summary,
    blocked_by: blockedArr, waiting_on: waitingOn, start_on: startOn, hold_until: holdUntil, cron,
    result: '', session_name: '', session_id: '', t3_thread_id: '', prs: [], plan_topic: '',
    body, log: [{ at, msg: 'add' + callerTag() }], created: at, updated: at,
  });
  if (!quiet) out(id);
  return id;
}

function cmdSet(id, kvs) {
  requireTask(id);
  if (!kvs.length) die('set: key=value が必要です');
  lock();
  for (const kv of kvs) {
    if (!kv.includes('=')) die(`set: key=value 形式ではありません: ${kv}`);
    const key = kv.slice(0, kv.indexOf('='));
    let val = kv.slice(kv.indexOf('=') + 1);
    switch (key) {
      case 'title':
        if (!val) die('set: title は空にできません');
        warnTitle(val);
        updateTask(id, (t, at) => { pushLog(t, at, 'title: ' + s0(t.title) + ' -> ' + val); t.title = val; });
        break;
      case 'type': {
        checkType(val);
        if (val === 'epic') {
          if (taskField(id, 'parent')) die('set: parent を持つタスクは epic にできません (先に parent= で外す)');
        } else {
          const kids = childrenOf(id);
          if (kids.length) die(`set: 子を持つ epic は種別を変えられません (子: ${kids.join(',')})`);
        }
        if (val === 'schedule' && taskField(id, 'parent')) die('set: parent を持つタスクは schedule にできません (先に parent= で外す)');
        updateTask(id, (t, at) => { pushLog(t, at, 'type: ' + s0(alt(t.type, 'work')) + ' -> ' + val); t.type = val; });
        break;
      }
      case 'parent':
        checkParent(id, taskField(id, 'type'), val);
        updateTask(id, (t, at) => { pushLog(t, at, 'parent: ' + s0(alt(t.parent, '')) + ' -> ' + val); t.parent = val; });
        break;
      case 'result':
        updateTask(id, (t, at) => { t.result = val; pushLog(t, at, 'result: ' + val); });
        break;
      case 'waiting_on':
        // 依頼を送ったら相手待ち (waiting) にする。空にしても status は戻さない (再開は status= で明示)
        updateTask(id, (t, at) => {
          t.waiting_on = val;
          if (val !== '' && t.status !== 'done' && t.status !== 'dropped') t.status = 'waiting';
          pushLog(t, at, 'waiting_on: ' + val);
        });
        break;
      case 'start_on':
      case 'hold_until':
        // 日付ゲート。空で外す。旧値は log に残す
        checkDate(key, val);
        updateTask(id, (t, at) => { pushLog(t, at, `${key}: ` + s0(alt(t[key], '')) + ' -> ' + val); t[key] = val; });
        break;
      case 'cron':
        checkCron(val);
        updateTask(id, (t, at) => { pushLog(t, at, 'cron: ' + s0(alt(t.cron, '')) + ' -> ' + val); t.cron = val; });
        break;
      case 'plan_topic':
        updateTask(id, t => { t.plan_topic = val; });
        break;
      case 't3_thread_id':
        updateTask(id, (t, at) => { pushLog(t, at, 't3_thread_id: ' + s0(alt(t.t3_thread_id, '')) + ' -> ' + val); t.t3_thread_id = val; });
        break;
      case 'customer':
      case 'summary':
        updateTask(id, t => { t[key] = val; });
        break;
      case 'body':
        if (!val) die('set: body は空にできません');
        updateTask(id, (t, at) => { t.body = val; pushLog(t, at, 'body updated'); });
        break;
      case 'dir':
        if (val) {
          if (!isDir(expandDir(val))) die(`set: dir が存在しません: ${val}`);
          val = foldHome(val.replace(/\/$/, ''));
        }
        updateTask(id, t => { t.dir = val; if (t.status === 'inbox' && val !== '') t.status = 'queued'; });
        break;
      case 'priority':
        if (!/^[1-4]$/.test(val)) die('set: priority は 1-4 (1 復旧 / 2 優先 / 3 目標 / 4 その他)');
        updateTask(id, (t, at) => { pushLog(t, at, 'priority: ' + ts(t.priority) + ' -> ' + val); t.priority = Number(val); });
        break;
      case 'blocked_by': {
        const j = csvToArr(val);
        for (const b of words(j)) {
          if (b === id) die('set: 自分自身には依存できません');
          requireTask(b);
        }
        updateTask(id, t => { t.blocked_by = j; });
        break;
      }
      case 'prs':
        updateTask(id, t => { t.prs = csvToArr(val); });
        break;
      case 'status':
        if (!` ${STATUSES} `.includes(` ${val} `)) die(`set: status は ${STATUSES} のいずれか`);
        if (val === 'done' || val === 'dropped') die(`set: 完了 / 取り下げは claude-task done ${id} / drop ${id} (ファイルを消す)`);
        if (val === 'queued' && chomp(jqRaw(readJson(taskFile(id)).dir ?? null)) === '') die('set: dir 未定のまま queued にはできません');
        updateTask(id, (t, at) => { t.status = val; pushLog(t, at, 'status -> ' + val); });
        break;
      default:
        die(`set: 変更できないキー: ${key}`);
    }
  }
}

// 指定 epic を parent に持つタスク
function childrenOf(p) { return loadTasks().map(norm).filter(t => jqEq(t.parent, p)).map(t => ts(t.id)); }

function cmdLog(id, msg) {
  requireTask(id);
  if (!msg.length) die('log: メッセージが必要です');
  lock();
  updateTask(id, (t, at) => pushLog(t, at, msg.join(' ') + callerTag()));
}

// tid: 紐付ける session が T3 Code の thread で動いているときの thread id (空なら t3_thread_id は触らない)。
// 呼び出し元の環境変数ではなく、紐付ける session のものを渡す (他の session を紐付ける adopt / t3LinkBackup で取り違えないため)
function cmdLink(id, sid, name, tid = '') {
  requireTask(id);
  if (!sid) die('link: session_id が必要です');
  lock();
  updateTask(id, (t, at) => {
    t.session_id = sid;
    if (tid !== '' && alt(t.t3_thread_id, '') !== tid) { pushLog(t, at, 't3_thread_id: ' + s0(alt(t.t3_thread_id, '')) + ' -> ' + tid); t.t3_thread_id = tid; }
    t.session_name = name !== '' ? name : (t.session_name ?? null);
    t.status = t.status === 'done' || t.status === 'dropped' ? t.status : 'running';
    pushLog(t, at, 'link session ' + cpSlice(sid, 0, 8) + (name !== '' ? ` (${name})` : ''));
  });
}

function cmdAdopt(args) {
  const key = args[0] ?? '';
  if (!key) die('adopt: session 名か session_id が必要です');
  const s = liveSessions().find(x => x.name === key || x.sessionId === key || (typeof x.sessionId === 'string' && x.sessionId.startsWith(key)));
  if (!s) die(`adopt: live session が見つかりません: ${key}`);
  const sid = chomp(jqRaw(s.sessionId)), name = chomp(jqRaw(s.name)), cwd0 = chomp(jqRaw(s.cwd));
  const existing = idOfSession(sid);
  if (existing) die(`adopt: 既に ${existing} に紐付いています`);
  const rest = args.slice(1).join(' ');
  const title = rest || name || `session ${cpSlice(sid, 0, 8)}`;
  const id = cmdAdd(['--dir', foldHome(cwd0), '--', title], { quiet: true });
  unlock();
  cmdLink(id, sid, name, s.entrypoint === 't3-code' && s.alive ? alt(t3Threads([ts(s.pid)]).get(ts(s.pid)), '') : '');
  out(id);
}

// ---------------------------------------------------------------------------
// session 名・worktree 名・起動仕様
// ---------------------------------------------------------------------------
// 種別ごとの起動モデルの既定 (claude --model に渡す alias)。ユーザーの明示 (model:) は呼び出し側が優先する
function modelForType(t) { return t === 'analysis' ? 'fable' : t === 'epic' ? 'opus' : 'sonnet'; }

// 作業名からタスク番号・URL・メール・メンション・issue 番号・空の [] ・制御文字を除く
function workTitle(title) {
  const first = jqSplit(title, '\n')[0] ?? '';   // 空の作業名は空のまま返し、呼び出し側が日時の名前にする
  let s = first.replace(/(^|[^A-Za-z0-9_])(?:[Tt]|[Tt][Aa][Ss][Kk])-[0-9]+/g, '$1 ');
  s = s.replace(new RegExp(`https?://[^${WS}]+|[a-z0-9._%+-]+@[a-z0-9.-]+\\.[a-z]{2,}|@[a-z0-9_-]+|#[0-9]+`, 'gi'), ' ');
  s = s.replace(new RegExp(`\\[[${WS}]*\\]`, 'g'), ' ');
  s = s.replace(new RegExp(`[${WS}\\x00-\\x1f\\x7f-\\x9f]+`, 'g'), ' ');
  s = s.replace(new RegExp(`^[${WS}:/|_-]+|[${WS}:/|_-]+$`, 'g'), '');
  return s;
}

function sessionName(title) {
  const t = workTitle(title);
  return t && bashLen(t) <= 48 ? t : `work-${nameTimestamp()}`;
}

function worktreeNameInUse(root, name) {
  const p = `${root}/.claude/worktrees/${name}`;
  let exists = false;
  try { fs.lstatSync(p); exists = true; } catch { /* 無い */ }
  if (exists) return true;
  const r = run('git', ['-C', root, 'for-each-ref', '--count=1', '--format=%(refname)',
    `refs/heads/${name}`, `refs/heads/worktree-${name}`, `refs/remotes/*/${name}`, `refs/remotes/*/worktree-${name}`]);
  return chomp(r.stdout) !== '';
}

// strict: 失敗した jq を bash 版と同じくその場で止める (worktree-name を直接呼んだとき)。false なら警告だけ出して続ける
function chooseWorktreeName(root, title, name, strict) {
  if (!name) {
    try {
      name = workTitle(title).replace(/[A-Z]/g, c => c.toLowerCase()).replace(/[ _]+/g, '-');
    } catch (e) {
      if (strict) jqFail(e);
      err(e.message);
      name = '';
    }
  }
  if (!/^[a-z][a-z0-9]*(-[a-z0-9]+)*$/.test(name) || /(^|-)(t|task)-[0-9]+($|-)/.test(name) || bashLen(name) > 40) {
    name = `work-${nameTimestamp()}`;
  }
  if (worktreeNameInUse(root, name)) {
    const base = `${name}-${nameTimestamp()}`;
    name = base;
    let seq = 2;
    while (worktreeNameInUse(root, name)) { name = `${base}-${seq}`; seq++; }
  }
  return name;
}

async function cmdWorktreeName(id, slug) {
  requireTask(id);
  const dir = taskField(id, 'dir');
  if (!dir) die(`worktree-name: ${id} は dir 未定です`);
  const root = await repoRootOfDir(dir);
  if (!root) die(`worktree-name: ${id} の Git リポジトリが見つかりません`);
  out(chooseWorktreeName(root, taskField(id, 'title'), slug, true));
}

// /hadou や GUI は信頼済みの本体 repo で起動し、子 session が EnterWorktree で作業場所を作る。
async function launchSpec(id) {
  requireTask(id);
  const t = readTask(id);
  const dir = field(t, 'dir'), status = field(t, 'status'), type = field(t, 'type'), title = field(t, 'title');
  let sname;
  try { sname = sessionName(title); } catch (e) { jqFail(e); }
  if (!dir) die(`launch-spec: ${id} は dir 未定です (claude-task set ${id} dir=...)`);
  if (status === 'done' || status === 'dropped') die(`launch-spec: ${id} は ${status} です`);
  // 開始日前は完全停止 (番号指定でも起動しない)。前倒しするなら start_on を外す
  const td = today();
  if (gateOf(t, td) === 'start') die(`launch-spec: ${id} は開始待ちです (${gateNoteOf(t, td)})。前倒しするなら claude-task set ${id} start_on= で外す`);
  let root = await repoRootOfDir(dir);
  let wt = '', prompt;
  const prefixOf = () => {
    const r = run('git', ['-C', expandDir(dir), 'rev-parse', '--show-prefix']);
    return r.code === 0 ? chomp(r.stdout) : '';
  };
  if (root && type !== 'work') {
    // 分析・依頼・epic はコードを変えないため worktree を切らない (完了手順は SessionStart の brief が注入する)
    prompt = `[${id}] worktree は作らず、本体 repo のまま作業してください (種別 ${type} はコードを変更しないため)。`;
    const prefix = prefixOf();
    if (prefix) prompt += ` 対象は repo 内の ${prefix.replace(/\/$/, '')} です。`;
  } else if (root) {
    wt = chooseWorktreeName(root, title, '', false);
    prompt = `[${id}] 作業を始める前に、作業内容だけを表す短い英語の kebab-case を考え、claude-task worktree-name ${id} <候補> の出力を EnterWorktree の name に渡してください。候補を作れなければ、候補を省略してください。個人名、アカウント名、タスク番号は候補やブランチ名に入れないでください。既存の worktree と衝突した場合は使い回さず、名前を取り直してください。作成後はその中で作業してください。この worktree 作成はタスク起動の指示のため、Worktree Rule の /wt による確認は不要です。`;
    // repo 内のサブディレクトリ (monorepo 等) は worktree 内の同じ相対パスを案内する。worktree 自体を指す dir でも正しく取れるよう show-prefix を使う
    const prefix = prefixOf();
    if (prefix) prompt += ` 作業対象は repo 内の ${prefix.replace(/\/$/, '')} です (worktree 内の同じ相対パス)。`;
  } else {
    root = expandDir(dir);
    prompt = `[${id}]`;
  }
  prompt += '\n\n' + field(t, 'body');
  return { id, dir: root, session_name: sname, worktree: wt, model: modelForType(type), prompt };
}

// ---------------------------------------------------------------------------
// 起動 backend (tmux / T3 Code)
// 外部コマンドは CLAUDE_TASK_TMUX_BIN / CLAUDE_TASK_T3_BIN で差し替えられる (テスト用)。
// T3 の CLI は CLAUDE_TASK_T3_BIN → T3CODE_CLI_PATH → PATH の t3 → ~/.t3/bin/t3 の順で探す
// ---------------------------------------------------------------------------
function t3Bin() {
  if (env.CLAUDE_TASK_T3_BIN) return isExec(env.CLAUDE_TASK_T3_BIN) ? env.CLAUDE_TASK_T3_BIN : '';
  if (env.T3CODE_CLI_PATH && isExec(env.T3CODE_CLI_PATH)) return env.T3CODE_CLI_PATH;
  const c = commandV('t3');
  if (c) return c;
  return isExec(`${HOME}/.t3/bin/t3`) ? `${HOME}/.t3/bin/t3` : '';
}
// model alias → T3 の model slug (引けなければ空)
function t3ModelSlug(m) {
  return { sonnet: 'claude-sonnet-5-5', opus: 'claude-opus-5-5', haiku: 'claude-haiku-5-5', fable: 'claude-fable-5-2' }[m] ?? '';
}

// bash の printf %q (UTF-8 ロケール前提。制御文字を含めば $'...'、それ以外はバックスラッシュでエスケープ)
function shQuote(s) {
  if (s === '') return "''";
  if (/[\x00-\x1f\x7f]/.test(s)) {
    const esc = { 7: '\\a', 8: '\\b', 9: '\\t', 10: '\\n', 11: '\\v', 12: '\\f', 13: '\\r', 27: '\\E', 92: '\\\\', 39: "\\'" };
    let r = "$'";
    for (const ch of s) {
      const c = ch.codePointAt(0);
      if (esc[c]) r += esc[c];
      else if (c < 0x20 || c === 0x7f) r += '\\' + c.toString(8).padStart(3, '0');
      else r += ch;
    }
    return r + "'";
  }
  let r = '';
  let prev = '';
  for (let i = 0; i < s.length; i++) {
    const c = s[i];
    if (' \t\n!"$&\'()*,;<>?[\\]^`{|}'.includes(c)) r += '\\';
    else if (c === '#' && i === 0) r += '\\';
    else if (c === '~' && (i === 0 || prev === ':' || prev === '=')) r += '\\';
    r += c;
    prev = c;
  }
  return r;
}

// 終了済みの session を再開できるなら、起動すべき dir を返す (無理なら '')。
// 条件: transcript (projects/<cwd を slug 化した名前>/<session_id>.jsonl) があり、その project に対応する dir が残っている
function projectSlug(c) {
  if (UTF8) return cps(c).map(ch => /[A-Za-z0-9]/.test(ch) ? ch : '-').join('');
  return Array.from(Buffer.from(c)).map(b => /[A-Za-z0-9]/.test(String.fromCharCode(b)) ? String.fromCharCode(b) : '-').join('');
}
let projectDirs = null;
function projDirs() { if (!projectDirs) projectDirs = listDir(`${CLAUDE_DIR}/projects`); return projectDirs; }
function resumeCwdOf(sid) {
  if (!sid) return '';
  const proj = projDirs().find(d => isFile(`${CLAUDE_DIR}/projects/${d}/${sid}.jsonl`));
  if (!proj) return '';
  const lines = fs.readFileSync(`${CLAUDE_DIR}/projects/${proj}/${sid}.jsonl`, 'utf8').split('\n');
  if (lines.at(-1) === '') lines.pop();
  const seen = new Set();
  const cands = [];
  for (const line of [...lines.slice(0, 30), ...lines.slice(-30)]) {
    if (line.trim() === '') continue;
    let v;
    try { v = JSON.parse(line); } catch { break; }
    const c = v && typeof v === 'object' && !Array.isArray(v) ? alt(v.cwd, null) : null;
    if (c === null) continue;
    const cs = chomp(jqRaw(c));
    if (!seen.has(cs)) { seen.add(cs); cands.push(cs); }
  }
  for (const c of cands) if (c && isDir(c) && projectSlug(c) === proj) return c;
  return '';
}

// 起動先 session: $TMUX 内ならその session、そうでなければ最後に操作した client の session
function tmuxClients(tb, fmt) {
  const r = run(tb, ['list-clients', '-F', fmt]);
  if (r.code !== 0) return null;
  const lines = chomp(r.stdout).split('\n').filter(l => l !== '');
  const num = l => { const m = /^\s*(-?[0-9]+(\.[0-9]+)?)/.exec(l.split('\t')[0]); return m ? Number(m[1]) : 0; };
  return lines.sort((a, b) => (num(b) - num(a)) || cmpBytes(a, b));
}
const cutFrom = (line, n) => line.includes('\t') ? line.split('\t').slice(n - 1).join('\t') : line;

// 戻り値: {ok: true, out} か {ok: false, err}
function spawnTmux({ name, dir, model, task, sid, prompt, resume }) {
  const tb = env.CLAUDE_TASK_TMUX_BIN || 'tmux';
  if (!commandV(tb)) return { ok: false, err: 'tmux コマンドがありません' };
  let sess = '';
  if (env.TMUX) {
    const r = run(tb, ['display-message', '-p', ...(env.TMUX_PANE ? ['-t', env.TMUX_PANE] : []), '#{session_name}']);
    sess = r.code === 0 ? chomp(r.stdout) : '';
  }
  if (!sess) {
    const c = tmuxClients(tb, '#{client_activity}\t#{session_name}');
    sess = c && c.length ? cutFrom(c[0], 2) : '';
  }
  if (!sess) return { ok: false, err: 'tmux の client がありません ($TMUX 未設定で tmux list-clients が空)' };

  // window 名が既存と衝突したら UTC 日時を足し、それも衝突したら -2, -3 ...
  const lw = run(tb, ['list-windows', '-a', '-F', '#{window_name}']);
  const names = chomp(lw.stdout).split('\n');
  let wname = name;
  if (names.includes(wname)) {
    const base = `${name}-${nameTimestamp()}`;
    wname = base;
    let n = 2;
    while (names.includes(wname)) { wname = `${base}-${n}`; n++; }
  }

  // printf %q で 1 回だけエスケープした 1 本のコマンド文字列を tmux (= default-shell -c) に渡す
  let cmd;
  if (resume) {
    // 終了済みの session を再開する (プロンプトは渡さない。会話の続きはユーザーが打つ)。transcript のある project の dir で起動する
    cmd = `claude --resume ${shQuote(resume.sid)}`;
    dir = resume.cwd;
  } else {
    cmd = `claude --name ${shQuote(name)} --model ${shQuote(model)}`;
    if (sid) cmd += ` --session-id ${shQuote(sid)}`;
    cmd += ` ${shQuote(prompt)}`;
  }
  const envargs = task ? ['-e', `CLAUDE_TASK_ID=${task}`] : [];
  const r = run(tb, ['new-window', '-d', '-P', '-F', '#{session_name}:#{window_id}.#{pane_id}', '-t', `=${sess}:`, '-n', wname, '-c', dir, ...envargs, cmd]);
  if (r.code === 0) {
    return { ok: true, out: { backend: 'tmux', name, target: chomp(r.stdout), ...(resume ? { resumed: true, session_id: resume.sid } : {}) } };
  }
  return { ok: false, err: `tmux new-window が失敗: ${r.stderr.replace(/\n/g, ' ')}` };
}

// SessionStart hook が thread id の記録より先に走った場合の保険。hook が紐付けていなければ、
// registry から該当 thread の session (環境変数 T3CODE_THREAD_ID が一致) を探して紐付ける。見つからなければ何もしない
function t3LinkBackup(task, tid, before) {
  const cur = () => { try { return chomp(jqRaw(alt(readJson(taskFile(task)).session_id, ''))); } catch { return ''; } };
  for (let i = 0; i < 20; i++) {
    if (cur() !== before) return;
    for (const s of liveSessions().filter(x => x.entrypoint === 't3-code')) {
      const pid = ts(s.pid);
      if (run('ps', ['eww', '-p', pid]).stdout.includes(`T3CODE_THREAD_ID=${tid}`)) {
        cmdLink(task, ts(s.sessionId), ts(s.name), tid);
        unlock();
        return;
      }
    }
    sleepMs(500);
  }
}

// 成功したら task があれば t3_thread_id を記録する
function spawnT3({ name, dir, model, task, sid, prompt }) {
  let before = '';
  if (task) { try { before = chomp(jqRaw(alt(readJson(taskFile(task)).session_id, ''))); } catch { before = ''; } }
  const bin = t3Bin();
  if (!bin) return { ok: false, err: 't3 コマンドが実行できません' };
  if (sid) err('claude-task: 注意: t3 では --session-id を指定できないため無視します');
  let p = prompt;
  if (task) p += `\n\n担当タスク: ${task} (完了手順は claude-task brief ${task})`;
  const slug = t3ModelSlug(model);
  const args = ['thread', 'start', dir, p, '--title', name, ...(slug ? ['--provider', 'claudeAgent', '--model', slug] : []), '--json'];
  let r, retried = false;
  for (;;) {
    r = run(bin, args);
    const o = chomp(r.stdout);
    if (r.code !== 0 && !retried && (r.stderr.includes(T3_NO_PROJECT_MSG) || o.includes(T3_NO_PROJECT_MSG))) {
      // 未登録の dir は project add してから 1 回だけ再試行する
      retried = true;
      const a = run(bin, ['project', 'add', dir]);
      if (a.code !== 0) return { ok: false, err: `t3 project add が失敗: ${(a.stdout + a.stderr).replace(/\n/g, ' ')}` };
      continue;
    }
    break;
  }
  if (r.code !== 0) return { ok: false, err: `t3 thread start が失敗 (exit ${r.code}): ${r.stderr.replace(/\n/g, ' ')}` };
  const o = chomp(r.stdout);
  let tid = '';
  for (const v of parseJsonStream(o)) {
    if (v === null || typeof v !== 'object' || Array.isArray(v)) break;
    if (!isNull(v.threadId) && v.threadId !== false) tid += (tid ? '\n' : '') + jqRaw(v.threadId);
  }
  if (!tid) return { ok: false, err: `t3 thread start の出力に threadId がありません: ${o}` };
  if (task) {
    lock();
    updateTask(task, (t, at) => { t.t3_thread_id = tid; pushLog(t, at, 't3 thread start ' + tid); });
    unlock();
    t3LinkBackup(task, tid, before);
  }
  return { ok: true, out: { backend: 't3', name, thread_id: tid, ...t3Links(tid, t3EnvId()) } };
}
// 連なった JSON 値 (jq の入力と同じ) を読めたところまで返す
function parseJsonStream(s) {
  try { return s.trim() === '' ? [] : [JSON.parse(s)]; } catch { /* 行ごと */ }
  const r = [];
  for (const line of s.split('\n')) {
    if (line.trim() === '') continue;
    try { r.push(JSON.parse(line)); } catch { break; }
  }
  return r;
}

// backend を順に試し、最初に起動できたものを返す。全滅なら理由を並べて die
function spawnCore(only, a) {
  let order;
  if (only) order = [only];
  else {
    const bo = backendOrder();
    if (bo.error) die(bo.error);
    order = bo.list;
  }
  const reasons = [];
  for (const b of order) {
    const r = b === 'tmux' ? spawnTmux(a) : spawnT3(a);
    if (r.ok) return r.out;
    err(`claude-task: ${b} は使えません: ${r.err}`);
    reasons.push(`${b}: ${r.err}`);
  }
  die(`起動できる backend がありません (${reasons.join(' / ')})`);
}

function cmdSpawn(args) {
  let name = '', dir = '', model = '', task = '', sid = '', backend = '';
  const opts = { '--name': v => { name = v; }, '--dir': v => { dir = v; }, '--model': v => { model = v; },
    '--task': v => { task = v; }, '--session-id': v => { sid = v; }, '--backend': v => { backend = v; } };
  let i = 0;
  while (i < args.length) {
    const a = args[i];
    if (opts[a]) {
      // bash 版は shift 2 が失敗して何も言わずに終了コード 1 で止まる
      if (i + 1 >= args.length) process.exit(1);
      opts[a](args[i + 1]); i += 2;
    } else if (a === '--') { i++; break; } else die(`spawn: 不明な引数 ${a}`);
  }
  const prompt = args.slice(i).join(' ');
  if (!name) die('spawn: --name が必要です');
  if (!dir) die('spawn: --dir が必要です');
  if (!prompt) die('spawn: -- の後にプロンプトが必要です');
  dir = expandDir(dir);
  if (!isDir(dir)) die(`spawn: dir が存在しません: ${dir}`);
  if (!model) model = 'sonnet';
  if (task) requireTask(task);
  if (!['', 'tmux', 't3'].includes(backend)) die('spawn: --backend は tmux / t3');
  out(toJSON(spawnCore(backend, { name, dir, model, task, sid, prompt }), false));
}

async function cmdLaunch(args) {
  const id = args[0] ?? '';
  let backend = '', fresh = false;
  for (let i = 1; i < args.length;) {
    if (args[i] === '--backend') {
      if (i + 1 >= args.length) process.exit(1);
      backend = args[i + 1]; i += 2;
    } else if (args[i] === '--fresh') { fresh = true; i++; } else die(`launch: 不明な引数 ${args[i]}`);
  }
  if (!id) die('launch: タスク ID が必要です');
  if (!['', 'tmux', 't3'].includes(backend)) die('launch: --backend は tmux / t3');
  const spec = await launchSpec(id);
  const sdir = chomp(spec.dir), sname = chomp(spec.session_name), smodel = chomp(spec.model), sprompt = chomp(spec.prompt);
  if (!isDir(sdir)) die(`launch: dir が存在しません: ${sdir}`);
  // 既に移動先がある (session が生きている / T3 の thread がある) タスクは二重に起動せず、その移動先を返す (--fresh で新規)
  if (!fresh) {
    const loc = locate(id)[0];
    if (loc) { out(toJSON({ ...loc, id, name: sname, existing: true }, false)); return; }
  }
  // 紐付いた session が終了済みで transcript が残っていれば、tmux では新規起動せず再開する (--fresh で新規)
  let resume = null;
  if (!fresh) {
    const psid = chomp(jqRaw(alt(readJson(taskFile(id)).session_id, '')));
    if (psid && !liveSessions().some(s => s.sessionId === psid && s.alive)) {
      const cwd = resumeCwdOf(psid);
      if (cwd) resume = { sid: psid, cwd };
    }
  }
  const o = spawnCore(backend, { name: sname, dir: sdir, model: smodel, task: id, sid: '', prompt: sprompt, resume });
  out(toJSON({ ...o, id }, false));
}

function cmdIdOfThread(tid) {
  if (!tid) process.exit(1);
  const c = sortBy(loadTasks().filter(t => alt(t.t3_thread_id, '') === tid && t.status !== 'done' && t.status !== 'dropped'), t => t.created ?? null);
  const id = c.length ? alt(c.at(-1).id, null) : null;
  if (isNull(id)) process.exit(1);
  out(jqRaw(id));
}

// 移動先の候補。生きている session 側を先に、同条件なら backend の順 (定義は locators)
function locate(id) {
  requireTask(id);
  const t = readTask(id);
  const sid = field(t, 'session_id');
  const reg = sid ? (liveSessions().find(s => s.sessionId === sid) ?? null) : null;
  const bo = backendOrder();
  if (bo.error) err(`claude-task: ${bo.error}`);
  const live = reg && reg.alive && reg.entrypoint === 't3-code' ? liveThread(reg, t3Threads([ts(reg.pid)])) : '';
  return locators(reg, field(t, 't3_thread_id'), t3EnvId(), bo.list, live);
}

// tmux の pane を選択して、最後に操作した client をその session に切り替える。target は "<session>:<@window>.<%pane>"
// 端末アプリの前面化は呼び出し側 (GUI) の仕事なので、切り替えた client の tty と pid を JSON で返す
function focusTmux(target) {
  const tb = env.CLAUDE_TASK_TMUX_BIN || 'tmux';
  if (!commandV(tb)) die('focus: tmux コマンドがありません');
  const ci = target.indexOf(':');
  const sess = ci < 0 ? target : target.slice(0, ci);
  let win = ci < 0 ? target : target.slice(ci + 1);
  const di = win.indexOf('.');
  const pane = di < 0 ? win : win.slice(di + 1);
  win = di < 0 ? win : win.slice(0, di);
  if (!(/:.*\./s.test(target) && sess && win.startsWith('@') && pane.startsWith('%'))) {
    die(`focus: tmux の target が不正です: ${target} (<session>:<@window>.<%pane>)`);
  }
  if (!(run(tb, ['select-window', '-t', win]).code === 0 && run(tb, ['select-pane', '-t', pane]).code === 0)) {
    die(`focus: tmux の ${win} / ${pane} が見つかりません (session 終了済み?)`);
  }
  // 最後に操作した client (client_activity が最大) を対象にする
  const clients = tmuxClients(tb, '#{client_activity}\t#{client_pid}\t#{client_name}') ?? [];
  const line = clients[0] ?? '';
  if (!line) die('focus: tmux の client がありません (tmux に attach した端末が必要)');
  const cpid = line.includes('\t') ? line.split('\t')[1] : line;
  const cname = cutFrom(line, 3);
  if (!/^[0-9]+$/.test(cpid)) die(`focus: tmux の client_pid を取得できません: ${line}`);
  if (run(tb, ['switch-client', '-c', cname, '-t', `=${sess}`]).code !== 0) {
    die(`focus: tmux switch-client が失敗しました (client: ${cname}, session: ${sess})`);
  }
  out(toJSON({ backend: 'tmux', target, client_tty: cname, client_pid: JSON.parse(cpid) }, false));
}

// 移動する。<T-n> はタスクの locate の先頭、<session_id> は registry の session の移動先、--tmux <target> は target を直接指定する
// (起動直後でまだ session が紐付いていないとき用)。tmux は select-window / select-pane / switch-client まで行い、
// t3 は何も操作せずリンクを出す (開くのは呼び出し側)
function cmdFocus(args) {
  const arg = args[0] ?? '';
  let loc = null, what = '';
  if (!arg) die('focus: <T-n | session_id> か --tmux <target> が必要です');
  if (arg === '--tmux') {
    if (!args[1]) die('focus: --tmux には target が必要です');
    loc = { backend: 'tmux', target: args[1] };
  } else if (/^T-[0-9]+$/.test(arg)) {
    what = arg;
    loc = locate(arg)[0] ?? null;
  } else {
    what = `session ${arg}`;
    const reg = liveSessions().find(s => s.sessionId === arg);
    if (reg) {
      const threads = reg.entrypoint === 't3-code' && reg.alive ? t3Threads([ts(reg.pid)]) : new Map();
      loc = sessionLocator(reg, threads, t3EnvId());
    }
  }
  if (!loc) {
    err(`claude-task: focus: ${what} の移動先がありません (session が生きていない / tmux でも T3 Code でも動いていない)`);
    process.exit(1);
  }
  if (loc.backend === 'tmux') focusTmux(chomp(jqRaw(loc.target)));
  else out(toJSON({ backend: loc.backend, thread_id: loc.thread_id ?? null, link: loc.link ?? null, web_link: loc.web_link ?? null }, false));
}

// ---------------------------------------------------------------------------
// brief / armed / prs
// ---------------------------------------------------------------------------
// 作業タスクの完走に使う skill を、個人ローカルの設定 (LOCAL_CONFIG の workRunner) から引く。
// rules は上から順に、タスクの dir が rule.dir を含む最初の 1 件を採用する (Plan Group の mapping と同じ照合)。
// org 固有の skill 名を dotfiles に書かず、照合も LLM に任せないために script で決める。設定が無い・壊れている・一致しないときは既定の /work-to-pr
function workRunnerBrief(id) {
  const fallback = '進め方の既定は /work-to-pr (検証 → セルフレビュー → PR 作成 → PR コメント解決 → CI 確認をループで回し、直せるものは直し切って報告する。確認は挟まず、合意が要る場面だけ聞き返す)。';
  let wr;
  try { wr = JSON.parse(fs.readFileSync(LOCAL_CONFIG, 'utf8')).workRunner; } catch { return fallback; }
  const dir = expandHomeStr(ts(taskField(id, 'dir') || ''));
  const rules = Array.isArray(wr?.rules) ? wr.rules : [];
  const hit = rules.find(r => typeof r?.dir === 'string' && r.dir && typeof r?.skill === 'string' && r.skill && dir.includes(r.dir));
  if (!hit) return fallback;
  const notes = [wr.notes, hit.notes].filter(n => typeof n === 'string' && n).join(' ');
  return `進め方: Skill \`${hit.skill}\` で完走する (worktree はタスク起動で用意済みのものを使う。この skill を使えない状況なら /work-to-pr)。${notes ? notes.replace(/[。.\s]*$/, '') + '。' : ''}`;
}

// 担当 session に注入する 1 行 (SessionStart hook が使う)。完了の仕方は種別で変わるため、文面を script で決める
function cmdBrief(id) {
  requireTask(id);
  try {
    const type = taskField(id, 'type'), parent = taskField(id, 'parent');
    let msg = `Task: この session は ${id} (${typeLabel(type)}) を担当 (\`claude-task show ${id}\`)。`;
    switch (type) {
      case 'analysis':
        msg += `まず調べて結論を出す。修正が不要なら \`claude-task done ${id} <問題なし|issue や Slack の URL|plan のパス>\` で閉じる (タスクは done で消えるので、残す結論は先に plan の research-*.md か issue に書く)。修正が要ると分かったら、閉じずにこの session で続ける: \`claude-task set ${id} type=work\` で作業に変え (title が調査のままなら \`title=\` も直す)、Worktree Rule に従って修正し、作業の完了手順 (\`claude-task brief ${id}\`) で閉じる。/hadou で別タスクに積むのは、別 repo の修正・複数タスクに分かれる修正・今はやらない修正だけ (すぐやる分は「起動まで」で積む)`;
        break;
      case 'request':
        msg += `依頼を送ったら \`claude-task set ${id} waiting_on=<相手・依頼先 URL>\`、返答を得たら \`claude-task done ${id} <返答の要旨か URL>\``;
        break;
      case 'schedule': {
        const cron = taskField(id, 'cron'), topic = taskField(id, 'plan_topic');
        msg += `done しない常設のスケジュール (閉じるのは \`claude-task drop ${id}\` だけ)。cron \`${cron || '未設定'}\` で定期実行し続ける。`;
        msg += `状態の正は plan \`research-${topic || '<topic>'}.md\``;
        if (!topic) msg += `(未作成。作業 dir の plan group に frontmatter 付きで作り、\`claude-task set ${id} plan_topic=<topic>\` で紐付ける)`;
        msg += '。節は「現在の状態」(毎回上書き) と「履歴」(変化・判断・申し送りだけを既存の項目へ統合し、長くなれば古い項目を要約して圧縮。実行ごとの経過を書き足さない)。';
        msg += `登録は \`CronCreate\` (cron \`${cron || `<claude-task set ${id} cron=... で先に決める>`}\`、recurring) 1 本で、prompt は「[${id} 定期実行] plan (\`claude-task show ${id}\` の plan_topic の research-*.md) の現在の状態を読み、\`claude-task show ${id}\` の body を実行し、現在の状態を上書き、変化・判断・申し送りだけを履歴へ統合する」。body は毎回 show で読むので、変更しても再登録は要らない。`;
        msg += `登録したら \`claude-task armed ${id} <job_id>\` で記録する。CronCreate は session 内のみ・REPL が idle のときだけ発火し、recurring は 7 日で失効する。失効の対処は session の再起動 (起動時にこの手順で再登録される) で、一覧に「登録 N 日前」が出る。まず今 \`CronList\` と \`claude-task armed ${id}\` で現状を確認してから登録する`;
        break;
      }
      case 'epic':
        msg += `epic の親 session。\`claude-task tree ${id}\` で子と依存を把握し、子は \`/hadou parent: ${id} <依頼文>\` で積み、起動は \`/hadou <n>\` をユーザーに提案する (自分では実装しない)。子がすべて終わったら \`claude-task done ${id}\``;
        break;
      default:
        msg += workRunnerBrief(id);
        msg += `PR を作ったら \`claude-task set ${id} prs=<owner/repo#N>\`、完了したら \`claude-task done ${id}\` (PR 以外の成果物は \`done ${id} <URL>\`)`;
    }
    if (parent) {
      // 親 epic が閉じられてファイルが無いときは、親の案内を省く
      if (isFile(taskFile(parent))) msg += `。親 epic: ${parent}「${taskField(parent, 'title')}」(\`claude-task tree ${parent}\`)。派生タスクは \`/hadou parent: ${parent} ...\` で同じ epic に積む`;
    }
    out(msg);
  } catch (e) { jqFail(e); }
}

// CronCreate の登録は session のメモリにしか無く 7 日で失効するため、いつ・どの session が登録したかをタスクに記録し、
// 再登録 (= session の再起動) の要否 (経過 ARMED_RENEW_DAYS 日以上、または別 session の記録) を script で決める。CronList の実態確認は session 側の仕事
function cmdArmed(id, job) {
  requireTask(id);
  if (taskField(id, 'type') !== 'schedule') die(`armed: ${id} は schedule ではありません`);
  const sess = env.CLAUDE_CODE_SESSION_ID || '';
  if (job) {
    lock();
    const e = epochNow();
    updateTask(id, (t, at) => { t.armed = { job, at, epoch: e, session: sess }; pushLog(t, at, 'armed ' + job); });
    return;
  }
  const a = alt(readTask(id).armed, null);
  const len = a === null ? 0 : typeof a === 'object' ? Object.keys(a).length : cpLen(ts(a));
  if (a === null || len === 0) out('未登録 → 登録が要る');
  else if (!jqEq(a.session, sess)) out(`別 session (${typeof a.session === 'string' ? cpSlice(a.session, 0, 8) : 'null'}) の登録記録 → このセッションには無いので登録が要る`);
  else {
    const days = Math.floor((epochNow() - a.epoch) / 86400);
    out(`job=${ts(a.job)} 登録 ${days} 日前 → ${days >= ARMED_RENEW_DAYS ? '7 日で失効するので session の再起動が要る' : 'OK'}`);
  }
}

// 未完了タスクの PR の状態 (state / merge / CI / 直近 2 コメント) を JSON で出す。判断はチーム運用に依存しない事実だけに限る
// (チーム固有のテスト報告やテスト結果の解釈は読んだ側に任せ、材料として last_comments を渡す)。--close は全 PR merge 済みのタスクを done にする。
// gh はタスク・PR をまたいで並行に呼ぶ
async function cmdPrs(args) {
  let close = false, target = '';
  for (const a of args) {
    if (a === '--close') close = true;
    else if (/^T-[0-9]/.test(a)) target = a;
    else die(`prs: 不明な引数 ${a}`);
  }
  if (target) requireTask(target);
  if (!commandV('gh')) die('prs: gh が必要です');
  const e = await enriched({ repos: 'none' });
  const tasks = e.tasks.filter(t => t.status !== 'done' && t.status !== 'dropped' && (t.prs ?? []).length > 0 && (target === '' || t.id === target));
  const verdict = c => alt(c.conclusion, '') !== '' ? c.conclusion : alt(c.state, '');
  const FAIL = ['FAILURE', 'ERROR', 'TIMED_OUT', 'CANCELLED', 'ACTION_REQUIRED', 'STARTUP_FAILURE'];
  const viewPr = async ref => {
    const h = ref.indexOf('#');
    const repo = h < 0 ? ref : ref.slice(0, h), num = h < 0 ? ref : ref.slice(ref.lastIndexOf('#') + 1);
    // JSON は stdout だけから読む (gh は成功時も stderr に案内文を出すことがある)。読めない PR はその PR の error にして、他の PR は続ける
    const r = await runAsync('gh', ['pr', 'view', num, '--repo', repo, '--json', 'state,url,title,mergedAt,isDraft,statusCheckRollup,comments']);
    if (r.code !== 0) return { ref, error: chomp(r.stderr) || chomp(r.stdout) };
    let pr;
    try { pr = JSON.parse(r.stdout); } catch (e) { return { ref, error: `gh の出力を JSON として読めません: ${e.message}` }; }
    const c = alt(pr.statusCheckRollup, []);
    let ci;
    if (!c.length) ci = 'none';
    else if (c.some(x => FAIL.includes(verdict(x)))) ci = 'fail';
    else if (c.some(x => (alt(x.status, '') !== '' && x.status !== 'COMPLETED') || ['PENDING', 'EXPECTED'].includes(verdict(x)))) ci = 'pending';
    else ci = 'pass';
    return {
      ref, url: pr.url ?? null, title: pr.title ?? null, state: pr.state ?? null, merged: !isNull(pr.mergedAt), draft: pr.isDraft ?? null, ci,
      last_comments: alt(pr.comments, []).slice(-2).map(m => ({
        author: alt(m.author?.login, ''), at: m.createdAt ?? null, body: typeof m.body === 'string' ? cpSlice(m.body, 0, 1500) : null,
      })),
    };
  };
  const result = await Promise.all(tasks.map(async t => {
    const prs = await Promise.all(words(t.prs.map(jqRaw)).map(viewPr));
    return { id: t.id, title: t.title, session_name: t.session_name, live: t.live, all_merged: prs.every(p => p.merged === true), prs };
  }));
  if (close) {
    for (const t of result.filter(x => x.all_merged)) {
      // done の出力 (片付け結果) は stderr に回し、stdout は JSON だけにする
      await cmdFinish(t.id, 'done', ['PR merged'], STDERR);
      t.closed = true;
    }
  }
  out(toJSON(result));
}

function idOfSession(sid) {
  const c = sortBy(loadTasks().filter(t => jqEq(t.session_id ?? null, sid)), t => t.created ?? null);
  const id = c.length ? alt(c.at(-1).id, null) : null;
  return isNull(id) ? '' : jqRaw(id);
}

// ---------------------------------------------------------------------------
// done / drop
// ---------------------------------------------------------------------------
// done / drop 時の片付け。タスクの repo ルートで delete_git_merged_branch.sh を実行し、merge 済み branch と
// その worktree を消す (未 merge・変更ありの worktree は残る)。呼び出し元の cwd が worktree 内だと自分の cwd を
// 消してしまうため、その場合は実行せず ExitWorktree を促す
async function cleanupMerged(dir, o) {
  if (!dir) return;
  const root = await repoRootOfDir(dir);
  if (!root) return;
  const pwd = env.PWD || process.cwd();
  if (/\/\.claude\/worktrees\/./s.test(pwd) || pwd.includes('/.claude/worktrees/')) {
    say(o, `片付けは未実行 (cwd が worktree 内): ExitWorktree (action: keep) で抜けてから cd ${foldHome(root)} && delete_git_merged_branch.sh`);
    return;
  }
  say(o, `片付け: ${foldHome(root)} で delete_git_merged_branch.sh`);
  const r = spawnSync(`${BIN_DIR}/delete_git_merged_branch.sh`, [], { cwd: root, stdio: ['inherit', o.fd, 2] });
  if (r.error || r.status !== 0) err('claude-task: warning: delete_git_merged_branch.sh が失敗しました');
}

// タスクのファイルを消し、closed/ に最小限だけ残す (呼び出し側でロック済みであること)。
// body・log・result は残さない (容量の大半で、どの表示からも参照しない)。古い記録はここで消す
function closeTask(id, to) {
  fs.mkdirSync(`${CLOSED_DIR}/by-session`, { recursive: true });
  const t = readTask(id);
  const g = k => t[k] ?? null;
  const rec = { id: g('id'), title: g('title'), type: g('type'), status: to, parent: g('parent'), priority: g('priority'),
    blocked_by: g('blocked_by'), prs: g('prs'), session_id: g('session_id'), session_name: g('session_name'), dir: g('dir'), closed: now() };
  writeJson(closedFile(id), rec);
  const sid = chomp(jqRaw(rec.session_id));
  if (sid) fs.writeFileSync(`${CLOSED_DIR}/by-session/${sid}`, `${id}\n`);
  fs.rmSync(taskFile(id), { force: true });
  // find -mtime +7 と同じ (経過日数の切り捨てが 7 を超えるもの)
  const limit = Date.now();
  const walk = d => {
    let ents;
    try { ents = fs.readdirSync(d, { withFileTypes: true }); } catch { return; }
    for (const e of ents) {
      const p = `${d}/${e.name}`;
      if (e.isDirectory()) walk(p);
      else if (e.isFile()) {
        try { if (Math.floor((limit - fs.lstatSync(p).mtimeMs) / 86400000) > CLOSED_KEEP_DAYS) fs.rmSync(p); } catch { /* 無視 */ }
      }
    }
  };
  walk(CLOSED_DIR);
}

async function cmdFinish(id, to, args, o = STDOUT) {
  requireTask(id);
  let result = args.join(' ');
  const t = readTask(id);
  const type = field(t, 'type');
  if (!result) result = field(t, 'result');
  if (to === 'done') {
    switch (type) {
      case 'schedule':
        die(`done: schedule は完了しません。不要になったら claude-task drop ${id}`);
        break;
      case 'analysis':
        if (!result) die(`done: 分析は結論が必須です (claude-task done ${id} <問題なし|issue や Slack の URL|plan のパス>)`);
        // タスクは done で消えるため、長い結論をここにだけ書くと失われる。置き場所 (URL か plan) を示していなければ拒否する
        if (cpLen(result) > RESULT_INLINE_MAX && !/https?:\/\/|(plan|feature|research)-[A-Za-z0-9._-]+\.md/.test(result)) {
          die(`done: 結論が長い (${RESULT_INLINE_MAX} 字超) のに置き場所がありません。タスクは done で消えるので、結論を plan (research-<topic>.md) か issue に書き、その URL かパスを添えて done し直す`);
        }
        break;
      case 'epic': {
        const e = await enriched({ repos: 'none' });
        const open = e.tasks.filter(x => x.id === id).map(x => x.kids_open.join(',')).join('\n');
        if (open) die(`done: 未完了の子があります (${open})。終えるか drop してから done する`);
        break;
      }
      case 'work':
        if (!result && (t.prs ?? []).length === 0) err(`claude-task: warning: ${id} に prs も result もありません (PR 以外の成果物なら claude-task done ${id} <URL>)`);
        break;
    }
  }
  const dir = field(t, 'dir'), parent = field(t, 'parent'), title = field(t, 'title');
  const prs = chomp((t.prs ?? []).map(x => isNull(x) ? '' : ts(x)).join(','));
  lock();
  // 閉じたタスクは一覧に残さない (件数とともに読み込みが増え続けるため)。epic の進捗用に、親へ閉じた数だけ足す
  if (parent && isFile(taskFile(parent))) updateTask(parent, p => { p.kids_done = alt(p.kids_done, 0) + 1; });
  closeTask(id, to);
  unlock();
  await cleanupMerged(dir, o);
  const after = await enriched({ repos: 'none' });
  const unblocked = nextOf(after).filter(x => (x.blocked_by ?? []).some(b => jqEq(b, id))).map(x => `  ${ts(x.id)} ${ts(x.title)}`);
  let epicDone = [];
  if (parent && isFile(taskFile(parent))) {
    epicDone = after.tasks.filter(x => x.id === parent && x.kids_open.length === 0).map(x => `  ${ts(x.id)} ${ts(x.title)} (claude-task done ${ts(x.id)})`);
  }
  say(o, `${id} -> ${to} (削除): ${title}`);
  if (prs) say(o, `  prs: ${prs}`);
  if (result) say(o, `  result: ${result}`);
  if (unblocked.length) { say(o, '起動可能になったタスク:'); say(o, unblocked.join('\n')); }
  if (epicDone.length) { say(o, '子がすべて終わった epic (done 候補):'); say(o, epicDone.join('\n')); }
}

// 起動可能リスト (queued かつ未ブロックかつ日付ゲート外)。done / drop 後に新たに起動可能になったタスクの表示に使う
function nextOf(e) {
  return sortBy(e.tasks.filter(t => t.status === 'queued' && t.type !== 'epic' && t.type !== 'schedule' && t.blocking.length === 0 && t.gate === ''),
    t => [t.priority, t.created]);
}

// ---------------------------------------------------------------------------
// 一覧の各表示
// ---------------------------------------------------------------------------
// Slack 報告用 (mrkdwn)。Slack は Markdown 表を描画しないため箇条書きにする。
// 優先度 (epic の子は epic の優先度) ごとに見出しを切り、その中を概要 (summary = 機能) ごとの段落にする。段落の見出しは「お客さん名: 概要」
// (お客さん名は段落内のタスクの customer を「・」で分解・重複除去してから「・」で連ねる)。番号・session・状態は出さない (報告相手には意味がない)。
// 段落が 2 件以上のタスクを持つか、段落外のタスクを待つときだけ、タスク名を依存順に並べる
// (段落内で待っているタスクは最初の待ち先の下に「↳」で字下げ、2 件目以降の待ち先と段落外の待ち先は「(「…」の後)」を添える)。
// customer 空は「未確認」、summary 空は title。タスク外 session は出さない。
// 日付ゲート中 (開始待ち / 保留中) のタスクは優先度の段から外し、末尾の「保留」の段に同じ段落形式で、タスクごとに日付を添えて並べる
// (保留期限が到来したものはゲートが外れたものとして通常の段に戻る)
function slackView(e) {
  const esc = v => ts(v).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/\n/g, ' ');
  const corder = c => c === '全体' ? 0 : c === '未確認' ? 2 : 1;
  const paraHead = g => sortBy(unique(g.flatMap(x => jqSplit(x.customer, '・').filter(c => c !== ''))), c => [corder(c), c])
    .map(esc).join('・') + ': *' + esc(g[0].summary) + '*';
  const titles = titlesOf(e.tasks);
  const byid = new Map(e.tasks.map(t => [t.id, t]));
  // epic の子は epic 単位 (見出しは epic の summary、無ければ epic の title。お客さん名は epic のものを優先し、空なら子のもの)。
  // epic 自身は行に出さず、epic に属さないタスクは従来どおり summary 単位
  // 見出し (優先度の段) は epic の priority で決め、epic に属さないタスクは自分の priority で決める (gprio)。子の priority は段落内の並びにだけ使う。
  // inbox (dir 未定) は未振り分けなので報告に出さない。表示するタスクが 0 件の段・段落は見出しも出さない
  const all = e.tasks.filter(t => !['done', 'dropped', 'inbox'].includes(t.status) && t.type !== 'epic' && t.type !== 'schedule').map(t => {
    const ep = byid.get(t.parent) ?? null;
    return {
      id: t.id, title: t.title, priority: t.priority, created: t.created ?? null, blocking: t.blocking, gate: t.gate, gate_note: t.gate_note,
      gdate: t.gate === 'start' ? t.start_on : t.hold_until,
      gprio: ep ? ep.priority : t.priority,
      customer: alt(ep?.customer, '') !== '' ? ep.customer : alt(t.customer, '') !== '' ? t.customer : '未確認',
      summary: ep ? (alt(ep.summary, '') !== '' ? ep.summary : ep.title) : (alt(t.summary, '') === '' ? t.title : t.summary),
      key: ep ? 'E:' + s0(ep.id) : (alt(t.summary, '') === '' ? 'S:' + s0(t.title) : 'S:' + s0(t.summary)),
    };
  });
  const held = x => x.gate === 'start' || x.gate === 'hold';
  // 優先度 4 (その他) は段落に展開せず「4 その他 N件」に畳む (epic は子の数に関わらず 1 件、epic に属さないタスクは 1 タスク 1 件)。
  // 保留 (日付ゲート中) は優先度を問わず保留の段に出す
  const liveRows = all.filter(x => !held(x) && cmp(x.gprio, 3) <= 0);
  const others = unique(all.filter(x => !held(x) && cmp(x.gprio, 3) > 0).map(x => x.key.startsWith('E:') ? x.key : x.id)).length;
  const heldRows = all.filter(held);
  if (liveRows.length + heldRows.length + others === 0) return ['(タスクなし)'];
  const lines = [];
  for (const grp of groupBy(liveRows, x => x.gprio)) {
    lines.push(`*${plabel(grp[0].gprio)}*`);
    // 「全体」だけの段落を先頭、「未確認」だけの段落を末尾、ほかは最初のタスクの作成順
    const paras = sortBy(groupBy(grp, x => x.key), p => [minOf(p.map(x => corder(x.customer))), minOf(p.map(x => x.created))]);
    for (const para of paras) {
      const g = sortBy(para, x => [x.priority, x.created]);
      const ids = g.map(x => x.id);
      // 段落内の待ち先 (最初の 1 件) の下に置く。段落内に待ち先が無いものが根
      const parentOf = x => x.blocking.find(b => ids.some(i => jqEq(i, b))) ?? null;
      // 字下げで表せない待ち先 (段落外、または段落内の 2 件目以降) は注記で出す
      const outer = x => { const p = parentOf(x); return x.blocking.filter(b => !jqEq(b, p)).map(b => '「' + esc(titleOr(titles, b)) + '」'); };
      const line = (x, d) => (d === 0 ? '• ' : '    '.repeat(d) + '↳ ') + esc(x.title)
        + (outer(x).length ? ' (' + outer(x).join('・') + ' の後)' : '');
      const tree = (x, d) => [line(x, d), ...g.filter(y => jqEq(parentOf(y), x.id)).flatMap(y => tree(y, d + 1))];
      lines.push(paraHead(g));
      if (g.length > 1 || outer(g[0]).length > 0) lines.push(...g.filter(x => parentOf(x) === null).flatMap(x => tree(x, 0)));
      lines.push('');
    }
  }
  if (others > 0) lines.push(`*${plabel(4)}* ${others}件`, '');
  // 保留の段: 段落は日付の早い順、段落内も日付順。依存の字下げはせず、タスクごとに「(M/D から)」「(M/D まで保留)」を添える
  if (heldRows.length) {
    lines.push('*保留*');
    for (const para of sortBy(groupBy(heldRows, x => x.key), p => minOf(p.map(x => x.gdate)))) {
      const g = sortBy(para, x => [x.gdate, x.created]);
      lines.push(paraHead(g), ...g.map(x => '• ' + esc(x.title) + ' (' + esc(x.gate_note) + ')'), '');
    }
  }
  return lines;
}

// session の最後の assistant 発言 (テキストを含むもの) の時刻を ISO 8601 (UTC・ミリ秒) で返す。無ければ ''。
// transcript は <projects>/<cwd の英数字以外を - にしたもの>/<session_id>.jsonl。cwd で見つからなければ projects を総当たりで探す。
// 長い session でも重くならないよう、末尾の一定バイトだけ読む (見つからなければ 1 度だけ範囲を広げる)
function lastResponseOf(sid, cwd) {
  const proj = `${CLAUDE_DIR}/projects`;
  const cacheDir = `${TASKS_DIR}/.cache/last-response`;
  let f = cwd ? `${proj}/${projectSlug(cwd)}/${sid}.jsonl` : '';
  if (!f || !isFile(f)) {
    const d = projDirs().find(x => isFile(`${proj}/${x}/${sid}.jsonl`));
    f = d ? `${proj}/${d}/${sid}.jsonl` : '';
  }
  if (!f) return '';
  // transcript は追記のみなので、サイズが変わっていなければ前回の結果を使う (3 秒ごとの ls --board-json を軽く保つ)。
  // キャッシュは bash 版と同じ置き場・形式 ("<size>\t<ts>")
  const size = fs.statSync(f).size;
  try {
    const line = fs.readFileSync(`${cacheDir}/${sid}`, 'utf8').split('\n')[0];
    const tab = line.indexOf('\t');
    const csize = tab < 0 ? line : line.slice(0, tab), cts = tab < 0 ? '' : line.slice(tab + 1).replace(/\t+$/, '');
    if (csize === String(size)) return cts;
  } catch { /* キャッシュ無し */ }
  let tsv = '';
  for (const n of [262144, 4194304]) {
    tsv = lastAssistantTs(f, size, n);
    if (tsv || size <= n) break;
  }
  try {
    fs.mkdirSync(cacheDir, { recursive: true });
    fs.writeFileSync(`${cacheDir}/${sid}.${process.pid}`, `${size}\t${tsv}\n`);
    fs.renameSync(`${cacheDir}/${sid}.${process.pid}`, `${cacheDir}/${sid}`);
  } catch { /* 書けなくても結果は返す */ }
  return tsv;
}
// 末尾 n バイトの各行のうち、テキストを含む assistant 発言の最後の timestamp。先頭の欠けた行は parse に失敗して落ちる
function lastAssistantTs(f, size, n) {
  const len = Math.min(n, size);
  const buf = Buffer.alloc(len);
  const fd = fs.openSync(f, 'r');
  try { fs.readSync(fd, buf, 0, len, size - len); } finally { fs.closeSync(fd); }
  const nonWs = new RegExp(`[^${WS}]`);
  const obj = v => v === null || (typeof v === 'object' && !Array.isArray(v));
  let last = '';
  for (const line of buf.toString('utf8').split('\n')) {
    if (!line.includes('"assistant"')) continue;
    let v;
    try { v = JSON.parse(line); } catch { continue; }
    // jq は object 以外を index するとそこで止まる (以降の行を読まない)
    if (!obj(v)) break;
    const m = v?.message ?? null;
    if (!obj(m)) break;
    if (m?.role !== 'assistant' || !Array.isArray(m.content)) continue;
    let hit = false, stop = false;
    for (const c of m.content) {
      if (!obj(c)) { stop = true; break; }
      if (c?.type !== 'text') continue;
      const tx = alt(c.text, '');
      if (typeof tx !== 'string') { stop = true; break; }
      if (nonWs.test(tx)) { hit = true; break; }
    }
    if (stop) break;
    if (!hit || typeof v.timestamp !== 'string') continue;
    last = /Z$/.test(v.timestamp) && !v.timestamp.includes('.') ? v.timestamp.replace(/Z$/, '.000Z') : v.timestamp;
  }
  return last;
}

// 生きた session の最後の応答時刻 (Map session_id → ts)
function boardResponses(e, all) {
  const pairs = [
    ...e.tasks.filter(t => t.session_id !== '' && t.session_alive).map(t => [t.session_id, t.session_cwd]),
    ...[...e.untracked, ...e.finished].filter(s => s.alive && (all || s.locator !== null)).map(s => [s.sessionId, alt(s.cwd, '')]),
  ];
  const resp = new Map();
  const seen = new Set();
  for (const [sid, cwd] of sortBy(pairs, p => p[0])) {
    if (seen.has(sid)) continue;
    seen.add(sid);
    if (!sid) continue;
    const r = lastResponseOf(sid, cwd);
    if (r) resp.set(sid, r);
  }
  return resp;
}

// 一覧のビューモデル (--board-json)。GUI と --board (Markdown) はこれを描くだけで、区分・並び・状態ラベル・補足・起動可否はここで決める。
//   structure: 「構造全体」。1 層目は区分 (タスク外 / 完了済みタスクの session / 優先度 1〜4 / 保留 / スケジュール)、2 層目は epic とタスク、epic の下に子 (depth 1)。
//     epic の子は epic の区分に入る (区分は epic 自身の priority。epic に属さないタスクは自分の priority)。日付ゲート中は保留 (session が生きている running は除く)。
//     完了済みタスクの session は元の位置に戻す (親が未完了の epic ならその子、無ければ priority の区分、どちらも無ければ専用の区分)。
//     区分内は「最後の応答が新しい session を持つ行」が先 (epic は子を含めた最大で並べ、子も同じ順)。session を持たない行は番号順
//   sessions: 生きた session だけを平らに、最後の応答が新しい順に (同順位は structure の出現順)
//   state: タスクは state の状態ラベル、タスク外・完了済みの session は返事待ち / 実行中
// e は開いたタスクだけの enriched
function boardModel(e, all, resp) {
  const open = e.tasks;
  const titles = titlesOf(open);
  const epicIds = open.filter(t => t.type === 'epic').map(t => t.id);
  const inEpics = p => epicIds.some(x => jqEq(x, p));
  const num = t => { const s = cpSlice(t.id, 2); return /^[0-9]+$/.test(s) ? Number(s) : 0; };
  const locname = x => x.group !== '' && x.group !== x.repo ? x.group + '/' + x.repo : x.repo;
  const okey = r => [r.has_session ? 1 : 0, r.last_response];
  const unt = e.untracked.filter(s => all || s.locator !== null);
  const fin = e.finished.filter(s => all || s.locator !== null);
  const tlive = t => t.status === 'running' && LIVE_ON.includes(t.live);
  const finish = r => {
    const hs = r.session_id !== '' && !!r.alive;
    return { ...r, launchable: r.task !== '' && r.locator === null && !hs && ['queued', 'inbox', 'running', 'waiting'].includes(r.status),
      has_session: hs, last_response: hs ? alt(resp.get(r.session_id), '') : '' };
  };
  const trow = t => {
    const sub = [];
    if (t.session_name !== '') sub.push(s0(t.session_name));
    if (t.repo !== '') sub.push(locname(t));
    if (t.type === 'epic') { const [d, n] = kidsProgress(t); sub.push(`子 ${ts(d)}/${ts(n)}`); }
    if (t.type === 'schedule') sub.push('⏰ ' + s0(t.cron));
    else if (gated(t)) sub.push('⏸ ' + t.gate_note);
    else if (t.blocking.length) sub.push('⛔ ' + t.blocking.map(b => s0(titleOr(titles, b))).join('・') + ' 待ち');
    else if (t.status === 'waiting' && t.waiting_on !== '') sub.push('📨 ' + s0(t.waiting_on) + ' 待ち');
    return finish({
      key: t.id, task: t.id, title: t.title, sub: sub.join(' · '),
      priority: t.priority, kind: t.type, live: t.status === 'running' ? t.live : '', status: t.status,
      state: stateOf(t, titles)[1],
      depth: t.type !== 'epic' && inEpics(t.parent) ? 1 : 0, parent: t.parent,
      has_kids: t.kids.length > 0, last_kid: false, open: false,
      session_id: alt(t.session_id, ''), locator: alt(t.locator, null), prs: alt(t.prs, []), alive: alt(t.session_alive, false),
    });
  };
  const finrow = (s, d) => finish({
    key: 'f-' + s0(s.sessionId), task: '', title: `✔ ${ts(s.task)} ${ts(s.task_title)}`,
    sub: [s.name, locname(s)].filter(x => x !== '').join(' · ') + ' · 完了済み (session 終了してよい)',
    priority: 0, kind: 'session', live: s.status, status: '', state: sessionState(s), depth: d, parent: alt(s.parent, ''),
    has_kids: false, last_kid: false, open: false, session_id: s.sessionId, locator: alt(s.locator, null), prs: [], alive: alt(s.alive, false),
  });
  const urow = s => finish({
    key: 'u-' + s0(s.sessionId), task: '', title: s.name === '' ? cpSlice(s.sessionId, 0, 8) : s.name, sub: [locname(s)].filter(x => x !== '').join(''),
    priority: 0, kind: 'session', live: s.status, status: '', state: sessionState(s), depth: 0, parent: '',
    has_kids: false, last_kid: false, open: false, session_id: s.sessionId, locator: alt(s.locator, null), prs: [], alive: alt(s.alive, false),
  });
  const kidsof = ep => sortBy(open.filter(t => jqEq(t.parent, ep.id)), t => [tlive(t) ? 0 : t.blocking.length === 0 ? 1 : 2, t.priority, num(t)]);
  // byDate: 保留の段用。期限到来を先頭に、あとは日付 (開始日 / 保留期限) の早い順
  const rows = (items, byDate) => {
    const sorted = byDate
      ? sortBy(items, t => [t.gate === 'due' ? 0 : 1, t.gate === 'start' ? t.start_on : t.hold_until, num(t)])
      : sortBy(items, t => [tlive(t) || kidsof(t).some(tlive) ? 0 : 1, num(t)]);
    return sorted.flatMap(u => {
      if (u.type !== 'epic') return [trow(u)];
      const k = kidsof(u);
      const kr = [...k.map(trow), ...fin.filter(f => jqEq(f.parent, u.id) && inEpics(f.parent)).map(f => finrow(f, 1))];
      if (kr.length) kr[kr.length - 1].last_kid = true;
      const root = trow(u);
      root.open = tlive(u) || k.some(tlive);
      return [root, ...kr];
    });
  };
  const orderSection = rs => {
    const groups = [];
    for (const r of rs) {
      const last = groups.at(-1);
      if (r.depth > 0 && last && last[0].kind === 'epic' && jqEq(last[0].key, r.parent)) last.push(r);
      else groups.push([r]);
    }
    return sdesc(groups, g => maxOf(g.map(okey))).flatMap(g => {
      if (g.length <= 1) return g;
      const ch = sdesc(g.slice(1), okey).map(x => ({ ...x, last_kid: false }));
      ch[ch.length - 1].last_kid = true;
      return [{ ...g[0], has_kids: true, open: !!(g[0].has_session || ch[0].has_session) }, ...ch];
    });
  };
  const units = open.filter(t => t.type !== 'schedule' && (t.type === 'epic' || !inEpics(t.parent)));
  const finFree = fin.filter(f => !inEpics(f.parent));
  const fprio = f => alt(f.priority, 0);
  const secs = [
    { title: 'タスク外', collapsed: false, rows: unt.map(urow) },
    { title: '完了済みタスクの session (終了してよい)', collapsed: true,
      rows: finFree.filter(f => cmp(fprio(f), 1) < 0 || cmp(fprio(f), 4) > 0).map(f => finrow(f, 0)) },
    ...[1, 2, 3, 4].map(p => ({ title: plabel(p), collapsed: false,
      rows: [...rows(units.filter(t => !gated(t) && jqEq(t.priority, p)), false), ...finFree.filter(f => jqEq(fprio(f), p)).map(f => finrow(f, 0))] })),
    { title: '保留 (日付待ち)', collapsed: true, rows: rows(units.filter(gated), true) },
    { title: 'スケジュール (起動している間 実行し続ける)', collapsed: false, rows: rows(open.filter(t => t.type === 'schedule'), false) },
  ].filter(s => s.rows.length > 0);
  const seen = new Set();
  const sessions = sdesc(secs.flatMap(s => s.rows).filter(r => r.has_session && (all || r.locator !== null))
    .filter(r => { const k = toJSON(r.session_id, false); if (seen.has(k)) return false; seen.add(k); return true; })
    .map(r => ({ ...r, depth: 0, parent: '', has_kids: false, last_kid: false })), okey);
  const structure = secs.map(s => ({ ...s, rows: orderSection(s.rows) }));
  const strip = r => { const { alive: _a, has_session: _h, ...rest } = r; return rest; };
  return {
    today: e.today,
    structure: structure.map(s => ({ ...s, rows: s.rows.map(strip) })),
    sessions: sessions.map(strip),
  };
}

// --board: ビューモデルの Markdown。T3 Code の thread の返信にそのまま貼る (T3 は Markdown のリンクだけが移動に使える)。
// 行 = 状態ラベル・タスク番号・タイトル (locator が T3 ならリンク)・補足 (長ければ省く)・tmux の印・起動できる行は /hadou <n>。
// 畳む区分は見出しに件数だけ (--expand で展開)。epic の子は入れ子の箇条書き。
function boardMd(model, expand) {
  const esc = v => ts(v).replace(new RegExp(`[${WS}]*\\n[${WS}]*`, 'g'), ' ').replace(/[\\[\]|`<>]/g, '\\$&');
  const short = s => cpLen(s) > 40 ? cpSlice(s, 0, 39) + '…' : s;
  const link = r => {
    const t = esc(r.title);
    return alt(r.locator?.backend, '') === 't3' && alt(r.locator?.link, '') !== '' ? `[${t}](${r.locator.link})` : t;
  };
  // 補足の先頭がタイトルと同じ (session 名が作業名と同じ) なら省く
  const subtext = r => r.sub === r.title ? '' : ltrim(r.sub, s0(r.title) + ' · ');
  const mline = r => '**' + esc(r.state) + '** ' + (r.task !== '' ? r.task + ' ' : '') + link(r)
    + (subtext(r) !== '' ? ' — ' + esc(short(subtext(r))) : '')
    + (alt(r.locator?.backend, '') === 'tmux' ? ' `tmux`' : '')
    + (r.launchable ? ' `/hadou ' + ltrim(r.task, 'T-') + '`' : '');
  const lines = ['## 起動済み session'];
  if (!model.sessions.length) lines.push('(なし)');
  else lines.push(...model.sessions.map(r => '- ' + mline(r)));
  lines.push('', '## 構造全体');
  if (!model.structure.length) lines.push('(タスクなし)');
  for (const s of model.structure) {
    const fold = s.collapsed && !expand;
    lines.push(`### ${s.title} · ${s.rows.filter(r => r.depth === 0).length}件` + (fold ? ' (畳み)' : ''));
    if (!fold) lines.push(...s.rows.map(r => (r.depth > 0 ? '  ' : '') + '- ' + mline(r)));
    lines.push('');
  }
  return lines;
}

// epic の依存ツリー。子を、epic 内の最初の待ち先の下に字下げして並べる
// (slack の段落と同じ規則。2 件目以降の待ち先と epic 外の待ち先は「(「…」の後)」)。epic 省略時は未完了の全 epic
async function cmdTree(target) {
  if (target) {
    requireTask(target);
    if (taskField(target, 'type') !== 'epic') die(`tree: ${target} は epic ではありません`);
  }
  const e = await enriched({ repos: 'none' });
  const titles = titlesOf(e.tasks);
  const epics = e.tasks.filter(t => t.type === 'epic' && (target ? t.id === target : t.status !== 'done' && t.status !== 'dropped'));
  if (!epics.length) { out('(epic なし)'); return; }
  const lines = [];
  for (const ep of epics) {
    const g = sortBy(e.tasks.filter(t => jqEq(t.parent, ep.id)), t => t.created ?? null);
    const ids = g.map(t => t.id);
    const bb = t => t.blocked_by ?? [];
    const parentOf = t => bb(t).find(b => ids.some(i => jqEq(i, b))) ?? null;
    const outer = t => { const p = parentOf(t); return bb(t).filter(b => !jqEq(b, p)).map(b => '「' + s0(titleOr(titles, b)) + '」'); };
    const line = (t, d) => {
      const st = stateOf(t, titles);
      return (d === 0 ? '  • ' : '  ' + '    '.repeat(d) + '↳ ') + `${ts(t.id)} ${ts(tlabel(t.type))} ${ts(t.title)}`
        + (outer(t).length ? ' (' + outer(t).join('・') + ' の後)' : '')
        + ' — ' + st[1] + (st[2] !== '' && st[1] !== 'ブロック中' ? ' (' + st[2] + ')' : '');
    };
    const tree = (t, d) => [line(t, d), ...g.filter(y => jqEq(parentOf(y), t.id)).flatMap(y => tree(y, d + 1))];
    lines.push(`${ts(ep.id)} ${ts(tlabel(ep.type))} ${ts(ep.title)}${rel(ep, titles)} — ${stateOf(ep, titles)[1]}`);
    if (!g.length) lines.push(`  (子なし: /hadou parent: ${ts(ep.id)} <依頼文> で積む)`);
    else lines.push(...g.filter(t => parentOf(t) === null).flatMap(t => tree(t, 0)));
    lines.push('');
  }
  out(lines.join('\n'));
}

// 1 タスクを 1 行で表示 (ls --board の 1 行と同じ状態判定)。<id> は T-<n> か session_id。statusLine から使う
// session_id に紐付くタスクが無ければ何も出さず false
async function cmdLine(arg) {
  let id = arg;
  if (!/^T-[0-9]+$/.test(id)) {
    const sid = id;
    id = idOfSession(sid);
    // 未完了に無ければ、閉じたタスクを索引から引く (全件は読まない)
    if (!id) { try { id = chomp(fs.readFileSync(`${CLOSED_DIR}/by-session/${sid}`, 'utf8')); } catch { id = ''; } }
    if (!id) return false;
  }
  if (!isFile(taskFile(id)) && isFile(closedFile(id))) {
    const c = readJson(closedFile(id));
    out(`${ts(c.id)} ${ts(tlabel(c.type))} ${ts(c.title)} │ ${c.status === 'done' ? '完了' : '取り下げ'}`);
    return true;
  }
  requireTask(id);
  const e = await enriched({ repos: taskField(id, 'dir') || 'all' });
  const titles = titlesOf(e.tasks);
  const t = e.tasks.find(x => x.id === id);
  if (t) {
    const st = stateOf(t, titles);
    out(`${ts(t.id)} ${ts(tlabel(t.type))} ${ts(t.title)}${where(t)}${rel(t, titles)} │ ${st[1]}${st[2] !== '' ? ' (' + st[2] + ')' : ''}`);
  }
  return true;
}

// statusLine 用。stdin の JSON (session_id / session_name) を読み、紐付くタスクを 1 行で出す。
// タスク外 session は session 名を出す
async function cmdStatusline() {
  let input = '';
  try { input = fs.readFileSync(0, 'utf8'); } catch { input = ''; }
  const vals = parseJsonStream(chomp(input));
  const pick = k => vals.filter(v => v && typeof v === 'object' && !Array.isArray(v) && alt(v[k], null) !== null).map(v => jqRaw(v[k])).join('\n');
  const sid = pick('session_id'), name = pick('session_name');
  if (!sid || !(await cmdLine(sid))) out(`${name ? name + ' │ ' : ''}(タスク外)`);
}

function lsTable(e) {
  const titles = titlesOf(e.tasks);
  // 1 行 = [タスク, 優先度, 種別, session, 概要, 補足]。補足 (ブロック先 / 依頼先) は最終列なので揃えない
  const row = t => [t.id, plabel(t.priority), tlabel(t.type), t.session_name !== '' ? t.session_name : '-',
    s0(t.title) + where(t) + rel(t, titles),
    gated(t) ? '⏸ ' + t.gate_note
      : t.type === 'schedule' ? '⏰ ' + s0(t.cron)
        : t.blocking.length ? '⛔ ' + t.blocking.map(b => '「' + s0(titleOr(titles, b)) + '」').join('・') + ' 待ち'
          : t.status === 'waiting' && t.waiting_on !== '' ? '📨 ' + s0(t.waiting_on) + ' 待ち' : ''];
  const sname = s => s.name !== '' ? s.name : cpSlice(s.sessionId, 0, 8);
  const urow = s => ['-', '-', '-', sname(s), '(タスク外)' + where(s), s.status];
  const frow = s => [s.task, '-', '-', sname(s), '(完了済みの session)' + where(s), s.status];
  const pc = t => [t.priority, t.created ?? null];
  const exitedOrNone = t => t.live === 'exited' || t.live === '';
  // [.live] | inside([...]) は部分文字列での包含 (jq の contains)
  const insideLive = t => ['idle', 'waiting', 'exited', ''].some(x => x.includes(t.live));
  // 日付ゲート中のタスク (h) は通常のセクションから外し、専用のセクションに出す (session が生きている running は通常どおり)
  const tl = e.tasks.filter(t => !gated(t) && t.type !== 'schedule');
  const h = e.tasks.filter(gated);
  const sections = [
    ['保留期限到来 (要判断: 催促する / done / hold_until= で延ばす)', sortBy(h.filter(t => t.gate === 'due'), t => [t.hold_until, t.priority]).map(row)],
    ['返事待ち (idle/waiting)', sortBy(tl.filter(t => t.status === 'running' && (t.live === 'idle' || t.live === 'waiting')), pc).map(row)],
    ['実行中 (busy)', sortBy(tl.filter(t => t.status === 'running' && !insideLive(t)), pc).map(row)],
    ['要確認 (session 終了済み / 未紐付けの running)', tl.filter(t => t.status === 'running' && exitedOrNone(t) && t.blocking.length === 0).map(row)],
    ['依頼中 (相手待ち)', sortBy(tl.filter(t => t.status === 'waiting'), pc).map(row)],
    ['起動可能', sortBy(tl.filter(t => t.status === 'queued' && t.type !== 'epic' && cmp(t.priority, 4) < 0 && t.blocking.length === 0), pc).map(row)],
    ['epic (親 session 未起動。/hadou <n> で振り分け・進捗の親 session を起動)', sortBy(tl.filter(t => t.status === 'queued' && t.type === 'epic' && t.blocking.length === 0), pc).map(row)],
    ['保留 (4 その他。着手するなら目標へ格上げ)', sortBy(tl.filter(t => t.status === 'queued' && t.type !== 'epic' && t.priority === 4 && t.blocking.length === 0), t => t.created ?? null).map(row)],
    ['ブロック中', sortBy(tl.filter(t => t.blocking.length > 0 && (t.status === 'queued' || t.status === 'inbox' || (t.status === 'running' && exitedOrNone(t)))), pc).map(row)],
    ['inbox (dir 未定)', sortBy(tl.filter(t => t.status === 'inbox' && t.blocking.length === 0), pc).map(row)],
    ['開始待ち (start_on 前。完全停止)', sortBy(h.filter(t => t.gate === 'start'), t => [t.start_on, t.priority]).map(row)],
    ['保留中 (hold_until まで。催促しない)', sortBy(h.filter(t => t.gate === 'hold'), t => [t.hold_until, t.priority]).map(row)],
    ['スケジュール (done しない常設。session を起動している間 CronCreate で実行。不要になったら drop)', sortBy(e.tasks.filter(t => t.type === 'schedule'), pc).map(row)],
    ['完了', tl.filter(t => t.status === 'done').map(row)],
    ['取り下げ', tl.filter(t => t.status === 'dropped').map(row)],
    ['完了済みタスクの session (終了してよい)', e.finished.map(frow)],
    ['タスク外 session — claude-task adopt <name> で取り込み', e.untracked.map(urow)],
  ].filter(s => s[1].length > 0);
  if (!sections.length) return ['(タスクなし)'];
  // 全セクション共通の列幅 (先頭 5 列。見出し行も含める)
  const header = ['タスク', '優先度', '種別', 'session', '概要', ''];
  const rowsAll = [header, ...sections.flatMap(s => s[1])];
  const w = [0, 1, 2, 3, 4].map(i => Math.max(...rowsAll.map(r => dwidth(ts(r[i])))));
  const trail = new RegExp(`[${WS}]+$`);
  const fmt = r => [...[0, 1, 2, 3, 4].map(i => pad(ts(r[i]), w[i])), ts(r[5])].join('  ').replace(trail, '');
  const lines = [];
  for (const [title, rs] of sections) {
    lines.push(`■ ${title} (${rs.length})`, '  ' + fmt(header), ...rs.map(r => '  ' + fmt(r)), '');
  }
  return lines;
}

async function cmdLs(args) {
  let all = false, json = false, slack = false, board = false, boardJson = false, allSessions = false, expand = false;
  for (const a of args) {
    switch (a) {
      case '--all': all = true; break;
      case '--json': json = true; break;
      case '--slack': slack = true; break;
      case '--board': board = true; break;
      case '--board-json': boardJson = true; break;
      case '--all-sessions': allSessions = true; break;
      case '--expand': expand = true; break;
      default: die(`ls: 不明な引数 ${a}`);
    }
  }
  if (json || board || boardJson) env.ENRICH_THREADS = '1';
  // repo 名は --json / --board / 表で使う (--slack は使わないので git を呼ばない)
  const e = await enriched({ repos: slack && !json && !board && !boardJson ? 'none' : 'all' });
  e.tasks = e.tasks.filter(t => all || (t.status !== 'done' && t.status !== 'dropped'));
  if (json) { out(toJSON(e)); return; }
  if (board || boardJson) {
    // ビューモデルは開いたタスクだけから作る (--all は無視)。最後の応答時刻は生きた session の transcript 末尾から求める
    const model = boardModel(e, allSessions, boardResponses(e, allSessions));
    if (boardJson) out(toJSON(model, false));
    else out(boardMd(model, expand).join('\n'));
    return;
  }
  if (slack) { out(slackView(e).join('\n')); return; }
  out(lsTable(e).join('\n'));
}

function cmdHelp() {
  const lines = fs.readFileSync(SCRIPT, 'utf8').split('\n');
  const r = [];
  for (let i = 1; i < lines.length; i++) {
    r.push(lines[i].replace(/^\/\/ ?/, ''));
    if (i > 1 && lines[i] === '') break;
  }
  writeFd(1, r.join('\n') + '\n');
}

function cmdShow(id) {
  if (/^T-[0-9]+$/.test(id) && !isFile(taskFile(id)) && isFile(closedFile(id))) {
    out(toJSON(readJson(closedFile(id))));
    return;
  }
  requireTask(id);
  const t = readJson(taskFile(id));
  out(toJSON({ ...t, t3_thread_id: alt(t.t3_thread_id, '') }));
}

async function main(argv) {
  fs.mkdirSync(TASKS_DIR, { recursive: true });
  const cmd = argv[0] || 'ls';
  const a = argv.slice(1);
  const a0 = a[0] ?? '', a1 = a[1] ?? '';
  switch (cmd) {
    case 'add': cmdAdd(a); break;
    case 'ls': await cmdLs(a); break;
    case 'show': cmdShow(a0); break;
    case 'set': cmdSet(a0, a.slice(1)); break;
    case 'log': cmdLog(a0, a.slice(1)); break;
    case 'link': {
      // thread id は 4 番目の引数。省略時は自分自身の session を紐付けるときだけ環境変数 T3CODE_THREAD_ID を使う
      const own = a1 !== '' && a1 === (env.CLAUDE_CODE_SESSION_ID || '');
      cmdLink(a0, a1, a[2] ?? '', a[3] ?? (own ? (env.T3CODE_THREAD_ID || '') : ''));
      break;
    }
    case 'adopt': cmdAdopt(a); break;
    case 'done': await cmdFinish(a0, 'done', a.slice(1)); break;
    case 'drop': await cmdFinish(a0, 'dropped', a.slice(1)); break;
    case 'tree': await cmdTree(a0); break;
    case 'brief': cmdBrief(a0); break;
    case 'armed': cmdArmed(a0, a1); break;
    case 'prs': await cmdPrs(a); break;
    case 'id-of-session': { const id = idOfSession(a0); if (id) out(id); break; }
    case 'line':
      if (!a0) die('line: <id|session_id> を指定してください');
      if (!(await cmdLine(a0))) process.exit(1);
      break;
    case 'statusline': await cmdStatusline(); break;
    case 'launch-spec': out(toJSON(await launchSpec(a0))); break;
    case 'spawn': cmdSpawn(a); break;
    case 'launch': await cmdLaunch(a); break;
    case 'id-of-thread': cmdIdOfThread(a0); break;
    case 'locate': out(toJSON(locate(a0), false)); break;
    case 'focus': cmdFocus(a); break;
    case 'session-name': try { out(sessionName(a0)); } catch (e) { jqFail(e); } break;
    case 'worktree-name': await cmdWorktreeName(a0, a1); break;
    case '-h': case '--help': case 'help': cmdHelp(); break;
    default: die(`不明なサブコマンド: ${cmd} (help を参照)`);
  }
}

main(process.argv.slice(2)).then(() => process.exit(0), e => {
  if (e instanceof JqError) jqFail(e);
  err(`claude-task: ${e?.stack ?? e}`);
  process.exit(2);
});
