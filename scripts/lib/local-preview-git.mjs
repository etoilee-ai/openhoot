// The private checkout owns its index, merge state and resolution cache.
import { execFileSync, spawnSync } from "node:child_process";
import { existsSync, realpathSync } from "node:fs";
import { join } from "node:path";

export function git(cwd, ...args) {
  return execFileSync("git", args, {
    cwd,
    encoding: "utf8",
    stdio: ["ignore", "pipe", "pipe"],
  }).trim();
}

function absorbed(source, base, sha) {
  // Squash merges can produce an identical tree with different ancestry.
  const result = spawnSync("git", ["merge-tree", "--write-tree", base, sha], {
    cwd: source,
    encoding: "utf8",
  });
  if (result.status === 1) return false;
  if (result.status !== 0) throw new Error(result.stderr || "Cannot check against main");
  return result.stdout.trim() === git(source, "rev-parse", base + "^{tree}");
}

function merge(source, sha, label) {
  if (git(source, "merge-base", "HEAD", sha) === sha) return [];
  const result = spawnSync("git", ["merge", "--no-ff", "--no-commit", sha], {
    cwd: source,
    encoding: "utf8",
  });
  const files = git(source, "diff", "--name-only", "--diff-filter=U", "-z")
    .split("\0")
    .filter(Boolean);
  if (files.length) {
    git(source, "merge", "--abort");
    return files;
  }
  // Git exits 1 even if rerere staged every previously reviewed resolution.
  if (
    result.status !== 0 &&
    !(result.status === 1 && existsSync(join(source, ".git/MERGE_HEAD")))
  ) {
    throw new Error(result.stderr || "Failed to merge " + label);
  }
  git(source, "diff", "--cached", "--check");
  git(
    source,
    "commit",
    "--quiet",
    "-m",
    "Include " + label + " in local Preview",
    "-m",
    "Agent: Codex",
  );
  return [];
}

export function integrate({ root, source, base, tools, features, live = [], fixes = [] }) {
  const run = (...args) => git(source, ...args);
  if (!existsSync(source)) {
    git(root, "init", "--quiet", source);
    run("config", "openhoot.preview", realpathSync(root));
    run("config", "user.name", "OpenHoot Local Preview");
    run("config", "user.email", "local-preview@localhost");
    run("config", "rerere.enabled", "true");
    run("config", "rerere.autoupdate", "true");
    run("config", "commit.gpgsign", "false");
  }
  if (
    realpathSync(source) !== run("rev-parse", "--show-toplevel") ||
    run("config", "--local", "openhoot.preview") !== realpathSync(root)
  ) {
    throw new Error("Expected the private Preview checkout");
  }
  if (existsSync(join(source, ".git/MERGE_HEAD"))) run("merge", "--abort");
  if (run("status", "--porcelain")) throw new Error("Private Preview checkout has local edits");
  const ids = [...new Set([base, tools, ...features.map((f) => f.sha), ...live.map((f) => f.sha)])];
  for (const id of ids) {
    if (!/^[0-9a-f]{40}$/.test(id)) throw new Error("Expected a pinned commit");
  }
  const missing = ids.filter(
    (id) => spawnSync("git", ["cat-file", "-e", id + "^{commit}"], { cwd: source }).status !== 0,
  );
  if (missing.length)
    run("fetch", "--no-tags", "--no-write-fetch-head", realpathSync(root), ...missing);
  for (const sha of ids) run("update-ref", "refs/local-preview/pins/" + sha, sha);
  run("switch", "--detach", "--quiet", base);
  if (!absorbed(source, base, tools)) {
    const files = merge(source, tools, "local controls");
    if (files.length) throw new Error("Preview controls conflict with main in " + files.join(", "));
  }
  const included = [],
    conflicts = [],
    retired = [];
  // Process unchanged live pins first so an incoming edit can't evict them.
  const priority = (f) =>
    live.some((old) => old.branch === f.branch && old.sha === f.sha) ? 0 : 1;
  for (const feature of features.toSorted((a, b) => priority(a) - priority(b))) {
    const { sha, branch } = feature;
    if (absorbed(source, base, sha)) {
      retired.push(branch);
      continue;
    }
    const files = merge(source, sha, branch);
    if (!files.length) {
      included.push(feature);
      continue;
    }
    conflicts.push({ branch, sha, files });
    const old = live.find((f) => f.branch === branch);
    if (old && old.sha !== sha && !merge(source, old.sha, branch).length) included.push(old);
  }
  // Locally reviewed compatibility commits only apply with all their prerequisites.
  for (const { requires, commit } of fixes) {
    if (![commit, ...requires].every((id) => /^[0-9a-f]{40}$/.test(id)))
      throw new Error("Invalid compatibility commit");
    if (!requires.every((id) => run("merge-base", "HEAD", id) === id)) continue;
    const patch = execFileSync("git", ["diff", commit + "^", commit, "--binary"], { cwd: source });
    const apply = (...args) =>
      spawnSync("git", ["apply", ...args], { cwd: source, input: patch, encoding: "utf8" });
    if (apply("--reverse", "--check").status === 0) continue;
    const result = apply("--index");
    if (result.status !== 0)
      throw new Error(result.stderr || "Review compatibility patch " + commit);
    run("commit", "--quiet", "-C", commit);
  }
  included.sort(
    (a, b) =>
      features.findIndex((f) => f.branch === a.branch) -
      features.findIndex((f) => f.branch === b.branch),
  );
  return { sha: run("rev-parse", "HEAD"), features: included, conflicts, retired };
}
