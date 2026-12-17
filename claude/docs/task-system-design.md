# Task 管理システムの設計思想

> このドキュメントは claude-task / `/hadou` / `/bankai` を変更する時に読む。通常セッションで読む必要はない。

対象コンポーネント: `bin/claude-task` (入口の wrapper。実体は `bin/claude-task.mjs`) / `claude/skills/hadou` / `claude/skills/bankai` / `claude/skills/delegate` (`task:` 引数) / `claude/hooks/init-session.sh` (タスク紐付け) / `claude/settings.base.json` の `statusLine` / `claude/rules/task.md`。

## 1. 位置づけ

- session を repo ごとに手動で立てる運用だと、入口が分散し、残タスク・依存・待ちを横断で見る場所がない。
- claude-session-deps が「自分の PR」起点で merge blocker を見るのに対し、こちらは「依頼 (タスク)」起点。依頼 → 振り分け → session → PR を追う上位層。
- 依存は一方向: claude-task は claude-session-deps を知らない。逆方向の連携 (graph へのタスク層追加) は deps 側の任意機能。

## 2. 状態の正はファイル、書き込みは CLI のみ

- **決定**: `~/.claude/plans/.tasks/T-<n>.json` を正とし、書き込みは `claude-task` 経由に限定する。
- **理由**: skill ごとに LLM が直接ファイルを書くと、表記ゆれ (status の値など) と同時書き込みによる破損が起きる。スキーマ・状態遷移・採番を script に固定すれば、その上の skill は自由に足せる (plan INDEX を shell で決定的に生成するのと同じ思想)。
- **JSON を選んだ理由**: md + frontmatter は bash/awk のパースが壊れやすいため使わず、jq でも読める JSON にする。人間は `claude-task show` / `ls` で読む。
- **保存場所**: `~/.claude/tasks/` は Claude Code 本体が使用中のため避け、`.active` / `.deps` と並ぶ `~/.claude/plans/.tasks/` に置く。dotfiles の git 管理外。
- **排他**: 全書き込みを単一の mkdir ロック下で実行し、tmp + mv で置き換える。60 秒超のロックは残骸とみなして奪う。

## 3. 保存する状態と導出する状態

- **保存**: 意図と関係 (依頼文、type、parent、dir、priority、blocked_by、担当 session、PR、waiting_on、status = inbox/queued/running/waiting、epic の kids_done)。閉じたタスク (done / dropped) は保存しない (11 章)。
- **導出 (保存しない)**: epic の子一覧と進捗 (子の parent から)、running タスクの未完了の待ち先 (blocked_by。session が先に動いていても一覧の補足に出し、session が終了していれば「要確認」ではなく「ブロック中」に寄せる)、session 名 (registry の現在値を優先。SessionStart の link 時点では registry に name が未登録のことがあるため、保存値は fallback)、session の生死・busy/idle (`~/.claude/sessions/*.json`、非公式フォーマット)、ブロック中か (blocked_by の status)、repo 名 (dir の git-common-dir)、プロダクト group (`CLAUDE.local.md` の Plan Group mapping)。
- **理由**: 導出できる値を保存すると実態とずれる。session-deps v3 と同じ方針。idle をそのまま「ユーザーの番」と表示するのは近似 (単に作業が終わっただけの idle もある)。
- **title は人に伝える名前**: 日本語 10-30 字の短い名詞句で、issue 番号・repo 名は入れない (repo は表示時に導出、番号は body)。`/bankai` の報告文ではタスクを番号ではなく title で呼ぶ (番号だけではユーザーに伝わらない)。CLI は長さの目安外を警告のみ (adopt の仮 title が session 名になるため拒否しない)、title 変更は旧値を log に残す。
- **priority は作業の分類**: 1 復旧 (アラート・脆弱性・テスト復旧) / 2 優先 (問い合わせ・レビュー) / 3 目標 (月目標・顧客約束を含む戦略的作業。表示ラベルは「3 月」と読まれないよう「目標」) / 4 その他 (今ではない)。4 は `/bankai` が起動を提案しない (着手には目標への格上げ調整が要るため)。CLI の既定は、epic の子なら epic の priority (子だけ 4 のままだと、進行中の epic の子が「保留」に落ちて起動候補から外れるため。子ごとに変えたいときだけ明示する)、それ以外は 4 (未分類を急ぎ扱いしない)。引き継ぐのは追加時だけで、epic の priority を後から変えても子には波及しない。優先度変更は旧値を log に残す。
- **customer / summary は報告用** (epic の子は epic の summary / customer で段落を作る。§9): Slack 報告の相手 (チーム) にとってタスク番号・session・作業状態や細かいタスク名は意味がなく、知りたいのは「どの優先度で、どのお客さんの、どの機能を進めているか」。そのため `ls --slack` は優先度で見出しを切り (epic の子は子自身の priority ではなく epic の priority の段にまとめる。子の priority は段落内の並びにだけ使う。そうしないと子の優先度がばらける epic の見出しが複数の段に重複する)、summary (機能) ごとに「お客さん名: 概要」の段落を出す。段落内のタスクは依存 (blocked_by) が分かるように、待っているタスクを待ち先の下に字下げして並べる (段落外の待ち先は「(「…」の後)」)。タスクが 1 件だけで段落外の待ちも無い段落は見出し行だけにする。優先度 4 (その他) は段落に展開せず、優先度 3 の段の後に「4 その他 N件」の 1 行へ畳む (N は epic を子の数に関わらず 1、epic に属さないタスクを 1 タスク 1 として数えた単純カウント)。保留は優先度を問わず末尾の保留の段に出す。表示するタスクが 0 件の段・段落は見出しも出さない (inbox の dir 未定は未振り分けなので報告に出さない)。customer は特定顧客に紐づかない作業を「全体」、未確認を空 (表示「未確認」) として区別する。
- **ID に分類を入れない理由**: 追加時点では dir 未定のことがあり、複数 repo 跨ぎや途中移動もある。分類 (group / repo) は表示時に dir から導出し、一覧の各行に `[group/repo]` として出す。

