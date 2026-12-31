// Run from any worktree. One local macOS worker owns the private checkout and the live bundle.
import { execFileSync, spawnSync } from "node:child_process";
import {
  appendFileSync,
  closeSync,
  existsSync,
  lstatSync,
  mkdirSync,
  openSync,
  readdirSync,
  realpathSync,
  rmSync,
  statSync,
  symlinkSync,
} from "node:fs";
import { createHash } from "node:crypto";
import { dirname, join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { git, integrate } from "./lib/local-preview-git.mjs";
import {
  atomic,
  launch,
  pruneBackup,
  readJSON,
  replace,
  verify,
} from "./lib/local-preview-app.mjs";

const script = fileURLToPath(import.meta.url);
const checkout = dirname(dirname(script));
const common = (cwd) =>
  realpathSync(git(cwd, "rev-parse", "--path-format=absolute", "--git-common-dir"));
const root = dirname(common(checkout));
const home = join(root, "output/local-preview"),
  runtime = join(home, "runtime"),
  source = join(home, "source");
const statePath = join(home, "state.json"),
  log = join(runtime, "build.log"),
  status = join(runtime, "status.json");
const main = () => git(root, "rev-parse", "refs/remotes/origin/main^{commit}");
const label =
  "ai.adastralab.openhoot.local-preview." +
  createHash("sha256").update(root).digest("hex").slice(0, 12);
const [command, arg] = process.argv.slice(2);
const now = () => new Date().toISOString();
const note = (text) => appendFileSync(log, now() + " " + text + "\n");

function privateDirectory(path) {
  mkdirSync(path, { recursive: true, mode: 0o700 });
  const item = lstatSync(path);
  if (
    realpathSync(path) !== path ||
    !item.isDirectory() ||
    item.uid !== process.getuid() ||
    item.mode & 0o077
  )
    throw new Error("Expected a private directory at " + path);
}

function appPath(state) {
  if (!/^(?:preview-\d+|local-preview\/live)$/.test(state.destination))
    throw new Error("Invalid local Preview destination");
  const parent = join(root, "output", state.destination);
  mkdirSync(parent, { recursive: true });
  if (realpathSync(parent) !== parent) throw new Error("Invalid Preview directory");
  return join(parent, "OpenHoot.app");
}

const inFlight = (phase) => ["queued", "building", "waiting"].includes(phase);
function save(state, phase) {
  state.phase = phase;
  if (!inFlight(phase)) delete state.pendingRebuild;
  atomic(statePath, state);
  const features = state.live.features.map((f) => ({ ...f, state: "live" }));
  for (const pin of state.features) {
    if (features.some((f) => f.branch === pin.branch && f.sha === pin.sha)) continue;
    const conflict = state.conflicts.find((c) => c.branch === pin.branch && c.sha === pin.sha);
    features.push({ ...pin, state: conflict ? "conflict" : "queued" });
  }
  atomic(status, {
    phase,
    updated: now(),
    build: state.live.build,
    features,
    canRollback: !!state.previous,
    conflicts: state.conflicts,
  });
}

function init() {
  if (existsSync(statePath)) throw new Error("Preview already configured");
  const state = {
    destination: arg || "local-preview/live",
    tools: git(checkout, "rev-parse", "HEAD"),
    base: main(),
    features: [],
    conflicts: [],
    live: { features: [], build: 0, managed: false },
  };
  const app = appPath(state);
  if (existsSync(app)) {
    const info = verify(app);
    Object.assign(state.live, {
      id: info.buildId,
      build: Number(info.buildNumber),
      sha: info.commitSha,
    });
  }
  state.lastBuild = state.live.build;
  symlinkSync(script, join(home, "manager.mjs"));
  save(state, "idle");
  note("Using " + app);
  console.log(app);
}

function pending() {
  return readdirSync(runtime)
    .filter((file) => /^request-[a-f0-9-]{36}\.json$/i.test(file))
    .map((file) => join(runtime, file))
    .sort((a, b) => statSync(a).mtimeMs - statSync(b).mtimeMs);
}

function request() {
  const req = { action: command };
  if (command === "ready") {
    if (common(process.cwd()) !== common(checkout))
      throw new Error("Run ready inside this repository");
    const branch = git(".", "branch", "--show-current");
    if (!branch || branch === "main" || git(".", "status", "--porcelain"))
      throw new Error("Check and commit the feature on a clean branch before marking it ready");
    req.branch = branch;
    req.sha = git(".", "rev-parse", "HEAD");
    req.title =
      arg || readJSON(statePath).features.find((f) => f.branch === branch)?.title || branch;
  } else if (command === "remove") {
    if (!arg) throw new Error("Provide a branch name");
    req.branch = arg;
  }
  atomic(join(runtime, "request-" + crypto.randomUUID() + ".json"), req);
  console.log("Queued", req);
}

function consume(state, files) {
  let action = "refresh";
  let accepted = 0;
  for (const [i, file] of files.entries()) {
    try {
      const req = readJSON(file);
      const index = state.features.findIndex((f) => f.branch === req.branch);
      switch (req.action) {
        case "ready": {
          const { branch, sha, title } = req;
          if (
            typeof branch !== "string" ||
            branch === "main" ||
            !branch ||
            typeof title !== "string" ||
            !/^[a-f0-9]{40}$/.test(sha)
          )
            throw new Error("Invalid feature");
          if (git(root, "merge-base", sha, "refs/heads/" + branch) !== sha)
            throw new Error("Feature was rewritten before collection. Submit again.");
          state.features[index < 0 ? state.features.length : index] = { branch, sha, title };
          break;
        }
        case "remove":
          if (index >= 0) state.features.splice(index, 1);
          break;
        case "rollback":
          // Apply later requests against the restored selection on the next pass.
          return { action: "rollback", consumed: files.slice(0, i + 1) };
        case "rebuild":
          action = req.action;
          break;
        default:
          throw new Error("Unexpected Preview request");
      }
      accepted++;
    } catch (error) {
      note("Rejected " + file + ": " + error.message);
    }
  }
  return { action: files.length && !accepted ? "rejected" : action, consumed: files };
}

function build(state, result) {
  const number = ++state.lastBuild;
  save(state, "building");
  note(
    "Building Preview " + number + " at " + result.sha + " with " + JSON.stringify(result.features),
  );
  const fd = openSync(log, "a");
  try {
    const env = { ...process.env, OPENHOOT_BUILD_NUMBER: String(number) };
    for (const key of [
      "OPENHOOT_SIGN_IDENTITY",
      "OPENHOOT_DEV_APP_SIGN_IDENTITY",
      "OPENHOOT_VERSION",
      "OPENHOOT_ENV",
      "CI",
    ])
      delete env[key];
    execFileSync("/bin/bash", ["scripts/build.sh", "--preview"], {
      cwd: source,
      env,
      stdio: ["ignore", fd, fd],
    });
  } finally {
    closeSync(fd);
  }
  const candidate = join(source, "output/preview/OpenHoot.app");
  const info = verify(candidate);
  if (info.commitSha !== result.sha || info.dirty || Number(info.buildNumber) !== number)
    throw new Error("Unexpected build provenance");
  return {
    path: candidate,
    id: info.buildId,
    build: number,
    features: result.features,
    base: state.base,
    sha: result.sha,
    managed: true,
  };
}

function needsRefresh(state, base) {
  return base !== state.base || inFlight(state.phase);
}

async function processQueue(state, files, base) {
  const { action, consumed } = consume(state, files);
  // A later submission can be stale even though a previous build deferred installation for it.
  if (action === "rejected" && !needsRefresh(state, base)) {
    for (const file of consumed) rmSync(file);
    throw new Error("No valid Preview requests. Check the build log.");
  }
  // A queued selection can return to the live set. Only an explicit rebuild should
  // replace an identical live bundle and displace its useful rollback target.
  if (action === "rebuild") state.pendingRebuild = true;
  if (action === "rollback") delete state.pendingRebuild;
  state.base = base;
  save(state, "queued");
  // New requests arriving during a build stay on disk for the next pass.
  for (const file of consumed) rmSync(file);
  const app = appPath(state);
  let next;
  if (action === "rollback") {
    next = state.previous;
    if (!next || verify(next.path).buildId !== next.id)
      throw new Error("No verified previous bundle");
  } else {
    const fixes = join(home, "fixes.json");
    const result = integrate({
      root,
      source,
      base,
      tools: state.tools,
      features: state.features,
      live: state.live.features,
      fixes: existsSync(fixes) ? readJSON(fixes) : [],
    });
    state.conflicts = result.conflicts;
    state.features = state.features.filter((f) => !result.retired.includes(f.branch));
    for (const issue of result.conflicts) note("Conflict " + JSON.stringify(issue));
    // Keep a working combination if two simultaneous edits can't be reconciled.
    const lost = state.live.features.find(
      (old) =>
        state.features.some((f) => f.branch === old.branch) &&
        !result.features.some((f) => f.branch === old.branch),
    );
    if (lost) throw new Error("Keeping current build to preserve " + lost.branch);
    const same =
      base === state.live.base &&
      JSON.stringify(result.features) === JSON.stringify(state.live.features);
    if (
      !state.pendingRebuild &&
      (same || (!result.features.length && !state.live.managed && result.conflicts.length))
    ) {
      save(state, result.conflicts.length ? "conflict" : "idle");
      return;
    }
    next = build(state, result);
    if (pending().length) {
      save(state, "queued");
      return;
    }
  }
  save(state, "waiting");
  const previous = await replace({
    home,
    runtime,
    app,
    candidate: next.path,
    live: state.live,
    managed: next.managed,
  });
  const obsolete = state.previous;
  state.previous = previous;
  state.live = { ...next };
  delete state.live.path;
  if (action === "rollback") {
    state.features = next.features;
    state.conflicts = [];
  }
  note("Running Preview " + next.build + " at " + app);
  save(state, state.conflicts.length ? "conflict" : "idle");
  // Never prune on a failed switch or before the new recovery target is durable.
  if (action !== "rollback") {
    try {
      pruneBackup(home, obsolete, state);
    } catch (error) {
      note("Kept old backup: " + error.message);
    }
  }
}

async function worker(once) {
  let poll = 0;
  do {
    const state = readJSON(statePath);
    const files = pending();
    if (!once && files.some((file) => Date.now() - statSync(file).mtimeMs < 3000)) {
      await sleep(1000);
      continue;
    }
    try {
      if (files.length || once || poll++ % 15 === 0) {
        const base = main();
        if (files.length || needsRefresh(state, base)) {
          await processQueue(state, files, base);
        }
      }
    } catch (error) {
      note(error.stack);
      save(state, "failed");
      if (once) throw error;
    }
    if (once) break;
    await sleep(2000);
  } while (!once);
}

function running() {
  // A sandbox may not be able to enumerate launchd jobs. The kernel lock is authoritative.
  return (
    spawnSync("/usr/bin/lockf", ["-k", "-t", "0", join(home, "worker.lock"), "/usr/bin/true"], {
      stdio: "ignore",
    }).status === 75
  );
}
async function start() {
  if (running()) return;
  const output = join(home, "worker.log");
  execFileSync("/bin/launchctl", [
    "submit",
    "-l",
    label,
    "-o",
    output,
    "-e",
    output,
    "--",
    "/usr/bin/env",
    "PATH=" + process.env.PATH,
    process.execPath,
    realpathSync(join(home, "manager.mjs")),
    "watch",
  ]);
  await sleep(1500);
  if (!running()) throw new Error("Preview worker failed to start. Check " + output);
}

async function mainCommand() {
  if (command === "init") {
    privateDirectory(home);
    privateDirectory(runtime);
    init();
    return;
  }
  if (!existsSync(statePath)) throw new Error("Run init from the manager checkout first");
  privateDirectory(home);
  privateDirectory(runtime);
  switch (command) {
    case "status":
      console.log(
        JSON.stringify(
          { ...readJSON(status), pending: pending().map(readJSON), worker: running() },
          null,
          2,
        ),
      );
      break;
    case "start":
      await start();
      break;
    case "stop":
      execFileSync("/bin/launchctl", ["remove", label]);
      break;
    case "open": {
      const state = readJSON(statePath);
      const app = appPath(state);
      if (verify(app).buildId !== state.live.id) throw new Error("Unexpected app");
      await launch(app, runtime, state.live.managed);
      break;
    }
    case "ready":
    case "remove":
    case "rollback":
    case "rebuild":
      request();
      await start();
      break;
    case "watch":
    case "once":
      execFileSync(
        "/usr/bin/lockf",
        ["-k", "-t", "0", join(home, "worker.lock"), process.execPath, script, "worker", command],
        { stdio: "inherit" },
      );
      break;
    case "worker":
      await worker(arg === "once");
      break;
    default:
      throw new Error(
        "Commands: init [preview-N], start, ready [title], status, remove <branch>, rebuild, rollback, open, stop",
      );
  }
}
mainCommand().catch((error) => {
  console.error(error.message);
  process.exitCode = 1;
});
