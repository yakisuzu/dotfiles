---
name: bankai
description: 作業タスクを枠まで解放 (起動) する。`claude-task dispatch` の入口で、起動可能な作業を優先度順に選び、空き枠の数だけ session を起動する。`限定解除` で、確認待ちの作業を枠から外して回し続ける。枠に数えるのは、起動してから PR が ready になるまでの作業。「解放して」「空いている分を起動して」「枠はどうなってる？」などで使う。引数なしは起動、`確認` は起動せず枠と候補を見るだけ。番号を指定した起動と、積む操作は /hadou。一覧は `claude-task ls` か GUI。
argument-hint: "[確認 | 限定解除 [終了]] [枠の数] [repo ...]"
allowed-tools: Bash(claude-task *)
model: sonnet
---

# Bankai Skill

枠まで作業タスクを起動する (解放)。選び方・枠の数え方・起動は `claude-task dispatch` が決める。この skill は呼んで結果を伝えるだけで、候補を自分で選び直さない。

## モード

| 引数 | 実行 |
|---|---|
| なし | `claude-task intake --add` → `claude-task dispatch --launch` (キューに積んで、枠まで起動) |
| `確認` (「見るだけ」「dry」など、起動しない旨の指示) | `claude-task dispatch` |
| 数字 (「枠 3 で」など) | `--slots <n>` を足す (既定は通常 3、限定解除中 5) |
| `限定解除` (「確認待ちを枠から外して」「止まらず回して」など) | `claude-task limit-release on [--dirs <repo>,...] [--skip T-<n>,...] [--slots <n>] [--until YYYY-MM-DDTHH:MM]` → `claude-task intake --add` → `claude-task dispatch --launch` |
| `限定解除 終了` (「通常に戻して」など) | `claude-task limit-release off` |

## 限定解除

通常は、確認待ちの作業も枠を持つ (先に答える圧にする)。限定解除の間は確認待ちを枠から外し、次の作業を起動し続ける。

- 自走モード。担当 session は確認を挟まずに進み、判断は PR 本文に残す。取り消せない操作だけを人に残し、その通知は通常に戻ったときにまとめて届く。この skill も確認を挟まない
- 期限付き (既定 24 時間)。有効な間は定期実行の解放と回収も同じ設定で動き、夜間・休日も止まらない。見張りと調整も workflow がするので、この session は閉じてよい
- 対象の repo を言われたら `--dirs` で絞る。枠・候補・補充のすべてに効く
- PR にならない・着手条件を満たしていない候補が先頭に来るときは `--skip` で外す (理由を報告に書く)
- 設計の判断が要る作業は、起動する前に `claude-task set T-<n> model=opus` で上げる。それ以外は種別の既定 (sonnet) のまま
- 報告には、期限と、確認待ちで枠から外した作業 (人が答えるもの) を必ず入れる

## 起動したあと

この skill は、手動で今すぐ回したいときの始める合図だけを担う。起動したら報告して終わり、待ったり見張ったりしない。続きは T3 Code の workflow (`t3/workflows/`) が常に回す。

- 補充「積む-見つけて積む」、解放「消化する-解放」(この skill と同じコマンドを回す)、差し戻しと片付け「確かめる-回収」、見張り「確かめる-見張り」
- 止まった作業は、見張りが調整役の agent を必要なときだけ起動して動かす。仕組みの不具合は自己修正 (`claude-task repair`) に積まれ、優先度 1 としてすぐ直り始める。人には Mac 通知が届く (PR が ready になった、確認待ち、作業が尽きた、限定解除が終わった、人の対応が要る不具合)。限定解除中は確認待ちの通知だけ止まる
- 今の状態を聞かれたら `claude-task lanes`

## 報告

- 出力をそのまま示す (枠の使用数、枠の中のタスクと理由、起動した・起動するタスク)。タスクは title で呼ぶ
- 起動したタスクは、起動結果の移動先を添える (T3 の thread は Markdown リンク、tmux は session 名)
- 空きが無いときは、枠の中のタスクを「ユーザーの番のもの」から順に挙げる:
  - session が返事待ち (idle / waiting): 聞き返しに答えれば進む。移動先を添える
  - session が終了済み (exited): 続きは `/hadou <n>`、不要なら `claude-task drop`、作業が済んでいれば `claude-task done`
  - PR が draft: 基準 (CI 成功・conflict なし・未 resolve の thread なし・repo ごとの点検) を満たせば、回収か担当 session (`claude-task stage T-<n> ready`) が ready にする
- 一覧表は貼らない (全体は `claude-task ls` か GUI で見る)

## 守ること

- 優先度 1 (復旧) は枠に数えず、すべて起動される。枠の空きに関係なく報告する
- 枠を空けるために、タスクを勝手に done / drop しない。PR を勝手に ready にしない
- 枠の数え方や並び順を変えたいと言われたら、この場で例外扱いせず `claude-task dispatch` の仕様の変更として扱う
- 限定解除中は、優先度 2 以上の分析と issue から積んだ分析も、作業とは別の枠で 1 つずつ起動される
- 候補に無いタスク (ほかの分析・依頼・epic、ブロック中、日付ゲート中) を起動したいときは `/hadou <n>` を案内する