## 4. 秘書は常駐しない

- **決定**: `/bankai` は呼ばれたときだけ秘書として振る舞う。常駐 session は置かない。
- **理由**: 常駐が必要に見える機能はすべて代替できる。dir 判定は `/hadou` を呼んだ session がその場で行い、次の起動候補は `claude-task done` が表示し、残タスク一覧は `ls` が毎回導出する。秘書の会話コンテキストに状態を持たせると compact / 終了で失われる。
- `notify_when_idle` は bankai session が生きている間だけのベストエフォート。正は常に claude-task。
- hook から session を自動起動することはしない (挙動が見えにくく、誤った振り分けの被害が大きい)。

## 5. 起動は番号指定だけ。小回りは hadou、全体は bankai

- **決定**: 起動は `/hadou <n> [<n> ...]` の番号指定 (と、`/hadou <依頼文> 起動まで` で積んだ直後) だけ。空き枠を数えて複数を自動起動する機能は持たない。
- **命名**: BLEACH の破道 (鬼道のうち番号で唱える攻撃の小技) と卍解 (全力の大技) に倣う。積む・番号で起動するといった小回りの操作はすべて `/hadou`、全体の把握と振り分けは `/bankai`。session の起動は裏方の `/delegate` (中身は `claude-task launch` / `spawn`) に置き、ユーザーの入口には出さない。
- **理由**: 何件起動するかはユーザーが決めればよく、「n 件起動」は `hadou n1 n2 n3` の個別指定で足りる。自動起動しないので、件数の上限 (件数の判断を LLM から外すための仕組み) も持たない。bankai から起動を外すことで、「状況を聞いたら session が立ち上がった」という予期しない副作用も無くなる。
- **入力の判定**: 全トークンが番号 (`20` / `T-20`) なら起動、それ以外は依頼文として積む。数字で始まる依頼文 (「3件のバグを直して」) を誤って起動しないよう、判定は「全トークンが番号か」で行う。

## 6. タスク外 session も追う

- ユーザーが手で立てた session は `ls` の「タスク外 session」に導出表示し、`claude-task adopt` で running タスクとして取り込める。
- 閉じた (done / drop) タスクに紐付く live session は「タスク外」ではなく「完了済みタスクの session」(`ls --json` の `finished`) に分けて出す。タスクは自分で閉じるのが正常なので、session だけが残った状態として扱う。closed の記録に残る parent / priority を `finished` に載せ、GUI は親が未完了の epic ならその子 (✔ 付き)、そうでなければ priority の段に戻す。どちらも分からない (古い記録で priority が無く親も閉じた) ものだけ専用の段に出す。
- remote (claude.ai/code) session は local registry に現れないため、claude-task では追わない (PR 経由で claude-session-deps が追う)。

## 7. session との紐付け

