# Task 管理システムの設計思想

> このドキュメントは claude-task / `/hadou` / `/bankai` を変更する時に読む。通常セッションで読む必要はない。全体の形 (積む・仕分ける・消化する・確かめるの一周と、人に残る役割) は `task-cycle-design.md`。

対象コンポーネント: `bin/claude-task` (入口の wrapper。実体は `bin/claude-task.mjs`) / `claude/skills/hadou` / `claude/skills/bankai` / `claude/skills/delegate` (`task:` 引数) / `t3/workflows/` / `bin/claude-pr-board` / `bin/claude-task-gui` / `claude/hooks/init-session.sh` (タスク紐付け) / `claude/settings.base.json` の `statusLine` / `claude/rules/task.md`。

## 1. 位置づけ

- session を repo ごとに手動で立てる運用だと、入口が分散し、残タスク・依存・待ちを横断で見る場所がない。
- PR 一覧 (`claude-pr-board`) が「自分の PR」起点で次にすることを見るのに対し、こちらは「依頼 (タスク)」起点。依頼 → 振り分け → session → PR を追う上位層。
- 依存は一方向: PR 一覧は claude-task の出力 (タスク・前提待ち・保留) を読む。claude-task は PR 一覧を知らない。

## 2. 状態の正はファイル、書き込みは CLI のみ

- **決定**: `~/.claude/plans/.tasks/T-<n>.json` を正とし、書き込みは `claude-task` 経由に限定する。
- **理由**: skill ごとに LLM が直接ファイルを書くと、表記ゆれ (status の値など) と同時書き込みによる破損が起きる。スキーマ・状態遷移・採番を script に固定すれば、その上の skill は自由に足せる (plan INDEX を shell で決定的に生成するのと同じ思想)。
- **JSON を選んだ理由**: md + frontmatter は bash/awk のパースが壊れやすいため使わず、jq でも読める JSON にする。人間は `claude-task show` / `ls` で読む。
- **保存場所**: `~/.claude/tasks/` は Claude Code 本体が使用中のため避け、`.active` と並ぶ `~/.claude/plans/.tasks/` に置く。dotfiles の git 管理外。
- **排他**: 全書き込みを単一の mkdir ロック下で実行し、tmp + mv で置き換える。60 秒超のロックは残骸とみなして奪う。

## 3. 保存する状態と導出する状態

- **保存**: 意図と関係 (依頼文、type、parent、dir、priority、blocked_by、担当 session、PR、waiting_on、status = inbox/queued/running/waiting、epic の kids_done)。閉じたタスク (done / dropped) は保存しない (11 章)。
- **導出 (保存しない)**: epic の子一覧と進捗 (子の parent から)、running タスクの未完了の待ち先 (blocked_by。session が先に動いていても一覧の補足に出し、session が終了していれば「要確認」ではなく「ブロック中」に寄せる)、session 名 (registry の現在値を優先。SessionStart の link 時点では registry に name が未登録のことがあるため、保存値は fallback)、session の生死・busy/idle (`~/.claude/sessions/*.json`、非公式フォーマット)、ブロック中か (blocked_by の status)、repo 名 (dir の git-common-dir)、プロダクト group (`CLAUDE.local.md` の Plan Group mapping)。
- **理由**: 導出できる値を保存すると実態とずれる。idle をそのまま「ユーザーの番」と表示するのは近似 (単に作業が終わっただけの idle もある)。
- **title は人に伝える名前**: 日本語 10-30 字の短い名詞句で、issue 番号・repo 名は入れない (repo は表示時に導出、番号は body)。報告文ではタスクを番号ではなく title で呼ぶ (番号だけではユーザーに伝わらない)。CLI は長さの目安外を警告のみ (adopt の仮 title が session 名になるため拒否しない)、title 変更は旧値を log に残す。
- **priority は作業の分類**: 1 復旧 (アラート・脆弱性・テスト復旧) / 2 優先 (問い合わせ・レビュー) / 3 目標 (月目標・顧客約束を含む戦略的作業。表示ラベルは「3 月」と読まれないよう「目標」) / 4 その他 (今ではない)。priority は起動の順を決めるだけで、起動できるかどうかは依存 (blocked_by) と日付ゲートだけで決まる (4 も起動可能に並び、順が最後になる)。CLI の既定は、epic の子なら epic の priority (子だけ 4 のままだと、進行中の epic の子だけ順が後ろに回るため。子ごとに変えたいときだけ明示する)、それ以外は 4 (未分類を急ぎ扱いしない)。引き継ぐのは追加時だけで、epic の priority を後から変えても子には波及しない。優先度変更は旧値を log に残す。
- **customer / summary は報告用** (epic の子は epic の summary / customer で段落を作る。§9): Slack 報告の相手 (チーム) にとってタスク番号・session・作業状態や細かいタスク名は意味がなく、知りたいのは「どの優先度で、どのお客さんの、どの機能を進めているか」。そのため `ls --slack` は優先度で見出しを切り (epic の子は子自身の priority ではなく epic の priority の段にまとめる。子の priority は段落内の並びにだけ使う。そうしないと子の優先度がばらける epic の見出しが複数の段に重複する)、summary (機能) ごとに「お客さん名: 概要」の段落を出す。段落内のタスクは依存 (blocked_by) が分かるように、待っているタスクを待ち先の下に字下げして並べる (段落外の待ち先は「(「…」の後)」)。タスクが 1 件だけで段落外の待ちも無い段落は見出し行だけにする。優先度 4 (その他) は段落に展開せず「4 その他 N件」の 1 行へ畳む (epic は子の数に関わらず 1 件)。保留は優先度を問わず末尾の保留の段に出す (10 章)。表示するタスクが 0 件の段・段落は見出しも出さない (inbox の dir 未定は未振り分けなので報告に出さない)。customer は特定顧客に紐づかない作業を「全体」、未確認を空 (表示「未確認」) として区別する。
- **ID に分類を入れない理由**: 追加時点では dir 未定のことがあり、複数 repo 跨ぎや途中移動もある。分類 (group / repo) は表示時に dir から導出し、一覧の各行に `[group/repo]` として出す。

## 4. 解放と回収はコマンド、状態は常に claude-task

