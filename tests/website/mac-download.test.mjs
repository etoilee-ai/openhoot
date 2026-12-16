import assert from "node:assert/strict";
import { createRequire } from "node:module";
import { afterEach, test } from "node:test";

const require = createRequire(import.meta.url);
const { latestMacBuild } = require("../../packages/website/lib/mac-download.ts");
const originalBase = process.env.OPENHOOT_DOWNLOAD_BASE_URL;
const preview = "https://updates-dev.openhoot.ai";
const path = "/macos/arm64/openhoot-macos-arm64.dmg";
const headers = {
  "content-type": "application/x-apple-diskimage",
  "content-length": "1000",
  "last-modified": "Mon, 01 Jun 2026 10:05:00 GMT",
};

afterEach(() => {
  if (originalBase === undefined) delete process.env.OPENHOOT_DOWNLOAD_BASE_URL;
  else process.env.OPENHOOT_DOWNLOAD_BASE_URL = originalBase;
});

test("direct downloads check the fixed Apple silicon preview DMG without reading the update feed", async (t) => {
  delete process.env.OPENHOOT_DOWNLOAD_BASE_URL;
  const request = t.mock.method(globalThis, "fetch", async (source, options) => {
    assert.equal(source, preview + path);
    assert.equal(options.method, "HEAD");
    assert.equal(options.redirect, "error");
    assert.equal(options.cache, "no-store");
    assert.ok(options.signal instanceof AbortSignal);
    return new Response(null, { headers });
  });
  assert.equal((await latestMacBuild()).url, preview + path);
  assert.equal(request.mock.callCount(), 1);
});

test("the configured installer stays available when the optional version is stale or missing", async (t) => {
  const base = "https://downloads.example.org/preview";
  process.env.OPENHOOT_DOWNLOAD_BASE_URL = base + "/";
  let modified = "Mon, 01 Jun 2026 10:06:00 GMT";
  t.mock.method(globalThis, "fetch", async (source) => {
    if (source === base + path) return new Response(null, { headers });
    assert.equal(source, base + "/macos/arm64/appcast.xml");
    if (!modified) throw new Error("offline");
    return new Response(
      '<sparkle:shortVersionString>2026.6.3</sparkle:shortVersionString><enclosure url="https://example.org/app.zip"/>',
      { headers: { "last-modified": modified } },
    );
  });
  const page = () => latestMacBuild({ includeVersion: true });
  assert.deepEqual(await page(), { url: base + path, version: "2026.6.3" });
  modified = "Mon, 01 Jun 2026 10:04:00 GMT";
  assert.equal((await page()).version, undefined);
  modified = "";
  assert.deepEqual(await page(), { url: base + path, version: undefined });
});

test("missing, redirected, empty or invalid installers never fall back to a ZIP", async (t) => {
  delete process.env.OPENHOOT_DOWNLOAD_BASE_URL;
  let response;
  t.mock.method(globalThis, "fetch", async () => response);
  for (response of [
    new Response(null, { status: 404 }),
    Response.redirect(preview + "/update.zip"),
    new Response(null, { headers: { ...headers, "content-length": "0" } }),
    new Response(null, { headers: { "content-type": "application/zip" } }),
    new Response(null, { headers: { "content-type": "text/html" } }),
    new Response(null),
  ]) {
    await assert.rejects(latestMacBuild(), /Mac installer|Invalid Mac disk image/);
  }
});