- `/hadou <n>` は内部で `/delegate task: T-n` を呼び、delegate は `claude-task launch T-n` を実行する。launch は `launch-spec` の dir / session 名 / model / prompt で backend (tmux window / T3 の thread) に session を起動する。自由な依頼は `claude-task spawn` (タスクに紐付けない)。
- **再開**: `launch` は、紐付いた session が終了済みで transcript が残っていれば、tmux では新規起動せず `claude --resume <session_id>` で再開する (transcript のある project の dir で起動し、プロンプトは渡さない。`--fresh` で新規)。T3 は session id で再開できないので新規起動になる (T3 の thread は thread を開いて発言すれば続きになる)。
- **紐付けは backend ごと**: tmux は `tmux new-window -e CLAUDE_TASK_ID=T-n` で環境変数を渡し、SessionStart hook (`init-session.sh`) が `claude-task link` する。T3 は環境変数を渡せないため、起動時にタスクへ thread id を記録し、SessionStart hook が `T3CODE_THREAD_ID` から `claude-task id-of-thread` で逆引きして link する。どちらもプロンプト文の解析に依存しない決定的な紐付け。
- **backend の選択 (起動)**: 環境変数 `CLAUDE_TASK_BACKENDS` (カンマ区切り、`tmux` / `t3`) の順に試し、使えない backend (tmux client が無い、T3 サーバーに届かない) は飛ばして次へ fallback する。未設定時の既定は、T3 の thread 内 (`T3CODE_THREAD_ID` あり) なら `t3,tmux`、それ以外は `tmux,t3`。`--backend` で明示もできる。起動元 (tmux / T3 / GUI) によらず T3 に揃えたいので、`claude/settings.base.json` の `env` で `CLAUDE_TASK_BACKENDS=t3,tmux` を既定にしている (Claude Code の session に効く。既存 session は再起動後。GUI や素のシェルから呼ぶ場合は別途その環境で設定する)。
- **移動 (locate)**: `claude-task locate <T-n>` が移動先の候補を JSON 配列で返す。生きている session を優先し、順序設定 (`CLAUDE_TASK_BACKENDS`) は同条件のときだけ使う。tmux は `target`、T3 は `link` (T3 内の返信に `[タイトル](t3-thread://...)` と書くと押して移動できる。thread は tmux の window ではないので `tmux select-window` では行けない)。`ls --json` には `t3_thread_id` / `t3_link` と、移動先を 1 つにした `locator` (タスクは locate の先頭と同じ。移動できなければ null) が付く。タスク外・完了済みの session の `locator` は、registry の tmux か、T3 Code の session ならプロセスの環境変数 `T3CODE_THREAD_ID` (`ps eww`。t3-code の session だけを対象に 1 回で引く) から求める。タスクの `locator` も同じ定義に揃え、紐付いた session が生きた T3 Code の session なら、記録済みの `t3_thread_id` が空でも食い違っていても、プロセスの `T3CODE_THREAD_ID` を優先する (T3 の session の中で `add` / `adopt` したタスクは thread id が空のまま link されることがあり、記録値だけに頼ると移動先が無いと判定され、行を押すと新しい thread が立って session がタスクから外れていた)。
- **thread id の記録**: `claude-task link <id> <session_id> [name] [t3_thread_id]` は thread id を渡されたとき `t3_thread_id` にも記録する (SessionStart hook は `T3CODE_THREAD_ID` を渡す。引数省略時は自分自身の session を link するときだけ環境変数を使い、`adopt` は対象 session のプロセスから引く。他の session を link するときに呼び出し元の thread を取り違えない)。session が終了しても thread への移動先が残る。
- **移動の実行 (focus)**: `claude-task focus <T-n | session_id>` (または起動直後用の `--tmux <target>`) が locator を引いて移動する。tmux は select-window / select-pane を行い、最後に操作した client をその session に切り替えて、client の tty と pid を JSON で返す。T3 は何も操作せずリンクを返す (開くのは呼び出し側)。端末アプリの前面化や URL を開く処理は GUI など呼び出し側の仕事で、tmux の組み立てと registry の読み取りは CLI に一本化した。
- **起動モデルは種別で決める**: `launch-spec` が `model` を返す (作業・依頼・スケジュール=sonnet / 分析=fable / epic=opus)。分析は結論の質が成果物そのもので広い視点が効き、件数も少ない。epic は振り分けと進捗管理の堅実さが要る。作業は件数が多くコストを抑える。delegate と GUI はこの値を使い、`model:` の明示だけが上書きする。
- resume/compact 時は `claude-task id-of-session` で逆引きし、担当タスクを再注入する (adopt 済み session も対象)。
- SessionEnd では何もしない。session が消えた running タスクは `ls` の「要確認」に出し、done にするかは人が決める。
- statusLine は `claude-task statusline` が stdin の `session_id` から担当タスクを引き、`line` (`ls --board` と同じ状態判定) の 1 行を出す。表示用に summary / next を別ファイルへ保存する案は、claude-task とずれる二重管理になるため採らない (表示はすべて既存の保存値と導出値から作る)。

