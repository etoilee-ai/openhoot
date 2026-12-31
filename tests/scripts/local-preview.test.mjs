import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import {
  copyFileSync,
  mkdirSync,
  existsSync,
  mkdtempSync,
  readFileSync,
  rmSync,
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

test(
  "a batch with a failed build never replaces the installed client",
  { skip: process.platform !== "darwin" },
  (t) => {
    const { root, git, commit, feature } = fixture(t);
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
    const cli = (cmd) =>
      execFileSync(process.execPath, [manager, cmd], { cwd: root, stdio: "pipe" });
    cli("init");
    const home = join(root, "output/local-preview");
    const app = join(home, "live/OpenHoot.app");
    mkdirSync(app);
    writeFileSync(join(app, "unchanged"), "last good build");
    const inputs = [feature("preview-one", "capture"), feature("preview-two", "words")];
    for (const pin of inputs) {
      writeFileSync(
        join(home, "runtime", "request-" + crypto.randomUUID() + ".json"),
        JSON.stringify({ action: "ready", ...pin }),
      );
    }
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
  },
);
