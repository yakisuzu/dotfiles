---
name: delegate
description: backend (tmux window か T3 Code の thread) で新しい名前付き Claude Code session を起動してプロンプトを渡す。起動処理は claude-task に集約されている。別の作業を他 session に切り出したいとき、並行して進めたいサブタスクがあるときに使う。
argument-hint: "[task: T-<n>] [backend: tmux|t3] [dir: <path>] [model: <alias>] <渡したい指示文>"
allowed-tools: Bash(tmux *), Bash(claude-task *), Bash(jq *), Bash(sleep *)
model: sonnet
---

# Delegate Skill

`claude-task` で新しい Claude Code session を起動し、渡したプロンプトをその session の最初の発言として自動送信する。起動先の backend (tmux window / T3 Code の thread) は環境変数 `CLAUDE_TASK_BACKENDS` (カンマ区切り、`tmux` / `t3`) の優先順で `claude-task` が決める。未設定時の既定は、T3 の thread 内 (`T3CODE_THREAD_ID` あり) なら `t3,tmux`、それ以外は `tmux,t3`。使えない backend (tmux client が無い、T3 サーバーに届かない等) は飛ばして次を試す。新しい session は現在の session とは独立する。

このスキルが行うのは「session を起動してプロンプトを渡す」ことだけ。tmux の組み立て (window 名の衝突回避・エスケープ・`tmux new-window`) や T3 のプロジェクト登録は `claude-task launch` / `spawn` の中で行うので、ここでは書かない。タスク管理 (`claude-task`) と紐付ける場合は `task:` を渡す。タスクと session の紐付けは backend ごとに自動で行われる (tmux は環境変数 `CLAUDE_TASK_ID`、T3 は起動時に記録した thread id を SessionStart hook が `T3CODE_THREAD_ID` で逆引き)。ユーザー向けの入口は `/hadou <n>` で、タスクの起動はそこから呼ばれる。このスキルは裏方で、タスクに紐付けない切り出しが要るときだけ直接使う。

## Arguments

`$ARGUMENTS` から以下を読み取る。

- `task: T-<n>` — 任意。`claude-task` のタスク ID。直後の 1 トークンを値として消費する。指定時は dir・session 名・モデル・プロンプトを `claude-task launch` (内部で `launch-spec` を使う) が決める (自分で組み立てない)。`dir:` との併用は不可 (起動 dir は常に本体 repo のルート)。
- `backend: tmux|t3` — 任意。起動先の backend を明示する。直後の 1 トークンを値として消費する。省略時は `CLAUDE_TASK_BACKENDS` の順 (上記)。ユーザーが「T3 で」「tmux で」のように明示したときだけ指定する。
- `dir: <path>` — 任意。新 session の作業ディレクトリ。直後の 1 トークン (空白区切り) を値として消費する。省略時は現在の cwd。worktree を切ってから渡したい場合は、先に `/wt` で worktree を作成し、そのパスを `dir:` に指定する。
- `model: <alias>` — 任意。起動する session のモデル (`sonnet` / `opus` / `fable` 等のエイリアスか正式名)。直後の 1 トークンを値として消費する。省略時は `task:` 指定なら `launch-spec` の `model` (種別の既定)、無ければ `sonnet`。ユーザーが「opus で」のように明示したときだけ変える。
- プロンプト本体 — `task:` / `backend:` / `dir:` / `model:` として認識した部分を除いた残り全文 (前後どちらにあってもよい) をそのままプロンプトとして扱う。`prompt:` のようなキーワードは不要。

name は受け付けない。session の名前は作業内容から決める。

プロンプトから委譲すべきタスクの内容が全く読み取れないとき (`task:` も無く、`$ARGUMENTS` が空、または意味を成さない文字列しかないとき) だけ、作業を進めず AskUserQuestion もしくは聞き返しで確認する。

## Steps

1. **起動前の確認と name の決定**
   - `task:` があれば `claude-task show <id>` で JSON を読む。status が `done` / `dropped` なら起動せず報告して止める。`running` で session が生きている (`claude-task ls` の返事待ち/実行中に出ている) なら、新しく起動しない。追記が無ければ Step 2 の `launch` に進む (今の session に切り替わる)。追記があれば `spawn` は使わず (二重起動になる)、`claude-task send T-<n> -- <追記>` で今の session に渡す。`model:` の指定は動いている session には効かないので、そう報告する。
   - `task:` 無し: 作業内容を短い作業名 (`NAME`) にする。例は「Foo と Bar の分離」。個人名、アカウント名、タスク番号は名前に入れない。短い作業名を作れないときは `claude-task session-name ""` の出力を使う。window 名の衝突は `spawn` が避けるので確認しない。
   - プロンプトの内容が全く特定できない場合のみ、ここで止めてユーザーに確認する。

