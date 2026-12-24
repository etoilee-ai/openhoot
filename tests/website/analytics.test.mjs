import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { test } from "node:test";

const require = createRequire(import.meta.url);
const { collect, directDownload } = require("../../packages/website/server/analytics.ts");
const { reportWebsite } = require("../../packages/website/lib/website-events.ts");
const origin = "https://openhoot.ai";
const id = "1ecf5f08-e4ed-4ab6-952b-6a56bbeb4597";
const desktop = { id, app_version: "2026.12.1", build_number: "429", release_channel: "preview" };
const page = { id, event: "website_page_viewed", page: "home" };
const token = "phc_test_fixture";
const events = JSON.parse(readFileSync(new URL("../fixtures/usage-events.json", import.meta.url)));

function request(data, headers = {}, host = origin) {
  return new Request(host + "/api/analytics", {
    method: "POST",
    headers: { "content-type": "application/json", ...headers },
    body: typeof data === "string" ? data : JSON.stringify(data),
  });
}

function setup(t, status = 200) {
  const sent = [];
  const saved = process.env;
  process.env = { VERCEL_ENV: "production", OPENHOOT_POSTHOG_PROJECT_740206_TOKEN: token };
  t.after(() => {
    process.env = saved;
  });
  t.mock.method(globalThis, "fetch", async (url, options) => {
    sent.push({ url, options, data: JSON.parse(options.body) });
    return new Response(null, { status });
  });
  return sent;
}

test("Mac and web share one US destination and forward only the accepted properties", async (t) => {
  const sent = setup(t);
  const headers = {
    "user-agent": "sensitive",
    referer: origin + "/?q=sensitive",
    "x-vercel-forwarded-for": "192.0.2.42",
    "x-forwarded-for": "192.0.2.43",
    "x-real-ip": "192.0.2.44",
    cookie: "private=sensitive",
    authorization: "Bearer sensitive",
  };
  for (const release_channel of ["preview", "stable"]) {
    for (const measurement of events) {
      const body = { ...desktop, release_channel, ...measurement };
      assert.equal(await collect(request(body, headers)), 204);
      const { event, ...properties } = measurement;
      const { url, options, data } = sent.at(-1);
      assert.equal(url, "https://us.i.posthog.com/i/v0/e/");
      assert.equal(options.redirect, "error");
      assert.deepEqual(options.headers, { "Content-Type": "application/json" });
      assert.deepEqual(data, {
        api_key: token,
        event,
        properties: {
          ...properties,
          release_channel,
          app_version: "2026.12.1",
          build_number: "429",
          environment: release_channel === "stable" ? "prod" : "preview",
          platform: "desktop",
          distinct_id: "mac:" + id,
          analytics_schema: "openhoot_v1",
          $process_person_profile: false,
          $geoip_disable: true,
        },
      });
    }
  }
  for (const body of [
    page,
    { ...page, page: "assistant" },
    { id, event: "website_download_requested", source: "manual" },
    { id, event: "website_download_requested", source: "automatic" },
    { id, event: "website_download_unavailable", source: "page" },
  ]) {
    assert.equal(await collect(request(body, { origin, ...headers })), 204);
    const { options, data } = sent.at(-1);
    assert.deepEqual(options.headers, { "Content-Type": "application/json" });
    assert.equal(data.properties.distinct_id, "web:" + id);
    assert.equal(data.properties.platform, "website");
    assert.doesNotMatch(options.body, /192\.0\.2|sensitive|https:|token|cookie/);
  }
  await directDownload(new Request(origin + "/download/mac?secret"), true);
  assert.equal(sent.at(-1).data.properties.source, "direct");
  assert.equal(sent.at(-1).data.event, "website_download_requested");
  await directDownload(new Request(origin + "/download/mac"), false);
  assert.equal(sent.at(-1).data.event, "website_download_unavailable");
  assert.notEqual(sent.at(-2).data.properties.distinct_id, sent.at(-1).data.properties.distinct_id);
});