- **設計判断 (起動 backend)**:
  1. **タスクは分かっている locator を全部持ち、1 つに上書きしない**: tmux の session 名と T3 の thread id を別々に保存する。同じタスクが両方にありうる (引き継ぎ、fallback 後の再起動) うえ、片方が死んでも他方が残るため、後で生死を見て選べる。
  2. **起動は環境変数の順で fallback、移動は「生きているもの優先」**: 起動は「これから作る」ので好みの順 (`CLAUDE_TASK_BACKENDS`) で決めてよい。移動は「既にあるものへ行く」ので、死んだ locator へ案内しても意味が無く、生存を先に見る。順序設定は生存状態が同条件のときの tie-break だけに使う。
  3. **起動処理を `claude-task` に集約した理由**: 以前は skill (`/delegate` の `tmux new-window` の組み立て) と GUI (Swift) の両方に tmux の起動処理があり、window 名の衝突回避・エスケープ・model の決め方が二重実装になっていた。backend が増えると差が広がるため、組み立てを CLI に寄せ、skill と GUI は `launch` / `spawn` / `focus` を呼ぶだけにする。移動 (locator の判定と tmux の select / switch) も同じ理由で CLI に集約した。GUI が registry を読んで tmux の target を判定していたため、T3 Code の thread で動く session は「tmux 外」として隠れ、移動も起動もできなかった。
  4. **T3 は thread id の逆引きで紐付ける**: T3 の起動では環境変数を新 session に渡せない。そのため起動時にタスクへ thread id を記録しておき、SessionStart hook が `T3CODE_THREAD_ID` で逆引きする。環境変数で渡す tmux と結果は同じ (決定的な紐付け) で、渡し方だけ違う。 hook が thread id の記録より先に走る場合に備え、起動側も記録後に registry から該当 thread の session を探して link する (保険)。

## 8. worktree ルール: ルートで起動し、子が自分で切る

- タスクは本体 repo のルートで起動する。起動時の session 名は `claude-task launch-spec` が作業名から決める。子 session は作業内容を表す短い候補を `claude-task worktree-name` に渡し、返された名前で `EnterWorktree` を実行する。候補を作れない場合や同名が使われている場合は UTC のミリ秒付き日時を使う。
- **理由**: 先に worktree を切って新 dir で起動すると、dir ごとに信頼確認ダイアログが出て起動が止まる。また子 session が CLAUDE.md の Worktree Rule に従って `/wt` で確認を求めると止まるため、指示文で確認不要と明示する。
- **掃除処理との両立**: `init-session.sh` は未変更の `worktree-*` を自動削除するため、並列起動では「EnterWorktree した直後の、まだ未変更の worktree」を別 session の SessionStart が消しうる。生きている session (registry の pid が生存) の cwd が中にある worktree は削除対象から外す。registry の cwd は EnterWorktree 後の worktree パスに追従する。
- **repo ルートの解決**: 通常 repo / worktree は git-common-dir (`<repo>/.git`) の親。submodule は common dir の `core.worktree` から本体側のチェックアウト位置を引く (toplevel を使うと submodule 内 worktree で worktree 自身を返す)。
- EnterWorktree は origin の default branch を基点にするため、local の未 push commit は worktree に含まれない。
- **完了時の片付け**: `claude-task done` / `drop` はタスクの repo ルートで `delete_git_merged_branch.sh` を実行し、merge 済み branch とその worktree を消す。片付けを session の記憶に頼らず done に結びつけることで、担当 session が done し忘れて閉じても、後で bankai やユーザーが done した時点で片付く。呼び出し元の cwd が worktree 内のときは自分の cwd を消さないよう実行せず、`ExitWorktree` (keep) で抜けてからの実行を案内する。merge 判定は `git branch --merged` のため、squash merge された branch は対象外 (残る)。

## 9. 種別 (type) と epic

- **決定**: タスクに type を持たせる。`analysis` 分析 / `work` 作業 (既定) / `request` 依頼 / `epic` / `schedule` (常設。下記)。issue の Type と同じく一次分類とし、表示ラベルだけでなく起動と完了の挙動を CLI で変える。
  | | analysis | work | request | epic |
  |---|---|---|---|---|
  | 成果物 | 結論 (問題なし / issue / Slack) | PR / issue / Slack 報告 | 他者の返答 | 子の完了 |
  | 起動時 worktree | 切らない | 切る | 切らない | 切らない |
  | `done` | result 必須 (出力に出すだけ。保存しない) | prs も result も無ければ警告 | 制約なし | 未完了の子があれば拒否 |
  | session の役割 | 調べて結論を出す | 実装して PR 等を出す | 依頼文の作成・催促 (任意) | 振り分けと進捗の親 (子を積み、起動を提案) |
