import assert from "node:assert/strict";
import { test } from "node:test";
import { execFileSync } from "node:child_process";
import { mkdtempSync, mkdirSync, writeFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { buildEnvironment, createBuildInfo } from "../scripts/lib/build-info.mjs";

test("environment mapping separates CI artifacts, release channels and local builds", () => {
  for (const [env, native, expected] of [
    [{}, true, "dev"],
    [{ CI: "true" }, true, "preview"],
    [{ OPENHOOT_RELEASE_CHANNEL: "preview" }, true, "preview"],
    [{ OPENHOOT_RELEASE_CHANNEL: "stable" }, true, "prod"],
    [{ VERCEL_ENV: "production" }, false, "prod"],
    [{ VERCEL_ENV: "preview" }, false, "preview"],
    [{ VERCEL_ENV: "development" }, false, "dev"],
    [{ OPENHOOT_ENV: "prod" }, false, "prod"],
    [{ OPENHOOT_ENV: "dev", CI: "1" }, true, "dev"],
  ])
    assert.equal(buildEnvironment(env, native), expected);
  assert.throws(() => buildEnvironment({ OPENHOOT_ENV: "bad" }));
  assert.throws(() => buildEnvironment({ VERCEL_ENV: "constructor" }));
  assert.throws(() => buildEnvironment({ VERCEL_ENV: "preview", OPENHOOT_ENV: "prod" }));
  assert.throws(() => buildEnvironment({ OPENHOOT_RELEASE_CHANNEL: "bad" }, true));
});
test("metadata binds the actual source, preserves UTC and identifies repeated builds", () => {
  const cwd = mkdtempSync(join(tmpdir(), "openhoot-build-test-"));
  try {
    const git = (...args) =>
      execFileSync("git", args, {
        cwd,
        stdio: "pipe",
        encoding: "utf8",
      }).trim();
    git("init");
    git("config", "user.email", "build@example.test");
    git("config", "user.name", "Build test");
    mkdirSync(join(cwd, "packages/desktop/app/Resources"), { recursive: true });
    writeFileSync(
      join(cwd, "packages/desktop/app/Resources/Info.plist"),
      "<plist><key>CFBundleShortVersionString</key><string>2026.11.1</string><key>CFBundleVersion</key><string>218</string></plist>",
    );
    git("add", ".");
    git("commit", "-m", "Synthetic build source");
    const now = new Date("2026-11-14T01:02:03.000Z");
    const env = { OPENHOOT_RELEASE_CHANNEL: "stable" };
    const first = createBuildInfo({ env, native: true, cwd, now });
    const second = createBuildInfo({ env, native: true, cwd, now });
    assert.equal(first.commitSha, git("rev-parse", "HEAD"));
    assert.equal(first.dirty, false);
    assert.equal(first.builtAt, now.toISOString());
    assert.equal(first.buildEnvironment, "prod");
    assert.equal(first.buildNumber, "218");
    assert.notEqual(first.buildId, second.buildId);
    assert.throws(() => createBuildInfo({ cwd, env: { GITHUB_SHA: "0".repeat(40) } }));
    writeFileSync(join(cwd, "changed.txt"), "changed");
    assert.equal(createBuildInfo({ cwd, env: {} }).dirty, true);
    assert.throws(() => createBuildInfo({ env, native: true, cwd }));
  } finally {
    rmSync(cwd, { recursive: true, force: true });
  }
});