test("the collector forwards each earlier Mac outcome once under its current OpenHoot name", async (t) => {
  const sent = setup(t);
  for (const [previous, current] of [
    ["voice_input_finished", "openhoot_input_finished"],
    ["voice_task_used", "openhoot_task_used"],
    ["voice_task_finished", "openhoot_task_finished"],
  ]) {
    const measurement = events.find(({ event }) => event === current);
    assert.ok(measurement);
    const body = { ...desktop, ...measurement };
    const earlier = { ...body, event: previous };
    const before = sent.length;
    assert.equal(await collect(request(body)), 204);
    assert.equal(sent.length, before + 1);
    assert.equal(await collect(request(earlier)), 204);
    assert.equal(sent.length, before + 2);
    assert.equal(sent[before + 1].data.event, current);
    assert.deepEqual(sent[before + 1].data, sent[before].data);

    assert.equal(await collect(request(earlier, { origin })), 400);
    assert.equal(await collect(request({ ...earlier, release_channel: "dev" })), 400);
    assert.equal(await collect(request({ ...earlier, transcript: "private" })), 400);
    assert.equal(await collect(request({ ...earlier, result: "invalid" })), 400);
    assert.equal(sent.length, before + 2);
  }
});

test("Mac events reject private context and free text before forwarding", async (t) => {
  const sent = setup(t);
  const cases = [
    ["app_launched", { session_id: "local-session" }],
    ["app_launched", { setup: "private workspace" }],
    ["model_import_finished", { path: "/Users/example/Models/speech.bin" }],
    ["model_import_finished", { model_type: "private-model" }],
    ["openhoot_input_finished", { clipboard: "private clipboard" }],
    ["openhoot_input_finished", { audio: "private recording" }],
    ["openhoot_task_used", { request_id: "local-request" }],
    ["openhoot_task_used", { prompt: "private request" }],
    ["openhoot_task_used", { result: "private response" }],
    ["openhoot_task_finished", { task_id: "local-task" }],
    ["openhoot_task_finished", { agent_session_id: "agent-session" }],
    ["openhoot_task_finished", { screenshot: "private image" }],
    ["app_crash_reported", { log: "private diagnostic" }],
  ];
  for (const [event, field] of cases) {
    const measurement = events.find((sample) => sample.event === event);
    assert.ok(measurement);
    const body = { ...desktop, ...measurement, ...field };
    assert.equal(await collect(request(body)), 400, event + " " + Object.keys(field)[0]);
  }
  assert.equal(sent.length, 0);
});

test("extra fields, arbitrary text, mixed platforms and large bodies never leave the collector", async (t) => {
  const sent = setup(t);
  const dictation = { ...desktop, ...events[4] };
  for (const body of [
    {},
    null,
    [],
    "{",
    "a",
    page,
    { ...dictation, id: "someone@example.org" },
    { ...dictation, id: [id] },
    { ...dictation, event: "__proto__" },
    { ...dictation, event: "constructor" },
    { ...dictation, event: "$identify" },
    { ...dictation, transcript: "private" },
    { ...dictation, properties: { $ip: "192.0.2.42" } },
    { ...dictation, app_version: "private" },
    { ...dictation, release_channel: "dev" },
    { ...dictation, recognition_ms: -1 },
    { ...dictation, polish_ms: 3_600_001 },
    { ...dictation, recognition_ms: "123" },
    { ...dictation, result: "/Users/private" },
    { ...dictation, first_delivery: 1 },
    { ...desktop, event: "openhoot_task_finished", result: "failed", failure: "error message" },
    { ...desktop, event: "app_crash_reported", stack: [] },
  ])
    assert.equal(await collect(request(body)), 400);
  for (const body of [
    { ...page, page: "/?token" },
    { ...page, href: origin },
    dictation,
    { id, event: "website_download_requested", source: "direct" },
  ]) {
    assert.equal(await collect(request(body, { origin })), 400);
  }
  assert.equal(await collect(request(page, { origin: "https://other.example" })), 403);
  assert.equal(await collect(request(page, { origin: "null" })), 403);
  assert.equal(await collect(request(page, { "content-type": "text/plain" })), 415);
  assert.equal(await collect(request("x".repeat(1025))), 413);
  assert.equal(await collect(request(page, { "content-length": "1025" })), 413);
  assert.equal(sent.length, 0);
});

