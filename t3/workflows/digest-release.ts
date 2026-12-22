// 消化する (自動で最後まで): 枠に空きがあれば、起動可能な作業を優先度順に解放 (起動) する
// 枠の数え方・選び方・起動は `claude-task dispatch` が決める。枠が埋まっていれば何も起動しない
// 限定解除中は、確認待ちの作業を枠から外し、時間帯に関係なく動く。起動できる作業が尽きたら入口から補充する (どちらも dispatch が決める)
import { cli, headline, limitReleased, workHours } from "./_lib.ts";

export const release = T3.workflow(
  "消化する-解放",
  { version: 2, payload: T3.Tick, triggers: [T3.every("10 minutes")], concurrency: 1 },
  () => Effect.gen(function* () {
    if (!workHours() && !(yield* limitReleased())) return yield* T3.skip("平日 9〜23 時以外は動かさない");
    // 起動先は T3 の thread を優先する
    const text = yield* cli("claude-task dispatch", "claude-task dispatch --launch", { CLAUDE_TASK_BACKENDS: "t3,tmux" });
    yield* T3.title(`解放: ${headline(text)}`);
    return text;
  }),
);

export default [release];
