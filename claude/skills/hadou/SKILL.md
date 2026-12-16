---
name: hadou
description: claude-task の小回りの操作をまとめた入口。依頼文を渡すとタスクとして積み、番号 (`/hadou 20 23`) を渡すとそのタスクの session を起動する。「あとでやる」「TODO に積んで」「タスク追加」「T-20 起動して」「積んで起動して」などで使う。どの session からでも呼べる。全体の把握・振り分けは /bankai。
argument-hint: "<n> [<n> ...] | [type: 分析|作業|依頼|epic|スケジュール] [cron: "M H DoM Mon DoW"] [parent: T-<n>] [dir: <path>] [after: T-<n>,...] [start: YYYY-MM-DD] [hold: YYYY-MM-DD] [p1|p2|p3|p4] [起動まで] <依頼文>"
allowed-tools: Bash(claude-task *)
model: sonnet
---

# Hadou Skill

claude-task の小回りの操作 (積む・番号指定で起動する) を担う skill。この session では作業に着手しない。ユーザーへの確認も原則しない (操作を軽く保つ)。

## モード

`$ARGUMENTS` の形で決める。

| 引数 | 動作 |
|---|---|
| 全トークンが番号 (`20` / `T-20`、空白・カンマ区切り) | **起動**: 指定タスクを 1 件ずつ起動する (下記「起動」) |
| 依頼文 | **積む**: Steps 1-6 |
| 依頼文 + `起動まで` (または「積んで起動」「delegate して」等の明示) | **積んで起動**: Steps 1-5 の後、積んだタスクを「起動」し、最後に Step 6 |

- 依頼文が数字で始まっても (例: 「3件のバグを直して」)、番号以外のトークンが 1 つでもあれば「積む」
- 起動は常に番号指定 (または積んだ直後) だけ。空き枠を見て複数を自動起動する機能は持たない

## 起動

番号ごとに `/delegate task: T-<n>` を Skill tool で呼ぶ (backend (tmux window / T3 の thread) への起動・プロンプトと dir の決定・session との紐付けは delegate 経由で `claude-task launch` が行う。backend は環境変数 `CLAUDE_TASK_BACKENDS` の順で決まり、ユーザーが「T3 で」と明示したときだけ `backend: t3` を足す)。

- モデルは delegate の既定 (`launch-spec` が種別から決める)。ユーザーがモデルを明示したときだけ `model: <alias>` を足す
- status が `inbox` (dir 未定) のタスクは起動できない。body から dir が一意に決まれば `claude-task set T-<n> dir=<dir>` してから起動し、決まらなければ報告して飛ばす
- ブロック中 (blocked_by 未完了) と優先度 4 (その他) も番号指定なら起動してよい (明示指示のため)。1 行その旨を添える
- 開始待ち (`start_on` が未来) は `launch-spec` が拒否するため起動できない。拒否メッセージ (開始日と `claude-task set T-<n> start_on=` で外せること) をそのまま報告して飛ばす。保留中 (`hold_until` が未来) は起動できる (催促文の作成など)
- 種別による違い (worktree を切るのは作業だけ、完了手順) は `launch-spec` と SessionStart の注入文が決める。hadou は種別で起動手順を変えない
- 既に session が動いているタスクの番号を指定されたら、新しい session は増やさず、その session に切り替える (`claude-task launch` が `"existing":true` で移動先を返す。tmux は `claude-task focus T-<n>`、T3 は thread のリンクを示す)。ユーザーが「新しく」と明示したときだけ `--fresh`
- 依頼中 (waiting) のタスクも起動できる (催促文の作成など)。epic は親 session として起動する
- 起動後、その session に `SendMessage` の `notify_when_idle: true` を張る (この session が生きている間だけのベストエフォート)
- 報告は session 名・backend・作業 dir・依頼の要旨を 1 件 1-2 行で。T3 の thread で起動した場合は、起動結果の `link` を Markdown リンク `[タイトル](t3-thread://...)` として添える (押すと thread に移動できる。`tmux select-window` では行けない)。最後に Step 6 の一覧を貼る

## Arguments (積む)

