// 消化する (自動で最後まで): 枠に空きがあれば、起動可能な作業を優先度順に解放 (起動) する
// 枠の数え方・選び方・起動は `claude-task dispatch` が決める。枠が埋まっていれば何も起動しない
import { cli, headline, workHours } from "./_lib.ts";

export const release = T3.workflow(
  "消化する-解放",
  { version: 1, payload: T3.Tick, triggers: [T3.every("30 minutes")], concurrency: 1 },
  () => Effect.gen(function* () {
    if (!workHours()) return yield* T3.skip("平日 9〜23 時以外は動かさない");
    // 起動先は T3 の thread を優先する
    const text = yield* cli("claude-task dispatch", "claude-task dispatch --launch", { CLAUDE_TASK_BACKENDS: "t3,tmux" });
    yield* T3.title(`解放: ${headline(text)}`);
    return text;
  }),
);

export default [release];
