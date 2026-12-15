import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { test } from "node:test";
import { dashboards } from "../../scripts/posthog/dashboards.mjs";

test("the archive tool prints only local query templates for each release channel", () => {
  for (const channel of ["stable", "preview"]) {
    const plan = JSON.parse(
      execFileSync(process.execPath, ["scripts/posthog/dashboards.mjs", "--channel", channel], {
        env: {},
      }),
    );
    assert.deepEqual(plan, dashboards(channel));
    assert.equal(plan.length, 3);
    for (const board of plan) {
      assert.ok(board.name.startsWith("OpenHoot archive · "));
      assert.ok(board.name.endsWith(` · ${channel}`));
    }
    const taskBoard = plan.find((board) => board.name.includes("Tasks and agents"));
    assert.deepEqual(
      taskBoard.tiles.map(({ sql }) => sql.match(/event = '([^']+)'/)[1]),
      ["voice_task_used", "executor_check_finished", "executor_check_finished", "result_viewed"],
    );
    for (const { sql } of taskBoard.tiles) {
      assert.doesNotMatch(sql, /task_id|session_id|prompt|transcript|screen|command|computer_use/i);
    }
    const coverage = plan
      .flatMap((board) => board.tiles)
      .find((tile) => tile.name === "Archive coverage");
    for (const event of [
      "voice_input_used",
      "voice_task_used",
      "executor_check_finished",
      "result_viewed",
    ]) {
      assert.ok(coverage.sql.includes("'" + event + "'"));
    }
    const tiles = plan.flatMap((board) => board.tiles);
    assert.equal(new Set(tiles.map((t) => t.name)).size, 12);
    for (const { sql } of tiles) {
      assert.ok(sql.includes("properties.analytics_schema IS NULL"));
      assert.ok(sql.includes("properties.platform = 'desktop'"));
      assert.ok(sql.includes("startsWith(distinct_id, 'mac:')"));
      assert.ok(sql.includes("properties.release_channel = '" + channel + "'"));
      assert.ok(
        sql.includes(
          "properties.environment = '" + (channel === "stable" ? "prod" : "preview") + "'",
        ),
      );
      assert.match(sql, /^SELECT /);
      assert.doesNotMatch(
        sql,
        /^SELECT (?:\*|distinct_id\b)|now\(\)|openhoot_(?:input|task)_|(?:voice_input|voice_task|speech_recognition|polish)_finished/i,
      );
      if (sql.includes("other_format")) assert.doesNotMatch(sql, /uniqExact/);
      else assert.match(sql, /AND startsWith\(distinct_id, 'mac:'\)/);
    }
  }
  assert.throws(() => dashboards("dev"));
  assert.throws(() => dashboards("stable' OR true"));
});
