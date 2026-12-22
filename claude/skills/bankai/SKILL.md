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
| なし | `claude-task dispatch --launch` |
| `確認` (「見るだけ」「dry」など、起動しない旨の指示) | `claude-task dispatch` |
| 数字 (「枠 3 で」など) | `--slots <n>` を足す |
| `限定解除` (「確認待ちを枠から外して」「止まらず回して」など) | `claude-task limit-release on [--dirs <repo>,...] [--skip T-<n>,...] [--slots <n>] [--until YYYY-MM-DDTHH:MM]` → `claude-task dispatch --launch` |
| `限定解除 終了` (「通常に戻して」など) | `claude-task limit-release off` |

## 限定解除

通常は、確認待ちの作業も枠を持つ (先に答える圧にする)。限定解除の間は確認待ちを枠から外し、次の作業を起動し続ける。

- 自走モード。担当 session は確認を挟まずに進み、判断は PR 本文に残す。取り消せない操作だけを人に残し、その通知は通常に戻ったときにまとめて届く。この skill も確認を挟まない
- 期限付き (既定 24 時間)。有効な間は定期実行の解放と回収も同じ設定で動き、夜間・休日も止まらない。この session で待ったり繰り返したりしない
- 対象の repo を言われたら `--dirs` で絞る。枠・候補・補充のすべてに効く
- PR にならない・着手条件を満たしていない候補が先頭に来るときは `--skip` で外す (理由を報告に書く)
- 設計の判断が要る作業は、起動する前に `claude-task set T-<n> model=opus` で上げる。それ以外は種別の既定 (sonnet) のまま
- 報告には、期限と、確認待ちで枠から外した作業 (人が答えるもの) を必ず入れる

定期実行は T3 Code の workflow「消化する-解放」(`t3/workflows/digest-release.ts`) が同じコマンドを回す。この skill は手動で今すぐ回したいときの入口。

## 報告

- 出力をそのまま示す (枠の使用数、枠の中のタスクと理由、起動した・起動するタスク)。タスクは title で呼ぶ
- 起動したタスクは、起動結果の移動先を添える (T3 の thread は Markdown リンク、tmux は session 名)
- 空きが無いときは、枠の中のタスクを「ユーザーの番のもの」から順に挙げる:
  - session が返事待ち (idle / waiting): 聞き返しに答えれば進む。移動先を添える
  - session が終了済み (exited): 続きは `/hadou <n>`、不要なら `claude-task drop`、作業が済んでいれば `claude-task done`
  - PR が draft: 回収が終われば担当 session が `claude-task stage T-<n> ready` で外す
- 一覧表は貼らない (全体は `claude-task ls` か GUI で見る)

## 守ること

- 枠を空けるために、タスクを勝手に done / drop しない。PR を勝手に ready にしない
- 枠の数え方や並び順を変えたいと言われたら、この場で例外扱いせず `claude-task dispatch` の仕様の変更として扱う
- 候補に無いタスク (分析・依頼・epic、ブロック中、日付ゲート中) を起動したいときは `/hadou <n>` を案内する