- **理由**: 分析と作業は完了の定義が違う (分析は「問題ない」と分かれば PR 無しで閉じてよい)。種別が無いと、分析 session が PR を作ろうとしたり、結論を残さず done したりする。完了条件を script に置けば、LLM の判断に頼らず、結論を言わないまま閉じることを防げる (結論の置き場所は plan / issue。11 章)。
- **分析から修正へは同じ session で続ける**: 分析の結果「修正が要る」と分かったら、done して別の作業タスクを積むのではなく、`claude-task set T-n type=work` で種別を変えて同じ session で直す (worktree は Worktree Rule で切る)。閉じて積み直すと、ユーザーが一覧に戻って起動し直す手間が増え、新 session は調査の文脈を plan から読み直すことになる。別タスクに積むのは、別 repo の修正・複数タスクに分かれる修正・今はやらない修正だけ。投入時の分類 (GUI の haiku、`/hadou`) も、不具合の報告は質問形でも作業に寄せる (取り違えても、分析が作業に化ける経路があるので手戻りにならない)。
- **作業の進め方は brief が skill を指す (既定 `work-to-pr`、repo 専用は `local.json` で対応付け)**: 手順は長いので brief の 1 行に埋めず skill に置く。チーム共有の完走 skill がある repo では、その本文を dotfiles に移植しない (org 固有の名前を書けず、複製は本家の改訂とずれる)。代わりに個人ローカルの `~/.claude/local.json` (git 管理外。テンプレートは `claude/local.json`) の `workRunner.rules` に `{dir, skill}` を並べ、`claude-task brief` がタスクの dir と照合して skill 名を案内文に出す。照合を LLM に任せず script で決めるため md でなく JSON にする。チームの skill と個人の運用の差 (聞き返す場面など) は `notes` の文章で上書きする。一致しない repo は `work-to-pr` (汎用の最小ループ。レビューは `/code-review` に任せ、中身を複製しない) で回す。
- **完了手順の注入**: 担当 session への注入文は `claude-task brief` が種別ごとに決め、SessionStart hook はそれを出すだけ。種別の知識を hook と skill に分散させない。
- **自分がするレビューは作業**: 往復はあっても、自分が成果物 (レビュー) を出す点で作業と同じ。区分を増やすと分類で迷う。動作確認・検証は成果物が結論なので分析、環境への適用は Slack 報告で閉じるので作業。
- **依頼は status `waiting`**: 他者待ちは session が無くても続く状態のため、running とは別の status にする。`waiting_on` (相手・URL) を入れると waiting になる。他者待ちを依頼タスクにしておくと、それを blocked_by に持つタスクの「何待ちか」が一覧に出る (GitHub に書かれた待ちは引き続き claude-session-deps)。
- **epic の session は振り分けと進捗のルート**: epic は成果物を作る session ではなく、ユースケースごとに起動する親 session。`claude-task tree` で子と依存を把握し、子は epic の session から `/hadou parent: <epic> ...` で積み、着手できる子の起動 (`/hadou <n>`) をユーザーに提案する。自分では実装しない。そのため epic の queued は「着手可」ではなく「親 session が未起動」を意味し、一覧では通常タスクの「起動可能」と分けて「親 session 未起動」と出す (子が全部進行中でも epic の session は起動してよい)。done 後の「起動可能になったタスク」にも epic は出さない。
- **epic は 1 段、子が parent を持つ**: 子一覧を epic 側に保存すると parent と二重管理になるため、子の parent だけを保存し、子一覧・進捗は導出する。入れ子は持たない (tree と Slack 段落が 1 対 1 で単純)。epic 内の順序 (B の後に C) は既存の blocked_by で表し、`claude-task tree` が epic 内の最初の待ち先の下に字下げして見せる。
- **summary は epic に統合**: 機能ごとの段落 (summary) と epic は同じ「ユースケースのまとまり」を表すため、epic の子は epic 単位で Slack 段落を作る。summary は epic の見出しと、epic に属さないタスクの段落にだけ使う。既存の summary のまとまりは `/bankai` が epic 化を提案する (自動移行はしない)。
- **既定値**: `type` などが無い JSON は書き換えず、読むときに `type: work` などの既定値で補う (`JQ_NORM`)。