- **決定**: 作業タスクの解放 (起動) は `claude-task dispatch --launch`、PR の片付けと機械的な残件の差し戻し (回収) は `claude-task collect` が行い、T3 Code の workflow が定期実行する (下の「定期実行は見える場所に置く」)。ただし、解放を定期実行するのは卍解中だけ。常駐する秘書 session は置かない。
- **起動は人が指示したときだけ (優先度 1 を除く)**: 新しい作業を始めるのは、`/hadou <番号>` (指した件)、`/bankai` (卍解。期限か終了の指示まで、空いた枠に起動し続ける) のどちらか。PR の merge は人がするので、指示の無いときも起動し続けると、見る側が追いつかないまま ready の PR が溜まるため。優先度 1 (復旧) だけは、付けたこと自体を指示とみなし、いつでも見張りが始める。積むこと・見張り (止まった作業の復旧と自己修正)・回収 (起動済みの作業を ready まで進める、タスクの無い自分の PR を引き取る) は、積んであるタスクに着手するものではないので常に動かす。
- **理由 (session に持たせない)**: session の中の CronCreate は session が生きている間しか回らず 7 日で失効する。会話コンテキストに状態を持たせると compact / 終了で失われる。解放の判断 (枠を数える・並べる・起動する) に LLM は要らないので、CLI が毎回状態を読み直して差分だけ動かす。途中で落ちても次の回が拾う。
- **ワークフロー基盤を入れない理由**: 状態の正が 2 つになる (タスクファイルと基盤のチェックポイント)。実装やレビューは session の中で起きるので、外側の基盤からは段を強制できない。段を守るのは `claude-task stage` (§5) で足りる。
- hook から session を自動起動することはしない (挙動が見えにくい)。自動起動の入口は dispatch と、collect の差し戻し (session も thread も無い PR、枠の中で止まっている作業、タスクの無い自分の PR の引き取り) に限る。
- **PR の残件を数えるのは ready の PR だけ**: draft は作業中で `/work-to-pr` の担当なので、残件 (CI・review thread) は数えない (別の自動処理が人に引き渡した draft だけは扱う)。開始待ち・保留中 (start_on / hold_until 前) のタスクは PR も読まない。待ち先 (blocked_by) が未完了で、その PR もまだ ready でないタスクは、merge 済みの片付けだけ行い、残件は数えない (上流の結論で PR の中身が変わりうるので、今の PR を直させない。待つ間は回収の対象外なので要確認にも出さず、前の要確認も捨てる。待ち先が閉じれば次の回から数え直す。日付の決まらない保留を日付ゲートで代用させない)。
- **回収の判断は担当 session に任せる**: collect が数えるのは CI の fail、未 resolve の review thread (最後が PR 作者の返信なら相手待ちとして数えない。bot の thread は待つ相手がいないので resolve まで数える)、conflict、check の `gaps` (評価報告の件数など。報告が無いものも、CI が終わっていれば数える) で、直すか人に残すかは依頼を受けた session が決め、`claude-task log <id> "回収: 人に残した: ..."` で返す。歯止め (同じ残件に再送しない、1 PR 3 回まで、人に残した・1 日変化なしは要確認) は CLI が持つ。repo 固有の残件・保留の判定と、依頼で使わせる skill は `~/.claude/local.json` の `collect.rules` から注入する (dotfiles には固有名詞を置かない)。
- **直しの依頼は順番待ちの列を通す**: ready の PR は枠に数えないので、まとめて merge して base が動くと、残った PR すべてに一度に残件が出る。全部に届けると session とビルドが一斉に動いてマシンのメモリを使い切るため、列に積んで同時に 3 件まで届け、空いた分を 5 分ごとに流す。merge 後の片付けも同時に 3 件までにする。人がまとめて決めた直しも `claude-task collect --ask` で同じ列に載せる。PR が ready のままでも残件としては見えない依頼なので、列を作り直す回収では消さない。順番待ちが進まないかの見張りは、列を流せた時間 (平日 9〜23 時台と卍解の間) だけを数える。流さない時間まで数えると、夜や週末をまたいだだけの列を停止と誤るため。
- **分析は別の枠で自動起動する**: 卍解中だけ、優先度 2 以上の分析と、issue から積んだ分析を 1 つずつ起動する (優先度 1 はいつでも、枠に関係なく起動する)。分析には PR が無く「PR が ready になるまで」で数えられないので、作業の枠に混ぜない。結論が出て done になるか、人の答え待ちになれば枠が空く。自動で起動した分析は作業に変えず、結論を残して閉じる。実装は作業として積み直し、作業の枠とモデルで行う。
- **実環境を見ないと決まらない issue は、積むときに分析にする**: 着手後に実環境を調べ始めると、無人の実行が権限やログイン切れで止まり、PR の範囲も定まらない。判定コメントの見出しか LLM で見分け、結果が issue に書かれたら、次の補充が作業として積む。入口の label は増やさない (チームの運用に影響するため)。
- **その他 (優先度 4) は、すぐ終わるものから**: 積む前に issue ごとに、人が見ずに merge できそうか (基準は PR 一覧の止める理由) と大きさを LLM で判定し、小さくて見ずに merge できそうなものから積み、起動する。判定はローカルに持ち、issue が更新されたときだけやり直す (1 回に 10 件まで)。毎回読み直すと token を使い、label に書くとチームの運用に影響するため。
- **マシンが固まりかけたら起動を止める**: load・swap・ディスクの空きが限度を越えている間は、新しい作業の起動と直しの依頼を止め、見張りが人に知らせる (続く間は 1 時間に 1 回)。数の上限だけでは 1 件ごとの重さの違いを吸収できないため。動いているものは止めず (途中の作業を失う)、復旧の作業だけは起動する。
- **読めないことを、状態の変化とみなさない**: PR や thread を読めなかった回は、止まったとも続いているとも判定しない。枠の計算には前に読めたときの PR の状態を使う。読めないものを「ready でない・終了した」に倒すと、通信の不調の間に ready の作業がすべて枠に戻り、起動が止まったうえに誤った復旧が始まるため。30 分続いたら、読めないこと自体を 1 件として調整役に渡す (認証切れは待っても直らない)。
- **停止の検知とリマインドは thread を起点にする**: 見張りは、枠の中の作業に加えて、T3 の開いている thread すべてを見る。エラー・動かないものは調整役が復旧し、返事待ちは人に知らせる (1 日 1 回)。タスクを起点にすると、ready になった後の直し、分析、タスクの無い thread の停止に誰も気づかない。人が中断した thread と settle した thread は、止める意思があるとみなして触らない。
- **作業以外のタスクは、人にまとめて知らせる**: 分析・依頼・epic は自動で起動しないので、放置されても誰も気づかない。保留の期限が来たもの、待ち先が終わったもの、止まったままの分析、子が終わった epic を 1 日 1 回、1 通で知らせる。1 件ずつ鳴らすと、見なくなる。
- **届け方は 1 か所**: タスクの担当 session への連絡は `claude-task send` に寄せる (tmux なら idle のときだけ入力、T3 Code なら thread に送る。実行中・聞き返し中には送らない)。回収はここを通す。片付けだけは結果 (作った issue) を受け取るので、workflow の agent step で担当 thread に続きを頼む。

### 定期実行は見える場所に置く

