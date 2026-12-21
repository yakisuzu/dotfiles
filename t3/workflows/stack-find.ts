// 積む (見つけて積む): 入口を見て、着手できるものをタスクに積む。積むだけで起動しない (起動は「消化する-解放」)。起動可能なタスクが上限 (既定 50) に達していれば積まない
// 入口の一覧・label・依頼文の雛形は git 外の設定 (local.json の intake.sources) から読む。着手してよいかの判定は入口の側が持つ
import { cli, headline, workHours } from "./_lib.ts";

export const find = T3.workflow(
  "積む-見つけて積む",
  { version: 3, payload: T3.Tick, triggers: [T3.every("30 minutes")], concurrency: 1 },
  () => Effect.gen(function* () {
    if (!workHours()) return yield* T3.skip("平日 9〜23 時以外は動かさない");
    const text = yield* cli("claude-task intake", "claude-task intake --add");
    yield* T3.title(`積む: ${headline(text)}`);
    return text;
  }),
);

export default [find];