- **schedule (常設のスケジュール)**: done せず drop だけで閉じる 5 つ目の種別。local の定期実行を task 管理の一覧に載せるために分けた。
  - **前提 (local の cron の制約)**: Claude Code の `CronCreate` は session 内のメモリにだけ持ち (durable は無効)、REPL が idle のときだけ発火し、recurring は登録から 7 日で自動失効する。つまり「session を起動している間だけ回る」。定期実行を永続化するのではなく、「session を立てたままにする」ことを task 管理の対象にした。
  - **保存するもの**: cron 式 (`cron`、5 フィールド) と body (指示)。cron は session のメモリにしか無く 7 日で消えるため、再起動や失効のあとに同じ内容を再登録できるよう、正をタスクに置く。登録する cron の prompt は body の写しではなく「`claude-task show` の body を実行する」参照にし、body を直しても再登録が要らないようにする。
  - **失効の対処は session の再起動 (見張りは置かない)**: recurring は 7 日で失効するが、cron の正はタスク (cron・body) と plan (状態) にあり、session を起動し直せば brief が同じ内容で再登録するため、session 内に見張り cron を持たせない (見張り自身も 7 日で失効し、全 schedule を見る global な見張りにしても「どの session が回すか」が増えるだけ)。`claude-task armed <id> <job_id>` で登録時刻・登録した session を記録し、登録から 5 日以上の稼働中は一覧に「登録 N 日前: session を再起動」と出す。PC 再起動後は schedule を `/hadou <n>` で起動し直す。7 日を超えて PC を再起動せず稼働し続けるなら、再起動は人が行う (自動起動は「hook から session を自動起動しない」方針と衝突するため未実装)。
  - **回をまたぐ状態は plan に置く**: 担当 session が死ぬと context は消えるため、状態の正を plan `research-<topic>.md` (`plan_topic` で紐付け) に置き、毎回の最初に読み、最後に更新する。肥大化は許容するが、実行ごとの経過を追記し続けない: 「現在の状態」は毎回上書き、「履歴」は変化・判断・申し送りだけを既存の項目へ統合し、長くなったら古い項目を要約して圧縮する。
  - **done 不可**: 終わりが無いので `done` は拒否し、不要になったら `drop` する。完了条件が無いので worktree は切らず、epic の子にもしない (常設が epic の完了を妨げる)。日付ゲートも持たない。
  - **表示**: 通常の区分 (起動可能・保留など) には出さず、保留の下に「スケジュール」として分ける。状態は「稼働中 / 停止中」の 2 つだけ (session が生きていれば稼働中)。`next_json` (起動可能になったタスク) と Slack 報告には出さない (報告相手に意味が無く、進捗でもない)。
  - **PR の事実は script、運用依存の判断は session**: `claude-task prs` が、タスクの PR の state / merge / CI (pass・fail・pending・none) / 直近 2 件の issue comment を gh で取って JSON で返し、`--close` は全 PR merge 済みのタスクを done にして片付ける。これらはチームの運用に依存しない事実なので script に埋める。チーム固有のテスト報告や「作業残があるか」などチームの運用 (plugin・thread の規約) に依存する判断は埋めず、直近 2 コメントを材料として渡して、読む側 (schedule の session の body) が判断する。未 merge の close は done にせず報告だけにする。
  - **タスクには結果を持たない**: タスクのファイルに実行結果は保存しない (結果と状態は上の plan に置く)。

## 10. 日付ゲート (start_on / hold_until)

- **決定**: 「x/y から着手する」「x/y まで保留する」という日付の待ちを、`start_on` (開始日) と `hold_until` (保留期限) の 2 キー (YYYY-MM-DD) で保存し、表示時に今日と比べて `gate` (start / hold / due / 空) を導出する。
- **2 種類に分けた理由**: 意味が違う。開始日は「その日まで完全停止、当日から通常のタスクに戻る」で人の判断は要らない (例: リリース後に merge する PR)。保留期限は「その日まで催促も起動提案もしないが、当日が来たら人が決める」リマインダー (例: 顧客のフィードバック待ちを年末まで待つ)。前者は期限が来たら黙って「起動可能」に現れ、後者は期限が来たら「保留期限到来 (要判断)」として一覧の先頭に出て、催促する / done にする / `hold_until=` で延ばす のいずれかを人が決めるまで残る。
- **ゲート中の扱い**: 一覧の通常セクション (起動可能・依頼中・要確認・ブロック中) から外し、末尾の「開始待ち」「保留中」に日付付きで出す。`launch-spec` は開始待ちを拒否する (`/hadou <n>` でも起動しない。前倒しは `start_on=` で外す)。保留中は起動できる (催促文の作成など)。session が生きている running (返事待ち / 実行中) はゲートより優先して表示する (起動してしまったものは実態を見せる)。
- **Slack 報告**: ゲート中のタスクは優先度の段から外し、末尾の「保留」の段に同じ段落形式 (「お客さん名: 概要」) で、タスクごとに「(M/D から)」「(M/D まで保留)」を添えて出す。チームにとって「今は動いていない。いつから動く」が分かればよく、優先度の段に混ざると進行中に見える。
- **理由 (文章で代用しない)**: waiting_on や log に「12/31 まで保留」と文章で書くと、`/bankai` が催促を提案するか・`/hadou` が起動してよいかを文章から読む形になり、判定がぶれる。日付を構造に持てば CLI が決定的に判定し、期限到来も自動で先頭に出る。
- **既定値**: 2 キーが無い JSON は書き換えず、読むときに空で補う (`JQ_NORM`)。今日の日付は `CLAUDE_TASK_TODAY` で差し替えられる (テスト用)。