- **決定**: 定期実行の「いつ・何を」は T3 Code の workflow 定義 (`t3/workflows/`) に書く。定義・実行ごとの結果・skip の理由が T3 の画面に出る。中身の処理は `claude-task` の CLI のままで、LLM を使わない step として呼ぶ。
- **reload で中断した step は、走っている子を引き継ぐ** (`_lib.ts` の `sh`): `t3/workflows/` を編集すると実行中の step は中断されてやり直されるが、子プロセスは残る。2 つ目を起動すると副作用が二重になり、子を止めると途中で終わる (依頼を送って状態を書く前など) ので、止めずに、やり直しに同じ子の結果を渡す。同じ子とみなすのはコマンドと env が同じとき。workflow に書いた依頼文のように編集で変わる値は、`cli` の `texts` で渡して比べない。
- **理由**: launchd や session の `CronCreate` に置くと、何がいつ動いて何を返したかがログファイルか session の中にしか残らず、動いているのかどうかが見えない。
- **文面も定義に置く**: session に頼む対応の方針 (どこまで直し、何を人に残すか) は定義ファイルに書き、`claude-task collect --instructions` で渡す。CLI は既定の文面を持たず、PR ごとに変わる部分 (残件の一覧、repo ごとの対応手段、終わりの記録) だけを足す。定義には T3 の画面で読んで意味のあること (何を・いつ・どう頼むか) だけを書き、導入手順や設計の経緯は書かない。
- **人への確認と片付けも定義に置く**: `claude-task` は残し、タスクの状態の読み書きと PR の点検だけを受け持つ。点検の結果を受けて何をするかは定義の step にする。
  - 要確認に移した PR は、Mac に通知して実行を終える (`claude-task notify --task`)。workflow の確認 step (質問) は使わない。人が指示する場所は担当 session で、質問は workflow の画面にしか出ず、外から飛ぶリンクも無いため。通知をクリックすると担当 session に移る (T3 の thread か tmux の window。無ければ PR)。残ったまま日をまたいだら 1 日 1 回また通知する。一覧は `claude-task collect --holds` (理由と日数)。
  - 担当 session が終了していて thread も無い PR は、要確認にせず、タスクの repo で T3 の thread を起動して続きを頼む (1 回 1 件)。
  - 枠の中 (起動済みで PR が ready になる前) で止まっている作業も回収が拾う。起動した session が PR を出さずに止まると、枠が埋まったまま解放が止まるため。idle の session には続きを頼み (ゴールは ready。1 回 2 件まで)、終了済みはタスクの dir で起動し直し、聞き返し中は要確認にする (ready の PR の残件でも同じ)。2 日以上動いていなければ、作業 branch の pull と base の merge から始めさせる (rebase と force push はさせない。同じ branch にクラウドの自動修正や人も push するため)。「動いていない日数」は session の記録の最後の発言で数える。
  - **時間帯で止めるのは、新しく始めることだけ**: 起動済みの作業は、`/hadou` で起動したものも含めて、時間帯の外でも回収 (`collect --started`) が ready まで進める。夜や休日に人が起動した作業が、途中で止まったまま次の営業日まで残らないようにするため。片付け・ready の PR の直し・PR の引き取りは、時間帯の中 (か卍解中) に行う。
  - 枠の中の作業は、進んでいる限り (段か commit が変わる限り) 頼み続ける。進まなければ 2 時間以上あけて頼み直し、進まないまま 3 回か通算 10 回で要確認にする。1 回の依頼で直り切らないのが普通で、回数だけで打ち切ると ready の手前に溜まるため。
  - **基準を満たした draft は回収が ready にする**: CI が通り、conflict と未 resolve の thread が無く、check の `gaps` (評価報告の件数など repo 固有の基準) が空なら `gh pr ready` を実行する。直した session が終わったあとや、クラウドの自動処理が直したあとに、切り替える担当がいないため。session が動いている・聞き返し中・要確認の作業と、title が WIP の PR は触らない。答えの出ていない「人に残した」がある作業は、回収が依頼を送る前に残したものでも触らず、要確認にする (枠の数え方と同じ判定にし、枠から外れた作業を回収だけが進めないようにする)。ready から draft に戻された PR も ready にしない (戻した側の判断を上書きしないため。足りないものが無ければ要確認にし、`collect --release` で外すと次の回から ready にする)。check が `gaps` を返さない repo は機械では判定せず、session が切り替える。merge は人が行う。
  - **タスクの無い自分の PR も対象にする** (`collect.rules` に一致する repo だけ)。基準を満たした draft は ready にし、1 日触られていない「足りない draft」と「残件のある ready の PR」は、タスクにして session を起動する (1 件ずつ)。clone の場所は `collect.root` から引く。
  - **ready の PR にも draft と同じ基準を当てる**: ready にしたあとで conflict や評価報告の指摘が出ても、CI と thread だけを見ていると拾えないため。評価報告が無い ready の PR も残件に数え、報告を付けて指摘が 0 件になるまで進めさせる (報告なしのまま ready になった PR が、確かめられないまま残るため)。CI が実行中の間は、CI が報告を付けることがあるので待つ。直すときは ready のままにする (draft に戻すとレビュー中の人に影響する)。
  - **直近 30 分に動いた idle の session には頼まない**: background の compile や CI の結果待ちでも idle に見えるため。止まったとみなすのは、30 分発言が無いとき。
  - **session が終了していても、続きを T3 が持っていれば idle と同じに扱う** (見張りと回収の両方)。T3 は待っている間に session のプロセスを終了し、CI などが動けば thread を起こす。起きるときは thread の run が先に始まり、session は遅れて registry に載るので、registry だけでは止まったと言えない。thread に実行中の run・PR の見張り・予約のどれかがあれば続いているとみなし、終了だけで重ねて頼まない。実行中の run があれば、最後の発言と thread が動いた時刻の新しい方から「動いていない時間」を測る。run が残ったまま落ちたものは、この時間が長引くので拾える。session の中の待ち (background の処理) は終了と一緒に失われるので、数えない。
  - **委ねた先の子 thread が動いている間は、親の run が続いているのと同じに扱う**: `delegate_task` で子に委ねた親は turn を終えて待ち、子が終われば T3 が起こすため。thread の状態を読む 1 か所 (`threadState`) で親と子をまとめ、見張り・確認待ち・依頼・ready への切り替えのどれも親子を区別しない (判定ごとに条件を足すと、足し忘れた判定が誤る)。「動いていない時間」は子が動いた時刻でも測るので、子が長く動かなければ拾える。子が失敗・停止していれば、親に待ちが残っていても動いているとはみなさない。session のプロセスの中の subagent は数えない。
  - **担当 thread を起こす予約 (T3 の scheduled task) が残っている間は、止まったとみなさない** (見張りと、枠の中で止まっている作業への回収)。夜間の実走などを予約して待つ作業は、時刻になれば T3 が続きを起こすため。予約の時刻を 5 分過ぎても動いていなければ、止まったものとして拾う。ready の PR の残件は予約と関係なく直せるので、予約があっても頼む。API エラーで止まったものも拾う。t3 の CLI には予約を読む手段が無いので、T3 の DB (`userdata/statev2.sqlite`) を読み取り専用で引く。非公開の形式なので、読めない・形が変わったときは予約なしとみなす。CLI で読めるようになったら置き換える。
  - **他人の PR には触らない**: タスクに他人の PR を紐づけていても、merge 済みの片付けだけ行う。
  - **触らなかった PR は「様子見」に理由つきで出す**: 黙って飛ばすと、判定の誤り (終わった CI の status が実行中のまま残り、draft が対象から外れ続ける、など) に気づけない。
  - 要確認は、残件か commit が変わると自動で外れる。人が外すときは `claude-task collect --release`。
  - 要確認のまま session が閉じられたら、ready になっていない作業は要確認を外して続きを頼む (置き去りにしない)。閉じた、とは tmux の session が終了して thread も無い / thread が対応済み (同じ thread に送る) / thread がアーカイブ済み (T3 の thread を起動し直す) のこと。前の session が人に残した一言は新しい thread に渡す。ready の PR の要確認と、draft に戻されたことによる要確認は、閉じても外さない。要確認にする前に session が終了している「人に残した」は、一言を添えて起動し直す。
  - 起動し直しに回数の上限は置かない (止まったままより、動かし続けて失敗を見せるほうがよい)。代わりに、点検・送信・起動の失敗は見送りに混ぜずエラーとして数え、中身が変わった回だけ Mac に通知する (同じエラーが続く間は鳴らさない)。
  - PR がすべて merge 済みのタスクは、workflow が担当 thread に残の issue 化と settle を頼み、そのあと `claude-task done` で閉じる。残は担当 thread の文脈にしか無いことがあるので、ここで issue にしないと失われる。settle を同じ依頼に含めるのは、thread に連絡すると settle が外れるため。頼めなくても done は進め、残を確かめられなかったことを人に知らせる。thread は途中で閉じることがあり、閉じても done を意味しない。done と判定するのは PR がすべて merge 済みのときだけ。片付けは回収とは別の workflow にし、同じタスクには 1 回だけ始める。
- **名前は一周の中の位置で付ける**: workflow の名前は「<場面の 1 字>-<目的>」にする (積 / 仕 / 消 / 確。`task-cycle-design.md` の 積む / 仕分ける / 消化する / 確かめる)。T3 の画面で、どの位置の定期実行かが名前の頭で分かる。場面は、その仕事が残すもので決める: やること = 積 (監視・見回り・見直しを含む)、着手できるかの判定 = 仕、ready の PR = 消、ready の後の取り込み = 確。人への通知はどの場面でも起きるので、場面にしない。道具の名前 (`claude-task`) は入れない。
- **目的ごとにファイルを分ける**: ファイル名は「<場面の英語>-<目的>.ts」にする (stack / sort / digest / verify)。共有する部品は `_lib.ts` に置く。別の workflow から始める workflow (回収が始める片付け) だけは、file をまたいで呼べないので同じ file に置く。

  | workflow | file | 中身 |
  |---|---|---|
  | 積-見つける | `stack-find.ts` | `claude-task intake --add`。入口 (`intake.sources`) を見て、着手できる issue をタスクに積む。起動可能なタスクが上限 (`intake.max`、既定 50) に達していれば積まない (消化が詰まっている間に積みすぎないため)。人が積む分に上限は無い |
  | 消-解放 | `digest-release.ts` | `claude-task dispatch --launch`。卍解中だけ、枠に空きがあれば起動する |
  | 積-止まっているタスク | `stack-tasks.ts` | `claude-task remind`。作業以外のタスクの放置を 1 日 1 回知らせる |
  | 消-回収 / 確-片付け / 消-直しの順番 | `digest-collect.ts` | `claude-task collect`。残件の差し戻し、要確認の通知、merge 後の片付け |
  | 積-見張り | `stack-lanes.ts` | `claude-task lanes --take`。止まったレーンと定期実行を見つけ、必要なときだけ調整役の agent を起動する。仕組みの不具合は自己修正に積む |
  | 積-指示の見直し | `stack-instructions.ts` | agent が週に 1 回、この repo の指示 (AGENTS.md・rules・skills・設計文書・定期実行の依頼文) を `organize-config` の review で見直す。直しは別の agent・別のモデルが、修正前と修正後を同じ場面で試し比べて監査し、悪くなった所は戻す (直した本人は、削った文が効いていたことに気づけないため)。push と、決まりの意味が変わる案は人に渡す |
  | 積-ルーチンの見回り | `stack-routine-watch.ts` | agent がクラウドのルーチンの最新結果を見て、失敗と確認待機だけ通知する。頼む文面は定義に書き、結果を置くページと除外するルーチンは `routineWatch` で注入する |
  | 確-PR 一覧 | `verify-pr-board.ts` | `claude-pr-board`。自分の ready の PR を「次にすること」で分けてページ (`t3/pages/status-board.html`) に出し、自動候補と要確認が増えたら通知する。検索条件・ページ・repo 固有の合図は `prBoard` で注入する |

