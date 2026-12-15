import assert from "node:assert/strict";
import { createRequire } from "node:module";
import { afterEach, test } from "node:test";

const require = createRequire(import.meta.url);
const { latestMacBuild } = require("../../packages/website/lib/mac-download.ts");
const originalBase = process.env.OPENHOOT_DOWNLOAD_BASE_URL;
const preview = "https://updates-dev.openhoot.ai";
const path = "/macos/arm64/openhoot-macos-arm64-123-abcdef012345.zip";

afterEach(() => {
  if (originalBase === undefined) delete process.env.OPENHOOT_DOWNLOAD_BASE_URL;
  else process.env.OPENHOOT_DOWNLOAD_BASE_URL = originalBase;
});

function mockFeed(t, base) {
  let archive;
  t.mock.method(globalThis, "fetch", async (source) => {
    assert.equal(source, `${base}/macos/arm64/appcast.xml`);
    return new Response(`<enclosure url="${archive}"/>`);
  });
  return (url) => {
    archive = url;
    return latestMacBuild();
  };
}

test("preview downloads require a ZIP in the configured openhoot.ai directory", async (t) => {
  delete process.env.OPENHOOT_DOWNLOAD_BASE_URL;
  const buildFrom = mockFeed(t, preview);
  assert.equal((await buildFrom(preview + path)).url, preview + path);
  for (const url of [
    "https://old.example.org" + path,
    preview + ".example.org" + path,
    "https://updates.openhoot.ai" + path,
    preview + path.replace("arm64", "x64"),
    preview + "/macos/arm64/../other.zip",
    preview + path + ".dmg",
  ]) {
    await assert.rejects(buildFrom(url), /no archive/);
  }
});

test("custom feeds keep their own ZIP filenames and reject links outside their directory", async (t) => {
  const base = "https://downloads.example.org/preview";
  process.env.OPENHOOT_DOWNLOAD_BASE_URL = base + "/";
  const buildFrom = mockFeed(t, base);
  const directory = base + "/macos/arm64/";
  for (const name of ["OpenHoot+Preview.zip", "OpenHoot%20Preview.zip"]) {
    assert.equal((await buildFrom(directory + name)).url, directory + name);
  }
  for (const url of [
    preview + path,
    directory + "nested/file.zip",
    directory + "..%2Ffile.zip",
    directory + "other?file.zip",
    directory + "other#file.zip",
  ]) {
    await assert.rejects(buildFrom(url), /no archive/);
  }
});
