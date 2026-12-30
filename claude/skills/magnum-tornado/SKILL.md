---
name: magnum-tornado
description: 1 つの長い作業を、監査付きで完走するまで 1 つの session で自走する (余ったトークンを使い切りたいときなど)。分析して件を積み、作業し、結果を再分析して次を積むループを、調査でも実装などの作業でも回し、先に決めて穴を塞いだ監査の基準で、件ごとの結果と完走を別の agent が監査する。止まっても resume で続きから回る。「マグナムトルネード」「トークンを使い切るまで自走して」「自律的に分析して作業を回し続けて」と指示されたときと、これで回していた session に再開・停止を指示されたときだけ使う。タスクを残して管理するものではなく、積んである claude-task のタスクを回すのは /bankai と /hadou。
argument-hint: "<目的> | resume [<dir>] | status [<dir>] | stop [<dir>]"
allowed-tools: Bash(node ${CLAUDE_SKILL_DIR}/scripts/tornado.mjs *)
---

# Magnum Tornado

`run` が 1 つの background コマンドとして、終わるまで回す。

```
監査の基準を決める → 基準を疑って穴を塞ぐ →
分析役 (結果を読み、次の件を積む) → 作業する役 (並列) → 監査 → 分析役 … → 目的の達成を監査 → 完走
   並行: 戦略を調べて案を出す / 結果を見て監査の基準の穴を塞ぐ
```

各役は、道具を絞り MCP を外した `claude -p`。この session は始めと終わりだけを受け持ち、途中は見張らない。以下の `TORNADO` は `node ${CLAUDE_SKILL_DIR}/scripts/tornado.mjs`。

日をまたぐ運用、分岐する流れ、数十の並列が要るなら、この script を育てずに LangGraph などで別に作る。

## 起動

1. 依頼から、目的と、達成とみなす条件 (監査役が実物で確かめられる形)、触ってよい範囲、許可する元に戻せない操作を決める。足りないものだけ聞き返す (許可が書かれていない操作は許可しない)
2. `TORNADO init <dir> [--parallel 3] [--per-round <n>] [--max-items <n>] [--no-check] [--cwd <作業場所>] [--hours <n>]`
   - `<dir>` は指定が無ければ `~/.local/state/magnum-tornado/<短い名前>`。repo の中に置かない
   - `--hours`: 時間で止めたいと言われたときだけ付ける。既定は時間で止めない
   - `--no-check`: 監査が要らないと言われたときだけ
3. `<dir>/protocol.md` を埋める。各役はこの会話を読めず、人にも聞けないので、会話で決まった前提をすべて書く。並列で同じ repo を変更するなら、件ごとに worktree を分けるなど、衝突しない進め方も書く
4. 必要なら `<dir>/config.json` を直す: `models`、`tools` (web を使うなら `WebSearch,WebFetch` を足す)、`extraArgs` (特定の MCP だけ使うなら `["--mcp-config", "<file>"]`)
5. `TORNADO run <dir>` を Bash の `run_in_background: true`、`timeout: 7200000` で起動する。T3 Code では `t3_background_wait` も呼ぶ
6. `<dir>` と止め方を伝えて turn を終える

## 監査の基準

`run` が作業の前に `<dir>/audit.md` を作る。この session は書かない。

- 基準ごとに確かめ方と不合格の線を持つ。別の agent が「全部満たすのに品質が悪い成果物」を考え、作れたら基準を足す
- 完走になるのは、完走の監査で全部の基準に根拠つきの met がそろったときだけ。判定は script がする。足りなければ次の分析に渡して続ける
- 作業と並行して、終わった件が倍になるごとに見直す (基準の穴は `audit.md` に、進め方の案は `strategy.md` に足す。案の採否は分析役が決める)
- 並行の見直しは、必須の基準が 2 回続けて増えなければ収束とみなして終える。`protocol.md` を変えたら再開する
- 途中の役は基準を足せるが、緩められない。足すのは、実際の使い方で害が出るものだけ。それ以外と、足しすぎた分は `leftover` に残す。protocol.md を直すと、それに合わせて作り直される。基準がずれていると言われたら、audit.md ではなく protocol.md を直す

## run が終わったら

出力の最後の JSON の `state` で決める。

- `continue`: 同じ `run` をすぐ打ち直す。報告は要らない
- `finished` / `stopped`: `reason`、基準ごとの結果 (`criteria`。met 以外は必ず挙げる)、必須にしなかった観点 (`leftover`)、基準への異議 (`disputes`。人が決める)、件数、`blocked` (何を決めてほしいか)、使ったトークン (`usage`)、`<dir>/LEDGER.md` を報告して終える
- `limit`: 利用上限。`reason` の解除時刻を伝えて終える。待たない
- `failing`: `<dir>/log.txt` で原因を調べる。直せたら打ち直し、直せなければ報告する

## resume

「resume」「続けて」のような続きを促す短い文だけが来たら (T3 Code からの定型文を含む)、聞き返さずに同じ `run` を打ち直す。途中だった件は自動で積み直される。「すでに動いている」と出たら何もしない。`<dir>` が会話に無ければ `~/.local/state/magnum-tornado/` で最後に更新されたもの。

途中で決まったことや方針の変更は、`<dir>/protocol.md` に書き足す。次に起動する役から効く。

## 停止・状況

- 「止めて」: `TORNADO stop <dir>`。起動中の各役も止まる
- `TORNADO status <dir>`。経過は `<dir>/log.txt`、件ごとの状態は `LEDGER.md`、全文は `items/` と `results/`、引き継いでいる前提は `findings.md`、監査の基準と直近の結果は `audit.md`