- **制約**: workflow は T3 の Labs 機能で、T3 が動いている間だけ実行される。起動条件に cron 式は無いので、間隔で起動して時間外は定義の中で skip する。

### ルーチンと skill の棲み分け

- **決定**: ルーチン (定期実行。T3 Code の workflow でもクラウドでも同じ) は「いつ・どれを」を持ち、skill は「1 つの対象をどう処理するか」を持つ。
  - ルーチンが持つもの: 頻度、対象の選び方 (誰の PR か、どの状態か、除外条件)、1 回の件数や回数の歯止め、対象ごとに呼ぶ skill の名前。
  - skill が持つもの: 対象 1 件 (PR / issue / タスク) を受け取ってからの手順と、終わり方 (完了、または止めた理由を対象に残す)。
- **ルーチンに書かないもの**: 1 対象の処理手順。ルーチンの本文に手順が育ったら skill に移す。
- **skill に書かないもの**: 対象の探し方と頻度。skill の中で一覧を取って回さない。手動で 1 件だけ呼んでも同じ結果になるようにする。
- **理由**: 対象は頻度とあわせて選ぶことが多い (毎時は自分の PR だけ、日次は全件、のように変える)。選び方が skill の中にあると、頻度を変えるたびに skill を書き換えることになる。処理が skill にあれば、同じ処理を別の頻度・別の対象のルーチンから呼べて、手動でも試せる。
- **どちらも単機能にする**: 1 つのルーチンは 1 種類の対象を 1 つの skill に渡す。直す・評価する・conflict を解消する、を 1 本に混ぜない。
- **この棲み分けを守るのはチームで運用する領域**: 共有のルーチンと skill は、別の人が別の頻度・対象で使うので疎結合に保つ。dotfiles (個人の定期実行) は逆に、対象の選び方・数え方・歯止め・依頼文を `claude-task` のコマンド (collect など) にほぼ全部埋め込んでよい。汎用の skill に分けない。session が生きている場所に `claude-task send` で届けられれば、コマンド単独で回るため。
- **チームの領域とは印でつなぐ**: 共有のルーチンが人に引き渡した PR (ラベルとコメントの印) を、collect が `collect.rules` の `handoff_label` と check で読む。向こうの手順書や skill には手を入れない。向こうの環境で検証できなかった分を、ローカルの session に 1 度渡す。タスクに紐づかない引き渡しは、ほかの残件と同じくタスクにして引き取る。
- **溜まるものはページ、その場で動くものは通知**: 1 件ずつの Mac 通知はクリックで担当 session に移るためのもので、溜まった PR の全体は見えない。全体は PR 一覧のページで見る (ルーチンの実行結果と同じページの別タブ)。PR が ready になったことは 1 件ずつ通知せず、PR 一覧の通知にまとめる (件数が多く、人の対応が要る通知が埋もれるため)。
  - **基本は自動でマージし、止める理由がある PR だけを人が見る**。「見なくてよい型」を並べる方式は、型に無い安全な変更がすべて人に回り、PR の数に人が追いつかないため。止める理由の定義は `claude-pr-board` の `STOPS`、止める理由にしないものは `PASS` だけに置く。
  - 止める理由の見つけ方は 3 通り。**確定** (DB migration や API定義のように、差分のファイルから機械で決まる。LLM は外せない)、**合図** (外部キー制約の無効化や、入口のテストからの DB 利用のように、機械が疑わしい行を拾い、LLM が止めるか止めない根拠を書くかを必ず答える)、**判断** (LLM が差分を読む)。人が差し戻した作りは、できるだけ合図にする。LLM の読み方に任せると回によって見落とすため。
  - 判断は head と評価報告が変わるまで使い回し、変化の無い回は LLM を動かさない。合図を足すと、当たった PR だけが判断し直しになる。
  - 基準は、どの repo・機能にも通じる「変更の型」だけにし、git で管理する。repo 固有の合図 (クラス名など) は git 外の設定 `prBoard.signals` に置く。
  - 基準は使いながら直す。人はページで PR ごとに「止めるべき」「自動でよい」を理由つきで付け (その PR にはすぐ効く)、LLM がそれと実績 (候補のまま閉じた、止めたのに中身を変えずに merge した) から見直し案をページに出す。人が session で採否を伝え、採用したものを commit する。人が決めた基準と試し中の基準は `fixed` で分ける。
  - **アプリの外に状態を持つものとの連携は、設定やフラグで閉じていても止める**。マージでは動きが変わらなくても、インフラの準備や設定の投入が後に残り、誰もやらなければ完成しないため。定義のファイル (インフラ、環境ごとの設定) は機械だけで確定する。
  - **マージ後に残る作業は、追う issue があるかまで見る**。PR 本文に書いてあるだけの作業は、マージすると見えなくなり、同じ対象への次の変更がその後ろで詰まるため。行き先の issue が無い・閉じているときは機械が止める。同じ定義を変える PR どうしも並べて見せる。定期実行が担当の session に issue への切り出しを頼み (`leftover`)、本文に行き先が書かれたら判断し直す。これから作る PR には、起動時の指示で同じことを求める。
  - **見送った課題が残るかも見る**。issue の切り出しと実装を自動で進めると、途中で親の目的が抜けることがある。目的の一部を見送った PR は merge してよいが、issue が閉じたあとに残りを追う open の issue が無ければ止める。親 issue の書き出しと、PR 本文の採らなかった案・やっていないことを材料に渡す。
  - 見送った見直し案は `decline` で理由と一緒に残す。残さないと、同じ案が次の回にまた出るため。
  - session で差し戻したときは `claude-pr-board stop <基準> <メモ> <id>` で実例として残す。次の判断の材料になる。
  - 自動候補は提案で、merge は人がする。
  - 評価報告の読み取りは repo ごとに違うので、回収と同じ `collect.rules` の check に寄せる (`report` に、残っている確認と判断の材料を決まった形で返す)。check が無い repo は、PR の事実と差分だけで判断する。
  - PR の前提は、stacked の土台・blocked-by の issue・タスクの blocked_by から機械で拾い、本文で触れている PR のどれが前提かは LLM が決める (言葉の決め打ちでは、後続や関連と区別できないため)。
  - 画面の確認は、失敗すると主要な動線が止まる・データが壊れる・見えてはいけないものが見えるものだけをマージ前にする。残りはマージ後に回し、merge されたら「リリース前の確認」に移して忘れないようにする。

## 5. 枠と段。小回りは hadou、解放は bankai