test("privacy signals, non-production sites, missing or personal keys and errors fail closed", async (t) => {
  const sent = setup(t, 500);
  for (const headers of [{ dnt: "1" }, { "sec-gpc": "1" }]) {
    assert.equal(await collect(request(page, { origin, ...headers })), 204);
    await directDownload(new Request(origin + "/download/mac", { headers }), true);
  }
  await directDownload(new Request(origin + "/download/mac", { method: "HEAD" }), true);
  await collect(request(page, { origin }, "https://preview.example"));
  process.env.VERCEL_ENV = "preview";
  await collect(request(page, { origin }));
  process.env.VERCEL_ENV = "production";
  process.env.OPENHOOT_POSTHOG_PROJECT_TOKEN = token;
  delete process.env.OPENHOOT_POSTHOG_PROJECT_740206_TOKEN;
  assert.equal(await collect(request(page, { origin })), 503);
  process.env.OPENHOOT_POSTHOG_PROJECT_740206_TOKEN = "phx_never_forward";
  assert.equal(await collect(request(page, { origin })), 503);
  assert.equal(sent.length, 0);
  process.env.OPENHOOT_POSTHOG_PROJECT_740206_TOKEN = token;
  assert.equal(await collect(request(page, { origin })), 502);
  assert.equal(sent.length, 1);
});

test("the collector bounds forwarding for a single address and drops network failures", async (t) => {
  const sent = setup(t);
  t.mock.method(Date, "now", () => 60000);
  const headers = { origin, "x-vercel-forwarded-for": "192.0.2.99" };
  for (let i = 0; i < 120; i++) assert.equal(await collect(request(page, headers)), 204);
  assert.equal(await collect(request(page, headers)), 429);
  assert.equal(sent.length, 120);
  assert.equal(await collect(request(page, { origin })), 204);
  fetch.mock.mockImplementation(() => {
    throw new Error("offline");
  });
  assert.equal(await collect(request(page, { origin })), 502);
});

test("browser sends no credentials, ignores non-production hosts and honors both privacy controls", (t) => {
  const sent = setup(t);
  const before = Object.getOwnPropertyDescriptor(globalThis, "navigator");
  const previousLocation = Object.getOwnPropertyDescriptor(globalThis, "location");
  t.after(() => {
    Object.defineProperty(globalThis, "navigator", before);
    if (previousLocation) Object.defineProperty(globalThis, "location", previousLocation);
    else delete globalThis.location;
  });
  Object.defineProperty(globalThis, "navigator", { value: {}, configurable: true });
  globalThis.location = { origin: "http://localhost:3000" };
  const event = { event: "website_page_viewed", page: "terms" };
  reportWebsite(event);
  location.origin = origin;
  navigator.globalPrivacyControl = true;
  reportWebsite(event);
  navigator.globalPrivacyControl = false;
  navigator.doNotTrack = "1";
  reportWebsite(event);
  assert.equal(sent.length, 0);
  navigator.doNotTrack = "0";
  reportWebsite(event);
  reportWebsite({ event: "website_download_requested", source: "automatic" });
  assert.equal(sent.length, 2);
  assert.equal(sent[0].url, "/api/analytics");
  assert.equal(sent[0].options.credentials, "omit");
  assert.equal(sent[0].options.referrerPolicy, "strict-origin");
  assert.equal(sent[0].data.id, sent[1].data.id);
  assert.deepEqual(sent[0].data, { id: sent[0].data.id, ...event });
});

