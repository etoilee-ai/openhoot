import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

test("registers one Chrome origin and leaves other installations alone", (t) => {
  const home = mkdtempSync(join(tmpdir(), "openhoot-chrome-"));
  t.after(() => rmSync(home, { recursive: true, force: true }));
  const bundle = join(home, "OpenHoot.app");
  const bin = join(bundle, "Contents/MacOS");
  const executable = join(bin, "OpenHoot");
  mkdirSync(bin, { recursive: true });
  writeFileSync(executable, "", { mode: 0o700 });
  const script = fileURLToPath(new URL("../../scripts/skydive-chrome.mjs", import.meta.url));
  const run = () => spawnSync(process.execPath, [script, bundle], { env: { HOME: home } });
  assert.equal(run().status, 0);
  assert.equal(run().status, 0);
  const file = join(
    home,
    "Library/Application Support/Google/Chrome/NativeMessagingHosts/ai.openhoot.skydive.json",
  );
  const host = JSON.parse(readFileSync(file, "utf8"));
  assert.equal(host.path, executable);
  assert.equal(statSync(file).mode & 0o077, 0);
  assert.deepEqual(host.allowed_origins, ["chrome-extension://bjpldfildngfmpjafllkldcmpnpkfcjn/"]);
  const other = JSON.stringify({ ...host, path: "/another/installation" });
  writeFileSync(file, other);
  const result = run();
  assert.notEqual(result.status, 0);
  assert.match(result.stderr.toString(), /Existing host differs/);
  assert.equal(readFileSync(file, "utf8"), other);
});