## 11. 閉じたタスクは一覧に残さない

- **決定**: `done` / `drop` した時点でタスクのファイルを消す。`.tasks/` 直下にあるのは未完了のタスクだけ。閉じたタスクは `.tasks/closed/<id>.json` に最小限 (title・種別・status・parent・blocked_by・prs・session・dir・閉じた日時) だけ残し、7 日で消す。
- **closed は ID で 1 件だけ引く**: 一覧系 (`ls` / `tree`) は closed を読まない。`show` / `line` は未完了に無いときだけ `closed/<id>.json` を読み、statusline は `closed/by-session/<session_id>` (ID への索引) から引く。全件を走査する経路を作らないので、溜まっても速度に影響しない。目的は、閉じたあとも担当 session の statusline に「何のタスクだったか」を出すことと、依存・PR を後から確かめられること。7 日は session が生きている期間の目安で、古い記録は `done` のたびに消す。
- **body・log・result は残さない**: 容量の大半で、どの表示からも参照しない。archive (全文の保管) は作らない。
- **一覧に残さない理由**: 一覧・statusline は表示のたびに全タスクを読んで導出する。閉じたタスクを残すと件数とともに読み込みが増え続け、表示が遅くなる (bash + jq 実装の頃は、数百件で jq への引数渡しが OS の引数長上限を超えて一覧が落ちた)。全文を archive に移しても溜まり続ける場所が変わるだけ。
- **知見は plan に置く**: context の把握は plan (と issue / PR) が主で、タスクは作業の入れ物。タスクを消して失われる知見があるなら、それは plan に書くべきものが書かれていない。分析の結論は done の前に `research-<topic>.md` か issue に書き、done にはその場所を渡す (result は出力に出るだけで保存しない)。
- **消えても壊れないための扱い**: 存在しない `blocked_by` は完了済みとして扱う (待ち先が消えたら起動可能になる)。epic の進捗 (子 n/m 完了) は子から導出できなくなるため、子を閉じるたびに epic の `kids_done` を 1 足して分子に使う。ID は `.seq` の連番で、消しても再利用しない。
- **検査は 1 つだけ**: 分析の `done` は、result が 100 字を超えるのに URL も plan のファイル名 (`research-<topic>.md` 等) も含まなければ拒否する。書く場所の判断は LLM、書いたかの確認は script という分担。plan への自動追記 (topic の判断を script に持たせる)、他の種別への検査 (PR や返答が記録になる)、plan の中身の検査はしない。local のタスク管理なので完璧は狙わない。
- **取り消せない**: 誤って done したタスクは戻せない (body と log は消える。title・依存・prs は closed に 7 日残る)。`set status=done` は拒否し、入口を `done` / `drop` に限る。

## 実装言語 (Node.js)

- `claude-task` は Node.js の単一ファイル (`bin/claude-task.mjs`。組み込みモジュールのみ、依存パッケージなし)。`bin/claude-task` は node を探して exec するだけの wrapper (GUI や hook は PATH が最小限のことがあるため、よくある置き場からも探す)。
- **bash + jq から移した理由**: 一覧 1 回でタスク・session ごとに jq や basename などの外部コマンドを数百回起動しており、約 2 秒かかっていた (GUI は 3 秒ごと、statusline は表示のたびに呼ぶ)。1 プロセスで読んで導出する形にして約 0.15 秒になった。残る外部コマンドは git / gh / tmux / t3 / ps だけ。
- 移植時は bash 版を正解として、全サブコマンドの出力・終了コード・書き出すファイルを突き合わせて一致を確認した。タスクファイルの形式とロック (`.lock` ディレクトリ) は変えていない。

## 12. 一覧のビューと GUI (bin/claude-task-gui)