- **枠**: 同時に進める作業は既定 5 (`bankai on --slots <n>` で変える)。数えるのは「session を起動してから PR が ready になるまで」の作業 (work)。出入りは PR の状態だけで決める (PR なし・draft = 枠の中、全 PR が draft でない = 枠を出る)。session の生死は問わない。人の確認待ちと日付ゲート中は数えない。
- **卍解**: 卍解 (`claude-task bankai on`) の間だけ、空いた枠に次の作業を起動し続ける。人の確認待ちの作業は枠に数えず、人が答えられない時間も回し続ける。確認待ちで枠を埋めると、答えるまで全体が止まるため。時間帯でも止めない。進みすぎを抑える歯止めは期限 (既定 24 時間) で、過ぎれば通常に戻る。枠の数え方は通常も同じで、違うのは新しい作業を起動するかどうかと、確認待ちを知らせる時機だけ。
  - 「人に残した」は、回収が 1 つの PR について頼んだ依頼への返事なら、その PR の件として扱う。タスクの log の最後だけを見ると、1 つの PR の「解消」が、タスク全体の確認待ち (merge や利用者への確認など) まで消し、枠を占めるため。
  - 担当 thread の続きが 30 分以上先に予約されている作業も、枠から外す。夜間の実走を待つだけの作業が、何時間も枠を持ったままになるため。予約の時刻が近づけば枠に戻る (一時的に枠を超えるが、次の起動が止まるだけで、動いているものは止めない)。
  - 担当 session は、`/hadou`・卍解のどちらで起動しても自走する。確認を挟まず保守的な案を選んで理由を PR に書くよう指示し、取り消せない操作 (本番、削除、社外への公開) と権限不足だけを人に残させる。PR の merge が人の確認の場として残るので、PR の中で閉じる判断は任せてよい。人に残したものの通知は、通常はその都度届く。卍解中は、卍解の範囲の作業の通知を止め、通常に戻った最初の回収でまとめて知らせる。
  - 状態はファイルに置き、引数にしない。手動の `/bankai` と定期実行の解放・回収が同じ状態を読むので、session を開いておかなくても回り続ける。
  - 確認待ちに数えるのは、人の答えを待っていると分かるもの (聞き返し中、「回収: 人に残した」、repo ごとの点検の要確認) だけ。依頼しても進まないだけの作業は枠に残す。利用上限で落ちた session を確認待ちとみなすと、代わりを起動しては落とすことを繰り返すため。上限が戻れば回収が続きを頼む。
- **見張りと調整は workflow が常に行い、bankai は始める合図だけ**: 検知 (`claude-task lanes`) は機械的に行い、手が要るときだけ workflow が調整役の agent を新しい thread で起動する。止まった理由を読んで次の一手を具体的に頼むのは LLM の仕事だが、特定の session に親をさせると、その session が閉じるか利用上限で落ちたときに全体が止まるため。調整役が落ちたら 30 分以上あけて渡し直す。調整役は実装・merge・仕組みの編集をしない (不具合は下の自己修正に積む)。人への通知は、確認待ち (回収が出す)・作業が尽きたとき・卍解が終わったとき・人の対応が要る不具合。
- **監視の agent はモデルを必ず指定する** (`t3/workflows/_lib.ts` の `MODEL`): 指定しないと T3 の既定で動き、回によってモデルが変わる。決まった結果を書くだけのもの (PR 一覧の書くだけの回) は haiku、人に知らせるかの分類 (ルーチンの見回り) は sonnet、間違えると損が大きい判断 (見ずに merge してよいか、止まった原因) は opus、回数が少なく結果がすべての session に効くもの (指示の見直し) は最上位の fable。分類を haiku にしないのは、見逃しは少ないが余計に人へ回す数が増え、次の方針に合わないため。
- **人の確認は少ないほど早く回る**: 監視や仕分けで見逃しと余計な確認のどちらかを選ぶときは、余計な確認が少ないほうを選ぶ。人の答えを待つ間は作業が止まり、通知が多いと本当に要るものが埋もれるため。取り消せない操作 (本番、削除、社外への公開) と、見ずに merge してよいかの判断には当てはめない。
- **古い一時停止は見張りが取り消す**: T3 は、終わっていない run がある版を新しい定義に入れ替えない。利用上限で落ちた回が一時停止で残ると、workflow を編集しても黙って古い版で動き続けるため、後の回が成功していれば取り消す。
- **空いた枠は見張りも埋める** (卍解中だけ): 解放は 10 分ごとなので、まとめて終わると枠が空く。5 分ごとの見張りが、起動できる作業があればその場で起動する。二重に起動しないよう、起動は lock で 1 つずつにする。補充は解放が行う。
- **自己修正**: 見張りが見つけた仕組みの不具合は、`claude-task repair` で優先度 1 の復旧タスクにして、同じサイクルで直す。
  - 優先度 1 なので、枠にも卍解しているかにも関係なく始まる。仕組みが壊れたままだと、人が指示して起動した作業も進まないため。卍解の範囲にも左右されない (仕組みの repo は範囲の外にあることが多いため)。
  - 歯止めは件数ではなく、同じ修正の繰り返しで判断する。積む前に直近 30 日の履歴を見せ、同じ・似た不具合なら前の修正につなげて積ませる (`--again`)。1 回目は sonnet、再発したら opus、次は fable と上げ、最後は判定の作りから見直させる。それでも再発したら起動せず人の判断待ちにする (初めの修正は原因の候補が示されているので軽いモデルで足り、人を待つ間は夜間でも仕組みが止まったままになるため)。件数だけで止めると、別々の不具合が続いた日に、見つけた不具合が記録されずに消えるため。似ているかの判断は title の一致では足りないので、積む側の LLM に任せる。
  - 24 時間に 10 件の上限は暴走への備え。超えた分も捨てずに積み、翌日に起動する。
  - 方針 (枠の数・歯止め・権限・確認の取り方) は自己修正で変えない。仕組みが自分の歯止めを外せると、歯止めにならないため。
  - 点検そのもの (`claude-task lanes`) が動かないときは自己修正も始まらないので、workflow が claude-task を使わずに人へ通知する。
- **補充**: `dispatch --launch` は、起動できる作業が空きに足りなければ、足りない数だけ入口 (`intake --refill`) から積んで起動する。このときは `intake.max` と入口ごとの `limit` を見ず (上限は積みすぎを防ぐもので、範囲内の候補が尽きているなら当たらない)、足りない数を入口で均等に分ける。
- **尽きたとき**: 起動できる作業も補充の候補も無ければ、解放が理由と件数 (確認待ち・前提待ち・入口ごとの除外理由) を結果に残し、見張りが 1 回だけ人に通知する。人の答えか merge が要る状態で、調整役が直せる不具合ではないため、調整役には渡さない。入口を読めなかった回は尽きたとみなさない。
- **前提は着手ではなく merge で待つ**: 待ち先の作業の PR が ready か merge 済みなら、待ち先が閉じていなくても起動する。前提の中身が読めれば実装でき、順序は PR 本文の「前提」で守れるため (PR 一覧が「前提待ち」に分ける)。production への反映も着手の条件にしない。止めるのは、前提の PR が無い・draft・閉じられたときだけ (中身が変わりうる)。担当 session にも同じ基準を `claude-task brief` で渡す。依頼文に古い条件 (「production に出てから着手」) が残っていても、こちらを優先させる。
- **待ちに戻した作業は、同じ session に続きを頼む**: 起動候補 (queued) に session や thread が残っていれば、解放はそこへ続きを頼んで running にする (使えなくなっていれば新しく起動する)。起動は移動先を返すだけなので、頼まないと何も始まらないまま枠を使い、後ろの作業が止まる。このため担当 session が queued に戻すときは、解放が飛ばす条件 (日付ゲート、PR の無い待ち先) を必須にする。条件が無いと、戻すのと頼むのを繰り返す。時期が分からない待ちは waiting_on (waiting) にする。
- **優先度 1 (復旧) は枠の外**: 枠に数えず、起動可能なものを件数の制限なしですべて起動する。卍解していなくても、見張りが 5 分ごとに始める (`dispatch --launch --urgent`)。プロダクトや仕組みが壊れている間は、枠が空くのを待たせないほうがよく、枠が詰まる不具合もこれで直せるため。見張りと回収はほかの作業と同じに効く。
- **自動起動は作業だけ**: 成果物が PR の種別に限ると、枠の出入りを PR から機械的に検知できる。分析・依頼・epic は番号指定 (`/hadou <n>`) で起動する。
- **並び**: 優先度 (1 → 4)、他のタスクの前提になっている数が多い順、番号の小さい順。
- **段**: 作業は `impl → verified → reviewed → pr → ready` を `claude-task stage` で 1 段ずつ進める。進めるときに CLI が確かめる (PR が open、CI が収束。検証とレビューは中身を確かめられないので証拠の文を log に残す)。ready は CLI が draft を外す。枠は段ではなく PR だけを見るので、段を使わない完走 skill でも枠は正しく動く。
- **命名**: BLEACH の破道 (鬼道のうち番号で唱える攻撃の小技) と卍解 (全力の解放) に倣う。積む・番号で起動するといった小回りの操作は `/hadou`、枠までの解放は `/bankai` (`claude-task dispatch` の入口)。一覧は `claude-task ls` と GUI が担い、skill は一覧を持たない。session の起動は裏方の `/delegate` (中身は `claude-task launch` / `spawn`) に置く。
- **入力の判定 (hadou)**: 全トークンが番号 (`20` / `T-20`) なら起動、それ以外は依頼文として積む。数字で始まる依頼文 (「3件のバグを直して」) を誤って起動しないよう、判定は「全トークンが番号か」で行う。

