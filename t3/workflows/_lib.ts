// 各 workflow が共有する部品。workflow の定義は置かない
import { execFile } from "node:child_process";

// agent のモデル。指定しないと T3 の既定 (そのとき選ばれているモデル) で動き、回によって変わるので、必ずどれかを指定する
// write: 決まった結果を書くだけ / classify: 人に知らせるかの分類 (余計に人へ回さないこと) / judge: 間違えると損が大きい判断 (見ずに merge してよいか、止まった原因は何か) / top: 回数が少なく、結果がすべての session に効くもの (指示の見直し)
export const MODEL = {
  write: { instanceId: "claudeAgent", model: "claude-haiku-5-5" },
  classify: { instanceId: "claudeAgent", model: "claude-sonnet-5-6" },
  judge: { instanceId: "claudeAgent", model: "claude-opus-5-6" },
  top: { instanceId: "claudeAgent", model: "claude-fable-5-2" },
};

const spawn = (cmd: string, env: Record<string, string>) =>
  new Promise<string>((resolve, reject) => {
    const opts = { maxBuffer: 1 << 24, timeout: 900_000, env: { ...process.env, ...env } };
    execFile("/bin/bash", ["-lc", cmd], opts, (e, stdout, stderr) => {
      if (e) reject(new Error(`exit ${e.code ?? e.message}: ${(stderr || stdout).trim().split("\n").at(-1)}`));
      else resolve(stdout.trim());
    });
  });

// workflow の reload は実行中の step を中断してやり直すが、子プロセスは残る。やり直しで 2 つ目を起動すると副作用が二重になり、
// 中断で止めると途中で終わる (依頼を送って状態を書く前など) ので、止めずに走らせ、やり直しには同じ子の結果を渡す。
// 置き場は reload をまたいで残る globalThis。終わった子の結果は、やり直しが来るまで KEEP_MS だけ持つ
const KEEP_MS = 5 * 60_000;
const ORPHANS = Symbol.for("dotfiles.workflows.orphans");
const orphans: Map<string, Promise<string>[]> = ((globalThis as any)[ORPHANS] ??= new Map());

const leave = (key: string, child: Promise<string>) => {
  orphans.set(key, [...(orphans.get(key) ?? []), child]);
  const forget = () => setTimeout(() => orphans.set(key, (orphans.get(key) ?? []).filter((c) => c !== child)), KEEP_MS).unref();
  child.then(forget, forget);
};

// 終了コードが 0 以外なら step を失敗にする (実行の一覧で失敗として見える)。
// texts は env と同じくコマンドに渡すが、やり直しで同じ子を探すときには見ない。workflow に書いた依頼文のように、
// reload のきっかけになった編集で変わりうる値を入れる
export const sh = (cmd: string, env: Record<string, string> = {}, texts: Record<string, string> = {}) =>
  Effect.tryPromise({
    try: (signal) => {
      const key = JSON.stringify([cmd, env]);
      const child = orphans.get(key)?.shift() ?? spawn(cmd, { ...env, ...texts });
      signal.addEventListener("abort", () => leave(key, child), { once: true });
      return child;
    },
    catch: (e) => (e instanceof Error ? e : new Error(String(e))),
  });

// コマンドを 1 回だけ実行する step (失敗しても自動では繰り返さない)
export const cli = (name: string, cmd: string, env: Record<string, string> = {}, texts: Record<string, string> = {}) =>
  T3.step(name, { returns: Schema.String, retry: { times: 0 } }, sh(cmd, env, texts));

// 定期実行を動かす時間帯: 平日の from 時〜23 時台。直しの列を流す 9 時からの範囲は、claude-task の drainHours と同じに保つ
export const workHours = (from = 9) => { const d = new Date(); return d.getDay() >= 1 && d.getDay() <= 5 && d.getHours() >= from && d.getHours() <= 23; };

// 卍解しているか (claude-task bankai)。作業を自動で起動するのは有効な間だけ。回収も、有効な間は時間帯に関係なく全部動かす
export const bankaiOn = () => Effect.map(cli("卍解しているか確かめる", "claude-task bankai"), (t) => !t.startsWith("通常"));

// 出力の 1 行目から時刻の印を除く (実行の一覧に出す見出し用)
export const headline = (text: string) => text.split("\n")[0]?.replace(/^\[[^\]]*\]\s*/, "") || "出力なし";
