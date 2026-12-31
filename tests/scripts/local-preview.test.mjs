import assert from "node:assert/strict";
import childProcess, { execFileSync } from "node:child_process";
import { syncBuiltinESMExports } from "node:module";
import { pruneBackup } from "../../scripts/lib/local-preview-app.mjs";
import {
  copyFileSync,
  mkdirSync,
  existsSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  rmSync,
  utimesSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { integrate } from "../../scripts/lib/local-preview-git.mjs";

function fixture(t) {
  const temp = mkdtempSync(join(tmpdir(), "openhoot-preview-"));
  const saved = process.env;
  process.env = {
    ...saved,
    GIT_CONFIG_GLOBAL: "/dev/null",
    GIT_AUTHOR_NAME: "Preview test",
    GIT_COMMITTER_NAME: "Preview test",
    GIT_AUTHOR_EMAIL: "preview@example.test",
    GIT_COMMITTER_EMAIL: "preview@example.test",
  };
  t.after(() => {
    process.env = saved;
    rmSync(temp, { recursive: true, force: true });
  });
  const root = join(temp, "repo");
  const source = join(temp, "source");
  const git = (...args) =>
    execFileSync("git", args, { cwd: root, encoding: "utf8", stdio: "pipe" }).trim();
  execFileSync("git", ["init", "-q", "-b", "main", root]);

  function commit(file, value) {
    writeFileSync(join(root, file), value + "\n");
    git("add", file);
    git("commit", "-m", value);
    return git("rev-parse", "HEAD");
  }

  const base = commit("capture", "original");
  function feature(title, file) {
    const branch = "henry-" + title;
    git("switch", "-c", branch, "main");
    return { title, branch, sha: commit(file, title) };
  }
  return { root, source, git, feature, commit, config: { root, source, base, tools: base } };
}

test("integrates only pinned commits and removes a feature without touching ongoing edits", (t) => {
  const { root, source, git, feature, commit, config } = fixture(t);
  const display = feature("display", "capture");
  const tasks = feature("tasks", "timer");
  const tip = commit("timer", "later");
  writeFileSync(join(root, "capture"), "staged");
  git("add", "capture");
  writeFileSync(join(root, "capture"), "in progress");
  writeFileSync(join(root, "notes"), "untracked");

  const features = [display, tasks];
  const result = integrate({ ...config, features });
  assert.equal(git("-C", source, "rev-parse", "HEAD"), result.sha);
  assert.deepEqual(result.features, features);
  assert.deepEqual(result.conflicts, []);
  assert.equal(readFileSync(join(source, "capture"), "utf8"), "display\n");
  assert.equal(readFileSync(join(source, "timer"), "utf8"), "tasks\n");
  assert.equal(existsSync(join(source, "notes")), false);

  const next = integrate({ ...config, features: [tasks], live: features });
  assert.deepEqual(next.features, [tasks]);
  assert.equal(readFileSync(join(source, "capture"), "utf8"), "original\n");
  assert.equal(git("branch", "--show-current"), tasks.branch);
  assert.equal(git("rev-parse", "HEAD"), tip);
  assert.equal(git("show", ":capture"), "staged");
  assert.equal(readFileSync(join(root, "capture"), "utf8"), "in progress");
  assert.equal(readFileSync(join(root, "notes"), "utf8"), "untracked");
});

test("a conflict skips one feature, preserves its previous pin and allows unrelated updates", (t) => {
  const { config, source, feature, commit } = fixture(t);
  const display = feature("display", "capture");
  const dictionary = feature("dictionary", "words");
  const update = { ...dictionary, sha: commit("capture", "conflicting edit") };
  const tasks = feature("tasks", "timer");
  const features = [display, update, tasks];
  const first = integrate({ ...config, features });
  assert.deepEqual(first.features, [display, tasks]);
  assert.deepEqual(first.conflicts, [
    { branch: update.branch, sha: update.sha, files: ["capture"] },
  ]);
  assert.equal(existsSync(join(source, "words")), false);

  // An earlier submission must not evict an unchanged feature later in the queue.
  for (const live of [
    [display, dictionary],
    [dictionary, display],
  ]) {
    const queued = live.map((pin) => (pin === dictionary ? update : pin));
    const next = integrate({ ...config, features: [...queued, tasks], live });
    assert.deepEqual(new Set(next.features), new Set([display, dictionary, tasks]));
    assert.deepEqual(next.conflicts, first.conflicts);
    assert.equal(readFileSync(join(source, "capture"), "utf8"), "display\n");
    assert.equal(readFileSync(join(source, "words"), "utf8"), "dictionary\n");
    assert.equal(readFileSync(join(source, "timer"), "utf8"), "tasks\n");
  }
});

test("retires merged and squashed features when main contains their changes", (t) => {
  const { config, git, feature, commit } = fixture(t);
  const merged = feature("display", "capture");
  const words = feature("dictionary", "words");
  const squashed = { ...words, sha: commit("spelling", "correction") };
  const tasks = feature("tasks", "timer");
  git("switch", "main");
  git("merge", "--ff-only", merged.sha);
  git("merge", "--squash", squashed.sha);
  git("commit", "-m", "Include both dictionary changes");
  const base = git("rev-parse", "main");
  const result = integrate({ ...config, base, features: [merged, squashed, tasks] });
  assert.deepEqual(result.retired.sort(), [merged.branch, squashed.branch].sort());
  assert.deepEqual(result.features, [tasks]);
  assert.deepEqual(result.conflicts, []);
});

test("keeps a local compatibility edit scoped to the exact combination that needs it", (t) => {
  const { config, root, source, git, feature } = fixture(t);
  const display = feature("display", "capture");
  const tasks = feature("tasks", "timer");
  const features = [display, tasks];
  integrate({ ...config, features });
  writeFileSync(join(source, "capture"), "compatible\n");
  git("-C", source, "commit", "-am", "Adapt the two interfaces");
  const fixes = [
    { requires: features.map((f) => f.sha), commit: git("-C", source, "rev-parse", "HEAD") },
  ];
  integrate({ ...config, features, fixes });
  assert.equal(readFileSync(join(source, "capture"), "utf8"), "compatible\n");
  integrate({ ...config, features: [display], fixes });
  assert.equal(readFileSync(join(source, "capture"), "utf8"), "display\n");
  assert.equal(readFileSync(join(root, "capture"), "utf8"), "original\n");
});

test("refuses to use an unrelated checkout as the integration directory", (t) => {
  const { config, root } = fixture(t);
  assert.throws(() => integrate({ ...config, source: root, features: [] }));
  assert.equal(readFileSync(join(root, "capture"), "utf8"), "original\n");
});

function cliFixture(t) {
  const repo = fixture(t);
  const { root, git, commit } = repo;
  mkdirSync(join(root, "scripts/lib"), { recursive: true });
  for (const script of [
    "local-preview.mjs",
    "lib/local-preview-app.mjs",
    "lib/local-preview-git.mjs",
  ]) {
    copyFileSync(
      new URL("../../scripts/" + script, import.meta.url),
      join(root, "scripts", script),
    );
  }
  git("add", "scripts");
  const base = commit("scripts/build.sh", "echo synthetic-build-attempt; exit 1");
  git("update-ref", "refs/remotes/origin/main", base);
  const manager = join(root, "scripts/local-preview.mjs");
  const cli = (cmd) => execFileSync(process.execPath, [manager, cmd], { cwd: root, stdio: "pipe" });
  cli("init");
  const home = join(root, "output/local-preview");
  let timestamp = 1_700_000_000;
  function enqueue(request) {
    const file = join(home, "runtime", "request-" + crypto.randomUUID() + ".json");
    writeFileSync(file, JSON.stringify(request));
    timestamp += 1;
    utimesSync(file, timestamp, timestamp);
  }
  return { ...repo, home, cli, enqueue };
}

const macOnly = { skip: process.platform !== "darwin" };

test(
  "a rewritten submission cannot discard its replacement or another ready feature",
  macOnly,
  (t) => {
    const { home, cli, git, feature, enqueue } = cliFixture(t);
    const old = feature("display", "capture");
    enqueue({ action: "ready", ...old });
    git("commit", "--amend", "-m", "Rewrite display before collection");
    const replacement = { ...old, sha: git("rev-parse", "HEAD") };
    const tasks = feature("tasks", "timer");
    enqueue({ action: "ready", ...replacement });
    enqueue({ action: "ready", ...tasks });
    assert.throws(() => cli("once"));
    const state = JSON.parse(readFileSync(join(home, "state.json"), "utf8"));
    assert.deepEqual(state.features, [replacement, tasks]);
    assert.deepEqual(JSON.parse(cli("status")).pending, []);
    assert.match(
      readFileSync(join(home, "runtime/build.log"), "utf8"),
      /^synthetic-build-attempt$/m,
    );
  },
);

test(
  "a rejected batch resumes a queued selection but cannot cause a build by itself",
  macOnly,
  (t) => {
    const { home, cli, git, feature, enqueue } = cliFixture(t);
    const queued = feature("display", "capture");
    const stale = feature("tasks", "timer");
    git("commit", "--amend", "-m", "Replace the queued task commit");
    const file = join(home, "state.json");
    const state = JSON.parse(readFileSync(file, "utf8"));
    enqueue({ action: "ready", ...stale });
    assert.throws(() => cli("once"), /No valid Preview requests/);
    assert.equal(JSON.parse(cli("status")).phase, "failed");

    // Another request arrived as the previous build finished. Only the saved selection is usable.
    writeFileSync(file, JSON.stringify({ ...state, phase: "queued", features: [queued] }));
    enqueue({ action: "ready", ...stale });
    assert.throws(() => cli("once"), /scripts\/build.sh/);
    assert.deepEqual(JSON.parse(readFileSync(file, "utf8")).features, [queued]);
    assert.deepEqual(JSON.parse(cli("status")).pending, []);
    const log = readFileSync(join(home, "runtime/build.log"), "utf8");
    assert.equal(log.match(/^synthetic-build-attempt$/gm)?.length, 1);
  },
);

test("withdrawing a queued feature keeps the live build and its rollback target", macOnly, (t) => {
  const { home, cli, feature, enqueue, git } = cliFixture(t);
  const display = feature("display", "capture");
  const tasks = feature("tasks", "timer");
  const path = join(home, "state.json");
  const initial = JSON.parse(readFileSync(path, "utf8"));
  const live = { managed: true, base: initial.base, build: 2, features: [display] };
  const previous = { managed: true, build: 1, features: [] };
  const queued = {
    ...initial,
    phase: "queued",
    live,
    previous,
    features: [display, tasks],
    lastBuild: 3,
  };
  writeFileSync(path, JSON.stringify(queued));
  enqueue({ action: "remove", branch: tasks.branch });
  cli("once");
  const restored = JSON.parse(readFileSync(path, "utf8"));
  assert.deepEqual(restored.live, live);
  assert.deepEqual(restored.previous, previous);
  assert.deepEqual(restored.features, [display]);
  assert.equal(restored.lastBuild, 3);
  assert.equal(restored.phase, "idle");

  // An explicit rebuild of the live selection still has work to do after a stale request.
  writeFileSync(path, JSON.stringify({ ...restored, phase: "queued", pendingRebuild: true }));
  git("commit", "--amend", "-m", "Replace withdrawn task");
  enqueue({ action: "ready", ...tasks });
  assert.throws(() => cli("once"), /scripts\/build.sh/);
  assert.deepEqual(JSON.parse(readFileSync(path, "utf8")).previous, previous);
});

test("a failed rollback leaves later ready and remove requests for the next pass", macOnly, (t) => {
  const { cli, feature, enqueue } = cliFixture(t);
  const pin = feature("display", "capture");
  const later = [
    { action: "ready", ...pin },
    { action: "remove", branch: pin.branch },
  ];
  enqueue({ action: "rollback" });
  for (const request of later) enqueue(request);
  assert.throws(() => cli("once"), /No verified previous bundle/);
  const status = JSON.parse(cli("status"));
  assert.deepEqual(status.pending, later);
  assert.deepEqual(status.features, []);
});

test("a batch with a failed build never replaces the installed client", macOnly, (t) => {
  const { home, cli, git, feature, enqueue } = cliFixture(t);
  const app = join(home, "live/OpenHoot.app");
  mkdirSync(app);
  writeFileSync(join(app, "unchanged"), "last good build");
  const inputs = [feature("preview-one", "capture"), feature("preview-two", "words")];
  for (const pin of inputs) enqueue({ action: "ready", ...pin });
  assert.throws(() => cli("once"));
  const status = JSON.parse(cli("status"));
  assert.equal(status.phase, "failed");
  assert.equal(status.pending.length, 0);
  assert.equal(status.features.length, 2);
  assert.ok(status.features.every((f) => f.state === "queued"));
  assert.equal(readFileSync(join(app, "unchanged"), "utf8"), "last good build");
  assert.equal(
    readFileSync(join(home, "runtime/build.log"), "utf8").match(/^synthetic-build-attempt$/gm)
      ?.length,
    1,
  );
  assert.equal(git("branch", "--show-current"), inputs[1].branch);
});

test("only a superseded, verified manager backup can be retired", (t) => {
  const home = realpathSync(mkdtempSync(join(tmpdir(), "preview-retention-")));
  t.after(() => rmSync(home, { recursive: true, force: true }));
  const path = join(home, "backups", crypto.randomUUID(), "OpenHoot.app");
  const resources = join(path, "Contents/Resources");
  mkdirSync(resources, { recursive: true });
  const old = { managed: true, id: "old", path };
  const live = { id: "current" },
    previous = { id: "undo" };
  const state = { live, previous };
  // Stub system tools only for this disposable fixture.
  let processes = "";
  const shell = t.mock.method(childProcess, "execFileSync", (cmd) => {
    if (cmd === "/usr/bin/plutil") return "ai.adastralab.openhoot.preview";
    if (cmd === "/usr/bin/codesign") return "";
    if (cmd === "/bin/ps") return processes;
    assert.fail(cmd);
  });
  syncBuiltinESMExports();
  t.after(() => {
    shell.mock.restore();
    syncBuiltinESMExports();
  });
  const metadata = (buildId) =>
    writeFileSync(
      join(resources, "build-info.json"),
      JSON.stringify({ buildId, buildNumber: "1", buildEnvironment: "preview" }),
    );
  metadata(old.id);
  pruneBackup(home, { ...old, managed: false }, state);
  pruneBackup(home, old, { live, previous: old });
  pruneBackup(home, old, { live: old, previous });
  pruneBackup(home, old, { live, previous: null });
  pruneBackup(join(home, "other"), old, state);
  assert.equal(shell.mock.callCount(), 0);
  metadata("changed");
  pruneBackup(home, old, state);
  assert.ok(existsSync(path));
  metadata(old.id);
  processes = " 123 " + join(path, "Contents/MacOS/OpenHoot");
  pruneBackup(home, old, state);
  assert.ok(existsSync(path));
  processes = "";
  pruneBackup(home, old, state);
  assert.ok(!existsSync(path));
});