## 6. タスク外 session も追う

- ユーザーが手で立てた session は `ls` の「タスク外 session」に導出表示し、`claude-task adopt` で running タスクとして取り込める。
- 閉じた (done / drop) タスクに紐付く live session は「タスク外」ではなく「完了済みタスクの session」(`ls --json` の `finished`) に分けて出す。タスクは自分で閉じるのが正常なので、session だけが残った状態として扱う。closed の記録に残る parent / priority を `finished` に載せ、GUI は親が未完了の epic ならその子 (✔ 付き)、そうでなければ priority の段に戻す。どちらも分からない (古い記録で priority が無く親も閉じた) ものだけ専用の段に出す。
- remote (claude.ai/code) session は local registry に現れないため、claude-task では追わない (PR になれば PR 一覧に出る)。

## 7. session との紐付け

- `/hadou <n>` は内部で `/delegate task: T-n` を呼び、delegate は `claude-task launch T-n` を実行する。launch は `launch-spec` の dir / session 名 / model / prompt で backend (tmux window / T3 の thread) に session を起動する。自由な依頼は `claude-task spawn` (タスクに紐付けない)。
- **再開**: `launch` は、紐付いた session が終了済みで transcript が残っていれば、tmux では新規起動せず `claude --resume <session_id>` で再開する (transcript のある project の dir で起動し、プロンプトは渡さない。`--fresh` で新規)。T3 は session id で再開できないので新規起動になる (T3 の thread は thread を開いて発言すれば続きになる)。
- **紐付けは backend ごと**: tmux は `tmux new-window -e CLAUDE_TASK_ID=T-n` で環境変数を渡し、SessionStart hook (`init-session.sh`) が `claude-task link` する。T3 は環境変数を渡せないため、起動時にタスクへ thread id を記録し、SessionStart hook が `T3CODE_THREAD_ID` から `claude-task id-of-thread` で逆引きして link する。どちらもプロンプト文の解析に依存しない決定的な紐付け。hook が thread id の記録より先に走る場合に備え、起動側も記録後に registry から該当 thread の session を探して link する。
- **backend の選択 (起動)**: 環境変数 `CLAUDE_TASK_BACKENDS` (カンマ区切り、`tmux` / `t3`) の順に試し、使えない backend (tmux client が無い、T3 サーバーに届かない) は飛ばして次へ fallback する。未設定時の既定は、T3 の thread 内 (`T3CODE_THREAD_ID` あり) なら `t3,tmux`、それ以外は `tmux,t3`。`--backend` で明示もできる。起動元 (tmux / T3 / GUI) によらず T3 に揃えたいので、`claude/settings.base.json` の `env` で `CLAUDE_TASK_BACKENDS=t3,tmux` を既定にしている (Claude Code の session に効く。既存 session は再起動後。GUI や素のシェルから呼ぶ場合は別途その環境で設定する)。
- **移動 (locate)**: `claude-task locate <T-n>` が移動先の候補を JSON 配列で返す。生きている session を優先し、順序設定 (`CLAUDE_TASK_BACKENDS`) は同条件のときだけ使う。tmux は `target`、T3 は `link` (T3 内の返信に `[タイトル](t3-thread://...)` と書くと押して移動できる。thread は tmux の window ではないので `tmux select-window` では行けない)。`ls --json` の `locator` は移動先を 1 つにしたもの (タスクは locate の先頭と同じ。移動できなければ null)。タスク外・完了済みの session の `locator` は、registry の tmux か、T3 Code の session ならプロセスの環境変数 `T3CODE_THREAD_ID` から求める。タスクの `locator` も同じ定義に揃え、紐付いた session が生きた T3 Code の session なら、記録済みの `t3_thread_id` が空でも食い違っていても、プロセスの `T3CODE_THREAD_ID` を優先する (T3 の session の中で `add` / `adopt` したタスクは thread id が空のまま link されることがあり、記録値だけに頼ると移動先が無いと判定され、行を押すと新しい thread が立って session がタスクから外れる)。
- **thread id の記録**: `claude-task link <id> <session_id> [name] [t3_thread_id]` は thread id を渡されたとき `t3_thread_id` にも記録する (SessionStart hook は `T3CODE_THREAD_ID` を渡す。引数省略時は自分自身の session を link するときだけ環境変数を使い、`adopt` は対象 session のプロセスから引く。他の session を link するときに呼び出し元の thread を取り違えない)。session が終了しても thread への移動先が残る。
- **移動の実行 (focus)**: `claude-task focus <T-n | session_id>` (または起動直後用の `--tmux <target>`) が locator を引いて移動する。tmux は window / pane の選択と client の切り替えまで行い、T3 は何も操作せずリンクを返す (開くのは呼び出し側)。端末アプリの前面化や URL を開く処理は GUI など呼び出し側の仕事 (理由は下の設計判断 2)。
- **起動モデルは種別で決める**: `launch-spec` が `model` を返す (作業・依頼=sonnet / 分析・epic=opus)。分析は結論の質が成果物そのもので広い視点が効き、件数も少ない。epic は振り分けと進捗管理の堅実さが要る。作業は件数が多くコストを抑える。delegate と GUI はこの値を使う。上書きするのは、タスクの `model` (`claude-task set T-<n> model=<alias>`。設計の判断が要る作業だけ opus にするなど) と、起動時の `model:` の明示だけ。自己修正 (`repair`) のタスクは、積むときに再発の回数で決めたモデルを入れる (5 章)。
- **モデルの fallback は settings で決める**: `claude/settings.base.json` の `fallbackModel` を `["opus", "fable"]` にし、起動コマンドには渡さない。`t3 thread start` に fallback の指定が無く、settings なら tmux と T3 の両方に効くため。主モデルと同じ候補は飛ばされるので、opus で起動すれば fable へ、fable で起動すれば opus へ落ちる。種別ごとのモデルを変えるときは `modelForType` だけを変えればよい。sonnet の session も混雑時は opus に落ちる。利用上限 (rate limit) では切り替わらない。
- resume/compact 時は `claude-task id-of-session` で逆引きし、担当タスクを再注入する (adopt 済み session も対象)。
- SessionEnd では何もしない。session が消えた running タスクは `ls` の「要確認」に出し、done にするかは人が決める。
- statusLine は `claude-task statusline` が stdin の `session_id` から担当タスクを引き、`line` (`ls --board` と同じ状態判定) の 1 行を出す。表示用に summary / next を別ファイルへ保存する案は、claude-task とずれる二重管理になるため採らない (表示はすべて既存の保存値と導出値から作る)。

- **設計判断 (起動 backend)**:
  1. **タスクは分かっている locator を全部持ち、1 つに上書きしない**: tmux の session 名と T3 の thread id を別々に保存する。同じタスクが両方にありうる (引き継ぎ、fallback 後の再起動) うえ、片方が死んでも他方が残るため、後で生死を見て選べる。
  2. **起動処理を `claude-task` に集約した理由**: skill (`/delegate`) と GUI (Swift) の両方に起動処理を置くと、window 名の衝突回避・エスケープ・model の決め方が二重実装になり、backend が増えるほど差が広がる。組み立ては CLI に置き、skill と GUI は `launch` / `spawn` / `focus` を呼ぶだけにする。移動 (locator の判定と tmux の select / switch) も同じ理由で CLI に置く。GUI が registry を読んで tmux の target を判定すると、T3 Code の thread で動く session が「tmux 外」として隠れ、移動も起動もできない。