- `type: 分析|作業|依頼|epic|スケジュール` — 任意。種別の明示。無ければ Step 1.5 で分類する
- `cron: "M H DoM Mon DoW"` — スケジュール種別の実行間隔 (`--cron`、ローカル時刻の 5 フィールド)。「平日 9 時に」「30 分ごとに」等の依頼文からは cron 式に直す (:00 / :30 は避け、ずらした分を使う)
- `parent: T-<n>` — 任意。所属する epic (epic の session から呼ぶときに付く)
- `dir: <path>` — 任意。作業ディレクトリ。直後の 1 トークン
- `after: T-1,T-2` — 任意。先に終わっている必要があるタスク (blocked_by)
- `start: YYYY-MM-DD` — 任意。開始日 (`--start-on`)。前日まで完全停止 (起動も拒否)。依頼文の「x/y から」「x/y 以降に」はこれ
- `hold: YYYY-MM-DD` — 任意。保留期限 (`--hold-until`)。当日まで催促・起動提案をしない。当日から「保留期限到来 (要判断)」として一覧の先頭に出る。依頼文の「x/y まで保留」「x/y まで待つ」はこれ
- `p1`〜`p4` — 任意。優先度の明示。無ければ Step 2.5 で分類する
- 残り全文 — 依頼文

依頼が複数の独立した作業を含む場合は、タスクを分けて積む (順序があれば後のものに `--blocked-by` を付ける)。

## Steps

1. **title を作る**: 日本語 10-30 字で「何をするか」が分かる短い名詞句にする (例: `請求明細の税額カラム追加`)。issue 番号・PR 番号・repo 名は入れない (repo は一覧表に出る。番号は body に残す)。title は `/bankai` の報告でこのタスクを呼ぶ名前になる。依頼文そのものは `--body` に全文渡す (起動された session への最初のプロンプトになる。後から読んでも分かるよう、会話中の文脈 — issue 番号、ファイル、決定事項 — を補って自己完結させる)
1.5. **種別を分類する** (`--type`。完了条件と起動時の worktree が変わる):

   | type | 種別 | 該当する依頼 | 完了 |
   |---|---|---|---|
   | `analysis` | 分析 | 調査・分析・検証・動作確認・「問題ないか見て」。成果物が PR ではない | 結論 (問題なし / issue / Slack) を `done T-n <結論>` |
   | `work` | 作業 | 実装・修正・設定変更・環境への適用・自分がするレビュー | PR / issue / Slack 報告 |
   | `request` | 依頼 | 他の人にレビュー・作業・回答を頼んで待つ (「〇〇さんに頼んだ」「返事待ち」) | 返答を得て `done` |
   | `epic` | epic | ユースケース単位で複数タスクを束ねる親 (「〇〇まわりをまとめて進める」) | 子がすべて終わったら `done` |
   | `schedule` | スケジュール | 「定期的に」「毎朝」「〇分ごとに」繰り返す作業。終わりが無い | 完了しない (`drop` のみ)。`--cron` 必須 |

   - 迷ったら work。依頼済み (相手に送った後) なら `--waiting-on <相手・URL>` を付ける (status が waiting になる)
   - 1 つの依頼に「分析して、問題があれば直す」が含まれるなら、分析 1 件だけを積む (修正が要ると分かった分析 session は、閉じずに種別を作業に変えて同じ session で直す。先回りして修正タスクを別に積まない)
   - 不具合の報告 (「おかしい」「動かない」「エラーになる」) は、質問形でも work にする (調べて直すまでが依頼)
   - epic を作る依頼で子の作業が列挙されていれば、epic を先に積み、子を `--parent <epic>` で積む (順序があれば `--blocked-by`)
   - `parent:` が無くても、依頼が既存 epic のユースケースに属するなら、その epic を parent にする (`claude-task tree` で確認)
