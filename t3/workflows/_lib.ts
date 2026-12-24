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

// 終了コードが 0 以外なら step を失敗にする (実行の一覧で失敗として見える)
export const sh = (cmd: string, env: Record<string, string> = {}) =>
  Effect.tryPromise({
    try: () =>
      new Promise<string>((resolve, reject) => {
        const opts = { maxBuffer: 1 << 24, timeout: 900_000, env: { ...process.env, ...env } };
        execFile("/bin/bash", ["-lc", cmd], opts, (e, stdout, stderr) => {
          if (e) reject(new Error(`exit ${e.code ?? e.message}: ${(stderr || stdout).trim().split("\n").at(-1)}`));
          else resolve(stdout.trim());
        });
      }),
    catch: (e) => (e instanceof Error ? e : new Error(String(e))),
  });

// コマンドを 1 回だけ実行する step (失敗しても自動では繰り返さない)
export const cli = (name: string, cmd: string, env: Record<string, string> = {}) =>
  T3.step(name, { returns: Schema.String, retry: { times: 0 } }, sh(cmd, env));

// 定期実行を動かす時間帯: 平日の from 時〜23 時台
export const workHours = (from = 9) => { const d = new Date(); return d.getDay() >= 1 && d.getDay() <= 5 && d.getHours() >= from && d.getHours() <= 23; };

// 卍解しているか (限定解除を含む。claude-task bankai)。作業を自動で起動するのは有効な間だけ。回収も、有効な間は時間帯に関係なく全部動かす
export const bankaiOn = () => Effect.map(cli("卍解しているか確かめる", "claude-task bankai"), (t) => !t.startsWith("通常"));

// 出力の 1 行目から時刻の印を除く (実行の一覧に出す見出し用)
export const headline = (text: string) => text.split("\n")[0]?.replace(/^\[[^\]]*\]\s*/, "") || "出力なし";