## 8. worktree ルール: ルートで起動し、子が自分で切る

- タスクは本体 repo のルートで起動する。起動時の session 名は `claude-task launch-spec` が作業名から決める。子 session は作業内容を表す短い候補を `claude-task worktree-name` に渡し、返された名前で `EnterWorktree` を実行する。候補を作れない場合や同名が使われている場合は UTC のミリ秒付き日時を使う。
- **理由**: 先に worktree を切って新 dir で起動すると、dir ごとに信頼確認ダイアログが出て起動が止まる。また子 session が CLAUDE.md の Worktree Rule に従って `/wt` で確認を求めると止まるため、指示文で確認不要と明示する。
- **掃除処理との両立**: `init-session.sh` は未変更の `worktree-*` を自動削除するため、並列起動では「EnterWorktree した直後の、まだ未変更の worktree」を別 session の SessionStart が消しうる。生きている session (registry の pid が生存) の cwd が中にある worktree は削除対象から外す。registry の cwd は EnterWorktree 後の worktree パスに追従する。
- **repo ルートの解決**: 通常 repo / worktree は git-common-dir (`<repo>/.git`) の親。submodule は common dir の `core.worktree` から本体側のチェックアウト位置を引く (toplevel を使うと submodule 内 worktree で worktree 自身を返す)。
- EnterWorktree は origin の default branch を基点にするため、local の未 push commit は worktree に含まれない。
- **完了時の片付け**: `claude-task done` / `drop` はタスクの repo ルートで `delete_git_merged_branch.sh` を実行し、merge 済み branch とその worktree を消す。片付けを session の記憶に頼らず done に結びつけることで、担当 session が done し忘れて閉じても、後で bankai やユーザーが done した時点で片付く。呼び出し元の cwd が worktree 内のときは自分の cwd を消さないよう実行せず、`ExitWorktree` (keep) で抜けてからの実行を案内する。merge 判定は `git branch --merged` に加えて、自分の merge 済み PR の head との突き合わせで行う (前者は手元の本体の branch が基準で、本体が古いときと squash merge のときに漏れるため)。

## 9. 種別 (type) と epic

- **決定**: タスクに type を持たせる。`analysis` 分析 / `work` 作業 (既定) / `request` 依頼 / `epic`。issue の Type と同じく一次分類とし、表示ラベルだけでなく起動と完了の挙動を CLI で変える。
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
- **依頼は status `waiting`**: 他者待ちは session が無くても続く状態のため、running とは別の status にする。`waiting_on` (相手・URL) を入れると waiting になる。他者待ちを依頼タスクにしておくと、それを blocked_by に持つタスクの「何待ちか」が一覧に出る (PR の前提は PR 一覧が PR 本文などから拾う)。
- **epic の session は振り分けと進捗のルート**: epic は成果物を作る session ではなく、ユースケースごとに起動する親 session。`claude-task tree` で子と依存を把握し、子は epic の session から `/hadou parent: <epic> ...` で積み、着手できる子の起動 (`/hadou <n>`) をユーザーに提案する。自分では実装しない。そのため epic の queued は「着手可」ではなく「親 session が未起動」を意味し、一覧では通常タスクの「起動可能」と分けて「親 session 未起動」と出す (子が全部進行中でも epic の session は起動してよい)。done 後の「起動可能になったタスク」にも epic は出さない。
- **epic は 1 段、子が parent を持つ**: 子一覧を epic 側に保存すると parent と二重管理になるため、子の parent だけを保存し、子一覧・進捗は導出する。入れ子は持たない (tree と Slack 段落が 1 対 1 で単純)。epic 内の順序 (B の後に C) は既存の blocked_by で表し、`claude-task tree` が epic 内の最初の待ち先の下に字下げして見せる。
- **summary は epic に統合**: 機能ごとの段落 (summary) と epic は同じ「ユースケースのまとまり」を表すため、epic の子は epic 単位で Slack 段落を作る。summary は epic の見出しと、epic に属さないタスクの段落にだけ使う。既存の summary のまとまりは epic 化を提案する (自動移行はしない)。
- **既定値**: `type` などが無い JSON は書き換えず、読むときに `type: work` などの既定値で補う (`norm`)。

- **定期実行はタスクにしない**: 種別には入れず、T3 Code の workflow に置く (理由は 4 章)。
- **PR の事実は script、運用依存の判断は session**: `claude-task prs` が、タスクの PR の state / merge / CI (pass・fail・pending・none) / 直近 2 件の issue comment を gh で取って JSON で返し、`--close` は全 PR merge 済みのタスクを done にして片付ける。これらはチームの運用に依存しない事実なので script に埋める。チーム固有のテスト報告や「作業残があるか」などチームの運用 (plugin・thread の規約) に依存する判断は埋めず、直近 2 コメントを材料として渡して、読む側 (回収の check と担当 session) が判断する。未 merge の close は done にせず報告だけにする。

## 10. 日付ゲート (start_on / hold_until)

- **決定**: 「x/y から着手する」「x/y まで保留する」という日付の待ちを、`start_on` (開始日) と `hold_until` (保留期限) の 2 キー (YYYY-MM-DD) で保存し、表示時に今日と比べて `gate` (start / hold / due / 空) を導出する。
- **2 種類に分けた理由**: 意味が違う。開始日は「その日まで完全停止、当日から通常のタスクに戻る」で人の判断は要らない (例: リリース後に merge する PR)。保留期限は「その日まで催促も起動提案もしないが、当日が来たら人が決める」リマインダー (例: 顧客のフィードバック待ちを年末まで待つ)。前者は期限が来たら黙って「起動可能」に現れ、後者は期限が来たら「保留期限到来 (要判断)」として一覧の先頭に出て、催促する / done にする / `hold_until=` で延ばす のいずれかを人が決めるまで残る。
- **ゲート中の扱い**: 一覧の通常セクション (起動可能・依頼中・要確認・ブロック中) から外し、末尾の「開始待ち」「保留中」に日付付きで出す。`launch-spec` は開始待ちを拒否する (`/hadou <n>` でも起動しない。前倒しは `start_on=` で外す)。保留中は起動できる (催促文の作成など)。session が生きている running (返事待ち / 実行中) はゲートより優先して表示する (起動してしまったものは実態を見せる)。
- **Slack 報告**: ゲート中のタスクは優先度の段から外し、末尾の「保留」の段に同じ段落形式 (「お客さん名: 概要」) で、タスクごとに「(M/D から)」「(M/D まで保留)」を添えて出す。チームにとって「今は動いていない。いつから動く」が分かればよく、優先度の段に混ざると進行中に見える。
- **理由 (文章で代用しない)**: waiting_on や log に「12/31 まで保留」と文章で書くと、催促を提案するか・起動してよいかを文章から読む形になり、判定がぶれる。日付を構造に持てば CLI が決定的に判定し、期限到来も自動で先頭に出る。
- **既定値**: 2 キーが無い JSON は書き換えず、読むときに空で補う (`norm`)。今日の日付は `CLAUDE_TASK_TODAY` で差し替えられる (テスト用)。

## 11. 閉じたタスクは一覧に残さない