2. **dir を決める** (上から順に、一意に決まったら採用。決まらなければ空のまま = inbox):
   1. `dir:` の明示
   2. 依頼文に repo 名・issue URL・パスがある → `~/work/<org>/<repo>` 等の実在パスに解決 (`ls -d` で存在確認)
   3. 依頼が明らかに現在の repo に関するもの → 現在の repo のルート
   - 推測が 2 候補以上に割れる場合は **聞かずに空** にする (`/bankai` が判定する)
   - dir は `~` 始まりで渡す (ホームのフルパスをファイルに残さない)
   - 送信済みの依頼 (`--waiting-on` あり) は session を起動しないことが多いため、dir が決まらなくても空でよい
2.5. **優先度を分類する** (epic の子は `--priority` を省く。CLI が epic の優先度を引き継ぐ。`p1`〜`p4` の明示があるときだけ渡す。epic の子以外は必ず `--priority` を渡す。CLI の既定は 4):

   | 優先度 | 分類 | 該当する作業 |
   |---|---|---|
   | 1 | 復旧 | アラート、脆弱性、e2e / CI などテストの復旧 (プロダクト継続に問題がある) |
   | 2 | 優先 | 問い合わせ対応、レビュー確認など (待っている人がいる) |
   | 3 | 目標 | 月目標・顧客約束を含む、戦略的にやるべき作業 |
   | 4 | その他 | 約束しておらず今ではない。着手するなら目標への格上げ調整が先 |

   - 迷ったら依頼文の言葉で判断する: 「落ちている」「脆弱性」「障害」→ 1、「問い合わせ」「レビューして」「〇〇さんが待っている」→ 2、issue の機能実装・月目標・顧客約束 → 3
   - 3 と 4 の区別がつかない場合は 4 にする (格上げはユーザーの判断。勝手に 3 にしない)
2.6. **お客さん名 (`--customer`) と概要 (`--summary`) を決める** (Slack 報告は「お客さん名: 概要」で出る):
   - customer: 依頼文・issue に出てくるお客さん名 (「〇〇様」)。脆弱性・インフラ・CI など特定のお客さんに紐づかない作業は `全体`。分からなければ **空** (Slack では「未確認」と出る。推測で埋めない)
   - summary: 機能単位の概要 (親 issue / ストーリーの名前に相当、20 字程度)。epic には必ず付ける (Slack の段落見出しになる)。epic の子には不要 (Slack では epic 単位にまとまる)。epic に属さないタスクで、同じ機能を複数タスクに分けた場合は同じ summary にする。複数タスクに分かれる機能なら summary で揃えるより epic を作るのを優先する
3. **重複確認**: `claude-task ls --all --json | jq -r '.tasks[] | select(.status != "done" and .status != "dropped") | "\(.id)\t\(.title)"'` を見て、同じ内容の未完了タスクがあれば追加せず既存 ID を報告する (内容を足したいなら `claude-task log <id> <追記>`)
4. **追加**:
   ```bash
   claude-task add --type <analysis|work|request|epic|schedule> [--parent T-<n>] [--dir <dir>] [--priority <1-4>] [--customer <名前|全体>] [--summary <概要>] [--blocked-by T-1,T-2] [--waiting-on <相手・URL>] [--start-on YYYY-MM-DD] [--hold-until YYYY-MM-DD] [--cron "M H DoM Mon DoW"] --body "<自己完結した依頼文>" -- "<title>"
   ```
   - 引数はシェルのクォートに注意 (依頼文に `"` や `$` が含まれる場合は heredoc で変数に入れてから渡す)
   - 依頼文に日付の待ちがあれば `start:` / `hold:` が無くても `--start-on` / `--hold-until` に載せる (「11/12 以降に merge」→ `--start-on 2026-11-12`、「年末まで返事を待つ」→ `--hold-until 2026-12-31`)。年が無ければ次に来るその日付にする。waiting_on や body の文章だけで日付を持たせない
5. **報告**: 1 行で `「<title>」を積みました (T-<n>、<種別>、優先度 <n> <分類>、<repo or inbox>)` と返す (epic の子なら「epic『…』の子」を添える)。「積んで起動」でなければ、起動するなら `/hadou <n>` と添える
6. **一覧表示**: どのモードでも最後に (起動後は取り直して) `claude-task ls --board` の出力 (Markdown。「起動済み session」と「構造全体」の 2 つの見出し) を **加工せずそのまま** 貼る。一覧は自分で組み立てない