- **ビューは CLI が組み立てる**: 一覧は「構造全体」(区分 → epic とタスク → epic の子) と「起動済み session」(生きた session を最後の応答が新しい順に平らに) の 2 種類。区分・並び・状態ラベル・補足・起動可否・最後の応答時刻は `claude-task ls --board-json` が 1 つのモデルに組み立て、GUI と `ls --board` (Markdown) はそれを描くだけにした。以前は GUI (Swift) が `ls --json` から区分を組み立て、CLI の既定表示 (状態別)・`--table` (平らな表) も別実装だったため、同じ規則が 3 か所にあった。規則を変えるときは `claude-task` の `board_model` だけを直す。
- **`--table` を廃止した理由**: T3 Code の thread でも GUI と同じ 2 種類を見たい (スマホから使う) が、平らな表は GUI と別の実装で並びも区分も違った。`/hadou`・`/bankai` が最後に貼る一覧は `ls --board` に置き換えた。引数なしの `ls` (ターミナル向けの状態別) と `--slack` は別の用途なので残す。
- **T3 では Markdown のリンクだけが移動に使える**: `--board` は locator が T3 の行のタイトルを `[タイトル](t3-thread://...)` にする。HTML に描き直すとリンクがスマホで遷移できない・戻る操作が一覧に飛ぶなど不便だった。tmux の行はリンクにならず末尾に `tmux` と出し、起動できる行 (`launchable`) は `/hadou <n>` を添える。畳む区分 (完了済み session・保留) は見出しに件数だけ出し、`--expand` で展開する。
- **最後の応答時刻は CLI が求める**: 生きた session の transcript (`projects/<cwd>/<session_id>.jsonl`) の末尾だけを読み、最後の assistant 発言の時刻を `last_response` に持たせる。transcript は追記のみなので、サイズが変わらない限り `.tasks/.cache/last-response/` の前回結果を使い、3 秒ごとの `--board-json` でも重くならない。並べ替えも CLI で行う (区分内は応答が新しい session を持つ行が先、epic は子を含めた最大で並べる)。
- **絞り込み**: `--all-sessions` を付けないと、移動先 (locator) の無い session (Claude app 等) をタスク外・完了済み・起動済み session の一覧から外す。GUI の「移動できない session も表示」はこのオプションに当たる (起動済み session 一覧の表示中は常に付ける)。

### GUI

- `claude-task ls --board-json` を 3 秒ごとに読み直して描くだけの SwiftUI アプリ。状態は持たない (導出する方針に揃える)。GUI が持つのは行の描画と、ユーザーが開いた / 畳んだ状態 (epic・区分の開閉。既定は JSON の `open` / `collapsed`)・検索だけ。
- ビルド: `bin/claude-task-gui/build.sh` (Command Line Tools の swiftc のみ。Xcode 不要)。`~/Applications/ClaudeTaskGUI.app` ができる。コードを変えたら再実行し、起動中なら終了してから開き直す。Slack 報告の形式 (優先度 4 を件数に畳む、スケジュールを出さない等) には揃えず、一覧用に全区分を出す。
- 起動: `open ~/Applications/ClaudeTaskGUI.app` (Finder / Spotlight からも可)。自動起動は設定していない。
- 表示は 2 層。1 層目は区分 (タスク外 / 完了済みタスクの session / 優先度 1〜4 (その他を含む) / 保留 / スケジュール)、2 層目は epic とタスクで、epic だけ子を開閉できる。epic の子は epic の priority の区分に入り、日付ゲート中は「保留」に入る (Slack 報告 `ls --slack` と同じ振り分け)。完了済みタスクの session は元の位置 (親が未完了の epic ならその子、無ければ priority の区分) に戻す。
- 下部の「起動済み session 一覧」は `sessions` を描く (区分をやめて生きた session だけを平らに。タスクの有無を問わない)。
- 行のクリックは `claude-task focus <T-n | session_id>` を呼び、返った JSON で分岐する。tmux は pane の選択と client の切り替えまで CLI が行い、GUI は client を持つ端末アプリの前面化 (Terminal.app なら該当 tab) だけ、T3 Code は `web_link` を開くだけ。session の無いタスクは ▶ (`launchable` の行) で `claude-task launch` (単独の指示は `spawn`) を呼び、返った JSON が tmux なら `focus --tmux <target>`、T3 なら `web_link` を開く。backend は `CLAUDE_TASK_BACKENDS` の順で、失敗時は CLI の stderr をメッセージに出す。
- **GUI に残る処理は、描画と端末アプリの前面化と URL を開くことだけ**。移動先の有無・backend の判定は行の `locator` (移動できなければ null)、起動できるかは `launchable` を使い、GUI は registry も tmux も transcript も直接読まない。`launchable` は「移動先が無い」うえに「紐付いた session が生きていない」ことも条件にする (生きているのに移動先が無いタスクを起動すると、動いている session を置き去りにして二重起動するため)。その行は GUI がボタンを無効にし、ツールチップで理由を出す。T3 Code の session も移動できる行として出す (アイコンが tmux の terminal と区別される)。
- `ls --board-json` の形を変えたら `main.swift` の Decodable と `ls --board` (`board_md`) も合わせる。

## 13. 未実装

- claude-session-deps の graph にタスク層を足す。PR が merge されたらタスクを done 候補として表示する。
- `.deps` の pr/remote 宣言をタスクの `blocked_by` に吸収する。