test("only validated website events produce fixed directory counts, never a PostHog property", async (t) => {
  const sent = setup(t);
  const logs = [];
  t.mock.method(console, "info", (...args) => logs.push(args));
  const landing = { origin, "x-directory-step": "landing" };
  const download = { origin, "x-directory-step": "download" };
  const start = { id, event: "website_download_requested", source: "automatic" };
  assert.equal(await collect(request(page, landing)), 204);
  assert.equal(await collect(request(start, download)), 204);
  await collect(request(page, download));
  await collect(request(start, landing));
  await collect(request({ ...page, page: "privacy" }, landing));
  await collect(request({ ...start, source: "direct" }, download));
  await collect(request({ id, event: "website_download_unavailable", source: "page" }, download));
  await collect(
    request({ ...desktop, event: "app_crash_reported" }, { "x-directory-step": "landing" }),
  );
  await collect(request(page, { ...landing, origin: "https://other.example" }));
  await collect(request(page, { ...landing, "sec-gpc": "1" }));
  await collect(request(start, { ...download, dnt: "1" }));
  await collect(request(page, { ...landing, "x-directory-step": "sensitive" }));
  assert.deepEqual(logs, [["openhoot.directory landing"], ["openhoot.directory download"]]);
  assert.doesNotMatch(JSON.stringify(sent), /directory|landing|sensitive/i);
});

test("a directory visit credits one available download across page loads, with a short expiry", (t) => {
  const sent = setup(t);
  const store = new Map();
  const globals = {
    navigator: {},
    document: { referrer: "" },
    location: { origin, pathname: "/", search: "", hash: "#ref=directory" },
    history: {
      replaceState(_state, _title, url) {
        assert.equal(url, "/");
        location.hash = "";
      },
    },
    sessionStorage: {
      getItem: (key) => store.get(key) ?? null,
      setItem: (key, value) => store.set(key, value),
      removeItem: (key) => store.delete(key),
    },
  };
  for (const [name, value] of Object.entries(globals)) {
    const descriptor = Object.getOwnPropertyDescriptor(globalThis, name);
    Object.defineProperty(globalThis, name, { value, configurable: true });
    t.after(() => {
      if (descriptor) Object.defineProperty(globalThis, name, descriptor);
      else delete globalThis[name];
    });
  }
  let now = 60000;
  t.mock.method(Date, "now", () => now);
  const home = { event: "website_page_viewed", page: "home" };
  const manual = { event: "website_download_requested", source: "manual" };
  const step = (event) => {
    reportWebsite(event);
    return sent.at(-1).options.headers["X-Directory-Step"];
  };
  navigator.doNotTrack = "1";
  reportWebsite(home);
  assert.equal(store.size, 0);
  assert.equal(sent.length, 0);
  navigator.doNotTrack = "0";
  assert.equal(step(home), "landing");
  assert.equal(location.hash, "");
  assert.deepEqual([...store.values()], ["31"]);
  document.referrer = origin + "/";
  assert.equal(step({ event: "website_page_viewed", page: "download" }), undefined);
  assert.equal(step({ event: "website_download_unavailable", source: "page" }), undefined);
  assert.equal(step({ event: "website_download_requested", source: "automatic" }), "download");
  assert.equal(step(manual), undefined);
  assert.equal(store.size, 0);
  location.hash = "#ref=directory";
  assert.equal(step(home), "landing");
  assert.equal(step(manual), "download");
  assert.equal(step(manual), undefined);
  location.hash = "#ref=directory";
  step(home);
  now += 31 * 60000;
  assert.equal(step(manual), undefined);
  location.hash = "#ref=directory";
  step(home);
  document.referrer = "https://other.example/";
  step(home);
  assert.equal(step(manual), undefined);
  location.hash = "#ref=directory-other";
  assert.equal(step(home), undefined);
  location.hash = "#ref=directory";
  sessionStorage.setItem = () => {
    throw new Error("blocked");
  };
  assert.equal(step(home), "landing");
  assert.equal(step(manual), undefined);
  assert.doesNotMatch(JSON.stringify(sent.map((item) => item.data)), /directory|landing|ref=/i);
});
