// 消化する (自動で最後まで): 卍解中だけ、枠に空きがあれば、起動可能な作業を優先度順に解放 (起動) する。それ以外で始まるのは、人が /hadou で指した件と、見張りが始める優先度 1 だけ
// 枠の数え方・選び方・起動は `claude-task dispatch` が決める。枠が埋まっていれば何も起動しない
// 確認待ちの作業は枠から外し、時間帯に関係なく動く。起動できる作業が尽きたら入口から補充する (どちらも dispatch が決める)
import { cli, headline, bankaiOn } from "./_lib.ts";

export const release = T3.workflow(
  "消-解放",
  { version: 4, payload: T3.Tick, triggers: [T3.every("10 minutes")], concurrency: 1 },
  () => Effect.gen(function* () {
    if (!(yield* bankaiOn())) return yield* T3.skip("卍解していないので起動しない (/bankai で始まる)");
    // 起動先は T3 の thread を優先する
    const text = yield* cli("claude-task dispatch", "claude-task dispatch --launch", { CLAUDE_TASK_BACKENDS: "t3,tmux" });
    yield* T3.title(`解放: ${headline(text)}`);
    return text;
  }),
);

export default [release];
