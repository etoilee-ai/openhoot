// Recheck a completed browser run without launching Chrome, OpenHoot or the model.
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

function timing(values) {
  if (!values.length) return null;
  const sorted = values.toSorted((a, b) => a - b);
  const middle = Math.floor(sorted.length / 2);
  return {
    median: (sorted[middle] + sorted[Math.floor((sorted.length - 1) / 2)]) / 2,
    p90: sorted[Math.ceil(sorted.length * 0.9) - 1],
    max: sorted.at(-1),
  };
}

export function audit(events) {
  let active, answer, dispatched, pending, frame, start, end;
  let time = -1,
    requests = 0,
    changed = 0,
    refreshed = 0,
    paired = 0;
  let ready = false,
    visits = 0,
    directions = 0;
  let limit,
    sent = 0,
    wire,
    withdrawn = 0,
    overviews = 0,
    recheck = false,
    invalidated = false,
    focused = 0;
  const sourceBytes = [],
    visualInputItems = [],
    imageBytes = [];
  let firstEvent,
    firstText,
    lateChanges = 0;
  let previousLane, withdrawnAt;
  let laneSwitches = 0;
  const replacementSetup = [],
    withdrawalToSend = [];
  const toEvent = [],
    toText = [],
    afterText = [];
  const keys = [],
    model = [],
    dispatch = [],
    feedback = [],
    intervals = [];
  for (const e of events) {
    function check(valid, cause) {
      if (!valid) throw new Error(`After ${keys.length} keys at ${time} ms: ${cause}`);
    }
    check(!end && Number.isSafeInteger(e.ms) && e.ms >= time, "out-of-order event");
    time = e.ms;
    if (e.event === "ready") ready = e.model === "gpt-6.1-terra";
    if (e.event === "budget") {
      check(!limit && !start && Number.isSafeInteger(e.limit) && e.limit > 0, "invalid budget");
      limit = e.limit;
    }
    if (e.event === "confirmed") {
      check(ready && !start, "unexpected voice turn");
      start = e;
    }
    if (!start) continue;
    switch (e.event) {
      case "request":
        check(
          !active && !pending && !answer && e.index === ++requests,
          "overlap, missing receipt or request gap",
        );
        if (e.directional)
          check(frame && e.imageBytes === frame.bytes, "missing directional picture");
        check(!recheck && !dispatched, "missing fresh inspection");
        active = e;
        wire = undefined;
        answer = dispatched = undefined;
        break;
      case "wire":
        check(limit && active && !pending && e.index === active.index, "orphaned wire request");
        check(e.number === ++sent && sent <= limit, "request budget exceeded or lost event");
        if (active.lane !== undefined || e.lane !== undefined) {
          check([1, 2].includes(e.lane) && e.lane === active.lane, "wrong connection for decision");
          if (previousLane !== undefined && previousLane !== e.lane) laneSwitches++;
          previousLane = e.lane;
        }
        if (withdrawnAt !== undefined) {
          check(
            active.reviewingWindow && active.sourceFrame === frame?.serial,
            "stale replacement",
          );
          replacementSetup.push(time - active.ms);
          withdrawalToSend.push(time - withdrawnAt);
          withdrawnAt = undefined;
        }
        if (active.sourceFrame !== undefined) {
          check(e.images === 1 && e.matched === true, "sent picture differs from the bound frame");
          check(
            active.sourceFrame === frame?.serial && active.sentImageBytes > 0,
            "wrong wire frame",
          );
        }
        if (active.directional || active.reviewingWindow) {
          check(e.parent !== true, "old pictures in directional context");
          check(!active.reviewingWindow || !active.focused, "a reinspection needs a full image");
          if (e.inputItems !== undefined) {
            check(Number.isSafeInteger(e.inputItems) && e.inputItems > 0, "invalid context length");
            visualInputItems.push(e.inputItems);
          }
        }
        firstEvent = firstText = undefined;
        wire = e;
        break;
      case "first_event":
      case "first_text":
        if (!limit) break;
        check(active && wire && active.index === e.index, "orphaned streaming event");
        if (e.event === "first_text") firstText ??= time;
        else firstEvent ??= time;
        break;
      case "motion":
        check(
          (active?.directional || active?.reviewingWindow) &&
            frame &&
            frame.serial === e.source &&
            e.latest > e.source,
          "wrong motion frame",
        );
        invalidated = true;
        if (frame.changed === false && keys.at(-1)?.step === frame.step) lateChanges++;
        break;
      case "withdrawn":
        check(
          active && active.index === e.index && (active.directional || active.reviewingWindow),
          "no active prediction to withdraw",
        );
        withdrawn++;
        withdrawnAt = time;
        recheck = true;
        active = wire = undefined;
        break;
      case "response":
        check(active && active.index === e.index, "response with no request");
        if (limit) check(wire?.index === e.index, "response without request payload");
        if (e.overview) {
          check(active.focused && e.tool === "voice_reply", "invalid completion check");
          overviews++;
          recheck = true;
        }
        if (e.tool === "visit_homepage") visits++;
        if (e.tool === "steer") {
          directions++;
          if (limit) {
            check(wire.matched && active.sourceFrame != null, "unverified decision frame");
            check(["U", "D", "L", "R"].includes(e.direction), "missing directional result");
            if (active.focused) focused++;
            sourceBytes.push(active.imageBytes);
            imageBytes.push(active.sentImageBytes);
          }
          check(
            frame && frame.bytes > 0 && active.imageBytes === frame.bytes,
            "missing source picture",
          );
          if (active.sourceFrame !== undefined) {
            check(active.sourceFrame === frame.serial, "wrong source frame");
            paired++;
          }
        }
        answer = { request: active, response: e };
        active = undefined;
        break;
      case "dispatch":
        if (recheck) {
          check(
            !active && !pending && e.tool === "inspect",
            "a retired prediction can only be reobserved",
          );
          dispatched = { response: { tool: "inspect" } };
          answer = undefined;
          recheck = false;
          break;
        }
        check(answer && e.tool === answer.response.tool, "unmatched dispatch");
        dispatched = answer;
        answer = undefined;
        break;
      case "key": {
        check(
          !pending && dispatched?.response.tool === "steer",
          "input without an individual decision",
        );
        check(
          e.step === keys.length + 1 && ["U", "D", "L", "R"].includes(e.direction),
          "invalid input",
        );
        check(
          !invalidated && frame && e.serial > frame.serial && e.step === frame.step + 1,
          "stale preflight",
        );
        const { request, response } = dispatched;
        if (limit) check(response.direction === e.direction, "key differs from model decision");
        if (limit && firstEvent !== undefined) toEvent.push(firstEvent - wire.ms);
        if (limit && firstText !== undefined) {
          toText.push(firstText - wire.ms);
          afterText.push(response.ms - firstText);
        }
        model.push(response.ms - request.ms);
        dispatch.push(time - response.ms);
        if (keys.length) intervals.push(time - keys.at(-1).ms);
        keys.push(e);
        pending = e;
        dispatched = frame = undefined;
        break;
      }
      case "bound":
        check(
          e.step === keys.length && Number.isSafeInteger(e.serial) && e.bytes > 0,
          "bad capture",
        );
        if (pending) {
          check(!e.refresh && e.serial > pending.serial, "no fresh post-input picture");
          feedback.push(time - pending.ms);
          if (e.changed) changed++;
          pending = undefined;
        } else if (e.refresh) {
          check(
            dispatched?.response.tool === "steer" && frame && e.serial > frame.serial,
            "invalid refresh",
          );
          refreshed++;
        } else if (limit) {
          check(
            !active && ["visit_homepage", "inspect", "observe"].includes(dispatched?.response.tool),
            "unbound capture",
          );
          if (frame) check(e.serial > frame.serial, "inspection did not advance");
        }
        dispatched = undefined;
        invalidated = false;
        frame = e;
        break;
      case "finish":
        check(
          !pending &&
            !active &&
            !recheck &&
            !invalidated &&
            !dispatched &&
            keys.length > 0 &&
            e.actions === keys.length,
          "incomplete action history",
        );
        if (limit)
          check(
            answer?.response.tool === "voice_reply" && !answer.request.focused,
            "no full-window answer",
          );
        check(
          e.changed === changed && e.still === keys.length - changed && e.discarded === refreshed,
          "inconsistent totals",
        );
        check(
          visits > 0 && directions === keys.length + refreshed,
          "missing visit or unaccounted decision",
        );
        check(paired === 0 || paired === directions, "incomplete frame identities");
        end = e;
        break;
    }
  }
  if (!end) throw new Error("No completed run in this file");
  return {
    verified: Boolean(
      end.completed && end.over && end.reportedScoreMatches && end.verifiedScore > 0 && changed > 0,
    ),
    gameOver: end.over,
    score: end.verifiedScore,
    reportedScoreMatches: end.reportedScoreMatches,
    requests,
    keys: keys.length,
    changed,
    refreshed,
    matchedFrameIDs: paired,
    ...(limit && {
      wireRequests: sent,
      limit,
      withdrawn,
      overviews,
      focused,
      lateChanges,
      laneSwitches,
      replacementSetupMs: timing(replacementSetup),
      withdrawalToSendMs: timing(withdrawalToSend),
      visualInputItems: timing(visualInputItems),
      firstEventMs: timing(toEvent),
      firstTextMs: timing(toText),
      afterTextMs: timing(afterText),
      sourceImageBytes: timing(sourceBytes),
      sentImageBytes: timing(imageBytes),
    }),
    elapsedMs: end.ms - start.ms,
    firstKeyMs: keys[0].ms - start.ms,
    modelMs: timing(model),
    dispatchMs: timing(dispatch),
    feedbackMs: timing(feedback),
    keyIntervalMs: timing(intervals),
  };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  if (process.argv.length !== 3) throw new Error("Pass the browser measurements directory.");
  const text = readFileSync(join(process.argv[2], "events.jsonl"), "utf8");
  const result = audit(
    text
      .trim()
      .split("\n")
      .map((line) => JSON.parse(line)),
  );
  console.log(JSON.stringify(result, null, 2));
  if (!result.verified) process.exitCode = 1;
}