- **決定**: `done` / `drop` した時点でタスクのファイルを消す。`.tasks/` 直下にあるのは未完了のタスクだけ。閉じたタスクは `.tasks/closed/<id>.json` に最小限 (title・種別・status・parent・blocked_by・prs・session・dir・閉じた日時) だけ残し、7 日で消す。
- **closed は ID で 1 件だけ引く**: 一覧系 (`ls` / `tree`) は closed を読まない。`show` / `line` は未完了に無いときだけ `closed/<id>.json` を読み、statusline は `closed/by-session/<session_id>` (ID への索引) から引く。全件を走査する経路を作らないので、溜まっても速度に影響しない。目的は、閉じたあとも担当 session の statusline に「何のタスクだったか」を出すことと、依存・PR を後から確かめられること。7 日は session が生きている期間の目安で、古い記録は `done` のたびに消す。
- **body・log・result は残さない**: 容量の大半で、どの表示からも参照しない。archive (全文の保管) は作らない。
- **一覧に残さない理由**: 一覧・statusline は表示のたびに全タスクを読んで導出する。閉じたタスクを残すと件数とともに読み込みが増え続け、表示が遅くなる。全文を archive に移しても溜まり続ける場所が変わるだけ。
- **知見は plan に置く**: context の把握は plan (と issue / PR) が主で、タスクは作業の入れ物。タスクを消して失われる知見があるなら、それは plan に書くべきものが書かれていない。分析の結論は done の前に `research-<topic>.md` か issue に書き、done にはその場所を渡す (result は出力に出るだけで保存しない)。
- **消えても壊れないための扱い**: 存在しない `blocked_by` は完了済みとして扱う (待ち先が消えたら起動可能になる)。epic の進捗 (子 n/m 完了) は子から導出できなくなるため、子を閉じるたびに epic の `kids_done` を 1 足して分子に使う。ID は `.seq` の連番で、消しても再利用しない。
- **検査は 1 つだけ**: 分析の `done` は、result が 100 字を超えるのに URL も plan のファイル名 (`research-<topic>.md` 等) も含まなければ拒否する。書く場所の判断は LLM、書いたかの確認は script という分担。plan への自動追記 (topic の判断を script に持たせる)、他の種別への検査 (PR や返答が記録になる)、plan の中身の検査はしない。local のタスク管理なので完璧は狙わない。
- **取り消せない**: 誤って done したタスクは戻せない (body と log は消える。title・依存・prs は closed に 7 日残る)。`set status=done` は拒否し、入口を `done` / `drop` に限る。

## 実装言語 (Node.js)

- `claude-task` は Node.js の単一ファイル (`bin/claude-task.mjs`。組み込みモジュールのみ、依存パッケージなし)。`bin/claude-task` は node を探して exec するだけの wrapper (GUI や hook は PATH が最小限のことがあるため、よくある置き場からも探す)。
- **1 プロセスで読んで導出する理由**: 一覧は GUI が 3 秒ごと、statusline が表示のたびに呼ぶ。タスク・session ごとに外部コマンドを起動する作りだと 1 回が秒単位になり、1 プロセスで読めば一桁以上速い。外部コマンドは git / gh / tmux / t3 / ps だけにする。

## 12. 一覧のビューと GUI (bin/claude-task-gui)

- **ビューは CLI が組み立てる**: 一覧は「構造全体」(区分 → epic とタスク → epic の子) と「起動済み session」(生きた session を最後の応答が新しい順に平らに) の 2 種類。区分・並び・状態ラベル・補足・起動可否・最後の応答時刻は `claude-task ls --board-json` が 1 つのモデルに組み立て、GUI と `ls --board` (Markdown) はそれを描くだけにする。表示する側が区分を組み立てると、同じ規則が複数の場所に分かれるため。規則を変えるときは `claude-task` の `boardModel` だけを直す。
- **平らな表は持たない**: T3 Code の thread でも GUI と同じ 2 種類を見る (スマホから使う)。`/hadou` が最後に貼る一覧は `ls --board`。引数なしの `ls` (ターミナル向けの状態別) と `--slack` は別の用途として持つ。
- **T3 では Markdown のリンクだけが移動に使える**: `--board` は locator が T3 の行のタイトルを `[タイトル](t3-thread://...)` にする。HTML に描き直すと、リンクがスマホで遷移できない・戻る操作が一覧に飛ぶなど不便になる。tmux の行はリンクにならず末尾に `tmux` と出し、起動できる行 (`launchable`) は `/hadou <n>` を添える。畳む区分 (完了済み session・保留) は見出しに件数だけ出し、`--expand` で展開する。
- **最後の応答時刻は CLI が求める**: 生きた session の transcript (`projects/<cwd>/<session_id>.jsonl`) の末尾だけを読み、最後の assistant 発言の時刻を `last_response` に持たせる。transcript は追記のみなので、サイズが変わらない限り `.tasks/.cache/last-response/` の前回結果を使い、3 秒ごとの `--board-json` でも重くならない。並べ替えも CLI で行う (区分内は応答が新しい session を持つ行が先、epic は子を含めた最大で並べる)。
- **絞り込み**: `--all-sessions` を付けないと、移動先 (locator) の無い session (Claude app 等) をタスク外・完了済み・起動済み session の一覧から外す。GUI の「移動できない session も表示」はこのオプションに当たる (起動済み session 一覧の表示中は常に付ける)。

### GUI

- `claude-task ls --board-json` を 3 秒ごとに読み直して描くだけの SwiftUI アプリ。状態は持たない (導出する方針に揃える)。GUI が持つのは行の描画と、ユーザーが開いた / 畳んだ状態 (epic・区分の開閉。既定は JSON の `open` / `collapsed`)・検索だけ。
- ビルド: `bin/claude-task-gui/build.sh` (Command Line Tools の swiftc のみ。Xcode 不要)。`~/Applications/ClaudeTaskGUI.app` ができる。Slack 報告の形式 (優先度 4 を件数に畳む等) には揃えず、一覧用に全区分を出す。
- 起動: `open ~/Applications/ClaudeTaskGUI.app` (Finder / Spotlight からも可)。自動起動は設定していない。
- 表示は 2 層。1 層目は区分 (タスク外 / 完了済みタスクの session / 優先度 1〜4 (その他を含む) / 保留)、2 層目は epic とタスクで、epic だけ子を開閉できる。epic の子は epic の priority の区分に入り、日付ゲート中は「保留」に入る (Slack 報告 `ls --slack` と同じ振り分け)。
- 下部の「起動済み session 一覧」は `sessions` を描く (生きた session だけを平らに並べる。タスクの有無を問わない)。
- 行のクリックは `claude-task focus <T-n | session_id>` を呼び、返った JSON で分岐する。tmux は pane の選択と client の切り替えまで CLI が行い、GUI は client を持つ端末アプリの前面化 (Terminal.app なら該当 tab) だけ、T3 Code は `web_link` を開くだけ。session の無いタスクは ▶ (`launchable` の行) で `claude-task launch` (単独の指示は `spawn`) を呼び、返った JSON が tmux なら `focus --tmux <target>`、T3 なら `web_link` を開く。backend は `CLAUDE_TASK_BACKENDS` の順で、失敗時は CLI の stderr をメッセージに出す。
- 移動先の有無・backend の判定は行の `locator` (移動できなければ null)、起動できるかは `launchable` を使い、GUI は registry も tmux も transcript も直接読まない。`launchable` は「移動先が無い」うえに「紐付いた session が生きていない」ことも条件にする (生きているのに移動先が無いタスクを起動すると、動いている session を置き去りにして二重起動するため)。その行は GUI がボタンを無効にし、ツールチップで理由を出す。T3 Code の session も移動できる行として出す (アイコンが tmux の terminal と区別される)。
- `ls --board-json` の形を変えたら `main.swift` の Decodable と `ls --board` (`boardMd`) も合わせる。

## 13. ローカルのサーバーのポート (port)

- **決定**: ローカルのサーバーのポートは `claude-task port` の台帳 (`ports.json`) で確保し、使用中なら並ぶ。session 同士は直接やりとりしない。
- **理由**: 知りたいのは誰が使っていて、いつ空くかだけなので、台帳で足りる。相手に聞くと、作業中の流れを乱し、終了した相手の返事を待って止まる。
- **止める範囲**: 台帳の持ち主が確保した後に起動したものだけを止める。process は環境変数の session id と起動時刻、container は compose の working_dir (無ければ公開ポート) と起動時刻で確かめる。
  - Docker 本体は、それを起動した session の環境変数を持ち続ける。process として止めると全 container が落ちるので、container に読み替える。
  - 確保せずに起動したものは、session が分かれば台帳に足して順番待ちの対象にするが、自動では止めない (環境変数は、session が開いた端末で人が起動したものにも引き継がれる)。
- **止め忘れ**: session が終わり、T3 の thread にも続きが無いまま 10 分たったものを、見張りが止める。
- **人への通知**: 起動元の分からないものが塞いでいるときと、止め忘れを止められないときだけ、相手ごとに 1 回知らせる。