2. **起動する**

   `BACKEND_OPT` は `backend:` 指定時だけ `--backend <b>` を付ける (省略可)。出力は stdout の 1 行 JSON。

   - **`task:` 指定、追記も `model:` も無い** — `launch` に任せる。dir (本体 repo のルート)・session 名・モデル・プロンプトは `launch-spec` から決まる。worktree の作成指示は `prompt` に含まれる。**worktree を先に切って dir に渡さない** (新しい dir ごとに信頼確認ダイアログが出て止まるため。worktree は子 session が起動後に自分で切る)。
     ```bash
     claude-task launch T-<n> [--backend <b>]
     ```
     既に session が動いているタスク (出力に `"existing":true`) は二重に起動されない。新しい session は増えないので、「起動済み」と報告し、tmux なら `claude-task focus T-<n>` でその window に切り替え、T3 なら `link` を Markdown リンクで示す。
     紐付いた session が終了済みで再開できる場合、tmux では新規起動せず再開される (出力に `"resumed":true`。プロンプトは渡らないので、その旨を報告する)。ユーザーが「新しく」と明示したときだけ `--fresh` を付ける。
   - **`task:` 指定で、プロンプトの追記か `model:` の明示がある** — `launch` は追記・モデル上書きを受け付けないため、`launch-spec` の値を使って `spawn --task` で起動する。
     ```bash
     SPEC=$(claude-task launch-spec T-<n>)
     DIR=$(jq -r .dir <<<"$SPEC"); NAME=$(jq -r .session_name <<<"$SPEC"); SPEC_MODEL=$(jq -r .model <<<"$SPEC")
     PROMPT="$(jq -r .prompt <<<"$SPEC")

     <追記する全文>"
     claude-task spawn --name "$NAME" --dir "$DIR" --model "${MODEL:-$SPEC_MODEL}" --task T-<n> [--backend <b>] -- "$PROMPT"
     ```
   - **`task:` 無し** — `spawn` で起動する。`DIR` は `dir:` の値、無ければ `pwd`。`dir:` 指定時は `[ -d "$DIR" ]` で存在確認する。`--model` を省略すると sonnet。
     ```bash
     claude-task spawn --name "$NAME" --dir "$DIR" [--model <alias>] [--backend <b>] -- "$PROMPT"
     ```
     プロンプトに `` $() `` やバッククォートや二重引用符を含んでいても、`--` の後ろにそのまま渡せば `claude-task` がエスケープする (自分で `printf %q` しない)。

   指定ディレクトリが Claude Code にとって未信頼のフォルダだと、新 session は起動直後に信頼確認ダイアログで止まる (自動では解除しない — ユーザーの明示的な信頼承認が必要なため)。この場合は「`<dir>` が未信頼のため起動直後に確認待ちで止まっている」と報告する。

3. **起動確認と結果の案内** (出力 JSON の `backend` で分ける)

   共通: 起動した session 名 (自動生成したこと)、作業ディレクトリ、モデル、渡したプロンプトの要旨を簡潔に報告する。`task:` 指定時は `claude-task show <id> | jq '{status,session_name}'` が `running` になるのを数秒後に確認する。

   - **`backend` が `tmux`**: 数秒待ってから session registry に登録されたか確認する。
     ```bash
     sleep 3
     for f in ~/.claude/sessions/*.json; do
       jq -r --arg name "$NAME" 'select(.name==$name) | [.name,.sessionId,.pid,.status] | @tsv' "$f" 2>/dev/null
     done
     ```
     何も出ない場合は信頼確認ダイアログ等で止まっている可能性がある。`tmux capture-pane -t "<出力の target>" -p | tail -20` で画面を見て報告する。他 window への切替は `tmux select-window -t <name>` (このスキルでは自動では切り替えない)。
   - **`backend` が `t3`**: T3 の thread は tmux の window ではないため、`tmux select-window` では移動できず、`capture-pane` での確認もできない。出力の `link` (`t3-thread://...`) を、返信に Markdown リンク `[<session 名>](<link>)` として書く (押すと thread に移動できる)。`web_link` があれば補足として添える。画面の確認は T3 の画面 (PC・スマホ) から行う旨を伝える。

   - 完了通知が欲しい場合は `SendMessage` の `notify_when_idle: true` を該当 session 宛てに張る (`/hadou <n>` 経由の起動では hadou 側が張る)。

## Non-goals

- 依存関係・残タスクの管理 — `claude-task` に委ねる。このスキルは起動だけ。
- worktree の自動作成 — `/wt` skill に委ねる。このスキルは `dir:` を受け取るだけ。
- background session (`claude --bg`) への対応 — tmux window / T3 thread のみ。agent view TUI には出ない点を把握しておくこと。
- tmux / T3 の起動処理の組み立て — `claude-task launch` / `spawn` が担う。skill 側で `tmux new-window` や `t3` コマンドを直接叩かない。

## Example

```
/delegate task: T-12
/delegate task: T-12 backend: t3
/delegate dir: ~/work/<org>/<repo> issue #123 の事前リファクタ (Foo を Bar に分離) をやってください。完了したら PR を作成してください。
```
