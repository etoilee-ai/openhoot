import assert from "node:assert/strict";
import test from "node:test";
import { audit } from "./audit.mjs";

function trace() {
  return [
    { event: "ready", model: "gpt-6.1-terra" },
    { event: "confirmed" },
    { event: "request", index: 1 },
    { event: "response", index: 1, tool: "visit_homepage" },
    { event: "dispatch", tool: "visit_homepage" },
    { event: "bound", bytes: 123, serial: 4, step: 0 },
    { event: "request", index: 2, imageBytes: 123, sourceFrame: 4 },
    { event: "response", index: 2, tool: "steer" },
    { event: "dispatch", tool: "steer" },
    { event: "bound", bytes: 123, serial: 6, step: 0, refresh: true },
    { event: "request", index: 3, imageBytes: 123, sourceFrame: 6 },
    { event: "response", index: 3, tool: "steer" },
    { event: "dispatch", tool: "steer" },
    { event: "key", direction: "R", step: 1, serial: 7 },
    { event: "bound", bytes: 125, serial: 9, step: 1, changed: true },
    { event: "request", index: 4, imageBytes: 125, sourceFrame: 9, directional: true },
    { event: "response", index: 4, tool: "voice_reply" },
    {
      event: "finish",
      completed: true,
      over: true,
      actions: 1,
      changed: 1,
      still: 0,
      discarded: 1,
      verifiedScore: 4,
      reportedScoreMatches: true,
    },
  ].map((record, ms) => ({ ...record, ms }));
}

test("a changed view consumes a decision without any key", () => {
  const report = audit(trace());
  assert.equal(report.verified, true);
  assert.equal(report.keys, 1);
  assert.equal(report.refreshed, 1);
  assert.equal(report.matchedFrameIDs, 2);
  assert.equal(report.feedbackMs.median, 1);
  assert.equal(report.keyIntervalMs, null);
});

test("reject stale same-size frames, missing feedback, overlapping requests and repeated input", () => {
  for (const corrupt of [
    (e) => {
      e[10].sourceFrame = 4;
    },
    (e) => {
      e[13].direction = "LR";
    },
    (e) => {
      e[14].serial = 7;
    },
    (e) => e.splice(14, 1),
    (e) => e.splice(14, 0, e[13]),
    (e) => e.splice(11, 0, { ...e[10], index: 4 }),
    (e) => e.pop(),
  ]) {
    const events = trace();
    corrupt(events);
    assert.throws(() => audit(events));
  }
});

test("an ended run needs an independently verified score", () => {
  for (const field of ["over", "completed", "reportedScoreMatches"]) {
    const events = trace();
    events.at(-1)[field] = false;
    assert.equal(audit(events).verified, false);
  }
});

// A metered run requires byte-for-byte input matching and the same direction at dispatch.
function meteredTrace() {
  const events = trace();
  events.splice(1, 0, { event: "budget", limit: 4 });
  for (const row of events) {
    if (row.event === "request") row.sentImageBytes = row.imageBytes ?? 0;
    if (row.event === "response" && row.tool === "steer") row.direction = "R";
  }
  return events
    .flatMap((row) => {
      if (row.event !== "request") return row;
      return [
        row,
        {
          event: "wire",
          index: row.index,
          number: row.index,
          images: 1,
          matched: Boolean(row.sourceFrame),
        },
      ];
    })
    .map((record, ms) => ({ ...record, ms }));
}

test("all wire attempts count and observed decisions must match the exact input", () => {
  const stats = audit(meteredTrace());
  assert.equal(stats.verified, true);
  assert.equal(stats.wireRequests, 4);
  for (const corrupt of [
    (rows) => {
      rows.find((e) => e.event === "budget").limit = 3;
    },
    (rows) => {
      rows.find((e) => e.event === "wire" && e.matched).matched = false;
    },
    (rows) => {
      rows.find((e) => e.event === "key").direction = "U";
    },
    (rows) => {
      rows.find((e) => e.event === "wire" && e.matched).images = 2;
    },
    (rows) => {
      rows.splice(
        rows.findIndex((e) => e.event === "wire"),
        1,
      );
    },
    (rows) => {
      rows.find((e) => e.event === "request" && e.index === 4).focused = true;
    },
  ]) {
    const rows = meteredTrace();
    corrupt(rows);
    assert.throws(() => audit(rows));
  }
});

test("a withdrawn inference can lead only to a new inspection", () => {
  const events = trace();
  const i = events.findIndex((e) => e.event === "request" && e.index === 4);
  events.splice(
    i + 1,
    0,
    { event: "withdrawn", index: 4 },
    { event: "dispatch", tool: "inspect" },
    { event: "bound", bytes: 130, serial: 12, step: 1 },
    { event: "request", index: 5, sourceFrame: 12, imageBytes: 130 },
  );
  events[i + 5].index = 5;
  events.forEach((record, ms) => {
    record.ms = ms;
  });
  assert.equal(audit(events).verified, true);
  events[i + 2].tool = "steer";
  assert.throws(() => audit(events));
});

test("stream timing uses the send for the executed key and never substitutes a transport event for text", () => {
  const rows = meteredTrace();
  const index = rows.findIndex((row) => row.event === "wire" && row.index === 3);
  rows.splice(index + 1, 0, { event: "first_event", index: 3 }, { event: "first_text", index: 3 });
  rows.forEach((row, ms) => {
    row.ms = ms;
  });
  const report = audit(rows);
  assert.equal(report.firstEventMs.median, 1);
  assert.equal(report.firstTextMs.median, 2);
  assert.equal(report.afterTextMs.median, 1);
  rows[index + 2].index = 4;
  assert.throws(() => audit(rows));
  assert.equal(audit(meteredTrace()).firstTextMs, null);
});

test("a late change needs a new inspection, even before an apparent final result", () => {
  const rows = meteredTrace();
  rows.find((row) => row.event === "bound" && row.step === 1).changed = false;
  const end = rows.at(-1);
  end.changed = 0;
  end.still = 1;
  rows.find((row) => row.event === "budget").limit = 5;
  rows.splice(-2, 0, { event: "motion", source: 9, latest: 10 });
  rows.forEach((row, ms) => {
    row.ms = ms;
  });
  assert.throws(() => audit(rows));
  rows.splice(
    -2,
    1,
    { event: "withdrawn", index: 4 },
    { event: "dispatch", tool: "inspect" },
    { event: "bound", bytes: 130, serial: 12, step: 1 },
    {
      event: "request",
      index: 5,
      imageBytes: 130,
      sentImageBytes: 130,
      sourceFrame: 12,
      reviewingWindow: true,
    },
    { event: "wire", index: 5, number: 5, matched: true, images: 1, inputItems: 2 },
    { event: "response", index: 5, tool: "voice_reply" },
  );
  rows.forEach((row, ms) => {
    row.ms = ms;
  });
  const report = audit(rows);
  assert.equal(report.lateChanges, 1);
  assert.equal(report.replacementSetupMs.median, 1);
  assert.equal(report.withdrawalToSendMs.median, 4);
  for (const e of rows) {
    if (e.event === "request" || e.event === "wire") e.lane = e.index === 5 ? 2 : 1;
  }
  assert.equal(audit(rows).laneSwitches, 1);
  rows.at(-3).lane = 1;
  assert.throws(() => audit(rows), /wrong connection/);
  rows.at(-3).lane = 2;
  assert.equal(report.keys, 1);
  assert.equal(report.changed, 0);
  assert.equal(report.visualInputItems.max, 2);
  rows.at(-3).parent = true;
  assert.throws(() => audit(rows));
});
