import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { setImmediate as flush } from "node:timers/promises";
import { runInNewContext } from "node:vm";

const worker = readFileSync(
  new URL("../../packages/desktop/chrome/worker.js", import.meta.url),
  "utf8",
);
const watch = "6ffa34fa-9229-4b82-9058-e0c700ec2786";
const revision = "34f0d1379111ebc5";

function event() {
  const handlers = [];
  return {
    addListener: (fn) => handlers.push(fn),
    emit: (...args) => handlers.forEach((fn) => fn(...args)),
  };
}

function start() {
  const reports = [];
  const calls = [];
  const window = {
    id: 3,
    type: "normal",
    focused: true,
    left: -52,
    top: 18,
    width: 800,
    height: 700,
  };
  const tab = { id: 7, active: true, windowId: 3, url: "https://example.org/" };
  const sender = { frameId: 0, documentId: "document-1", id: "extension", tab, url: tab.url };
  const port = {
    onMessage: event(),
    onDisconnect: event(),
    postMessage: (data) => reports.push(structuredClone(data)),
  };
  const chrome = {
    runtime: {
      id: sender.id,
      onStartup: event(),
      onInstalled: event(),
      onMessage: event(),
      connectNative: () => port,
    },
    action: { onClicked: event() },
    windows: { onFocusChanged: event(), getLastFocused: async () => window },
    tabs: {
      onActivated: event(),
      onUpdated: event(),
      onRemoved: event(),
      query: async () => [tab],
      getZoom: async () => 1.25,
      sendMessage: async (id, msg, options) => {
        calls.push(structuredClone({ id, ...msg, ...options }));
        return { ok: true };
      },
    },
    scripting: {
      executeScript: async ({ target }) => {
        calls.push({ type: "inject", tab: target.tabId });
        return [{ frameId: 0, documentId: sender.documentId }];
      },
    },
  };
  let beat;
  runInNewContext(worker, {
    chrome,
    URL,
    clearTimeout,
    setTimeout: () => {},
    setInterval: (fn) => {
      beat = fn;
    },
    clearInterval: () => {
      beat = undefined;
    },
  });
  chrome.runtime.onStartup.emit();
  const observe = async () => {
    port.onMessage.emit({ type: "watch", watch });
    await flush();
  };
  const page = (override = {}) =>
    chrome.runtime.onMessage.emit(
      { type: "page", watch, revision, width: 640, height: 464, items: [] },
      { ...sender, ...override },
      () => {},
    );
  const locate = () =>
    port.onMessage.emit({
      type: "locate",
      watch,
      revision,
      tab: 7,
      document: "document-1",
      id: 13,
      request: "receipt",
    });
  return {
    observe,
    chrome,
    calls,
    port,
    beat: () => beat?.(),
    page,
    reports,
    window,
    tab,
    sender,
    locate,
  };
}

test("the native watch leases just the active top document and stops on disconnect", async () => {
  const { observe, chrome, calls, beat, page, reports, port } = start();
  chrome.tabs.onActivated.emit();
  await flush();
  assert.deepEqual(calls, []);
  await observe();
  await beat();
  assert.equal(calls.filter((c) => c.type === "inject").length, 1);
  assert.deepEqual(calls.at(-1), { id: 7, type: "watch", watch, documentId: "document-1" });
  page({ documentId: "previous" });
  page({ frameId: 1 });
  page({ tab: { id: 8 } });
  page({ url: "https://other.example/" });
  await flush();
  assert.deepEqual(reports, []);
  page();
  await flush();
  assert.deepEqual(reports[0], {
    type: "page",
    watch,
    revision,
    width: 640,
    height: 464,
    items: [],
    tab: 7,
    document: "document-1",
    url: "https://example.org/",
    zoom: 1.25,
    window: { x: -52, y: 18, w: 800, h: 700 },
  });
  port.onDisconnect.emit();
  await beat();
  page();
  await flush();
  assert.equal(calls.at(-1).watch, null);
  assert.equal(reports.length, 1);
});

test("inactive, private, restricted and credentialed pages receive no injection", async () => {
  const { observe, window, tab, calls, beat, reports } = start();
  window.focused = false;
  await observe();
  window.focused = true;
  tab.incognito = true;
  await beat();
  tab.incognito = false;
  for (const url of ["chrome://settings/", "file:///example", "https://user:pass@example.org/"]) {
    tab.url = url;
    await beat();
  }
  assert.deepEqual(calls, []);
  assert.deepEqual(reports.at(-1), { type: "clear", watch, reason: "restricted" });
});

test("denied site access reports no URL or raw browser error", async () => {
  const { observe, chrome, reports } = start();
  chrome.scripting.executeScript = async () => {
    throw new Error("Cannot access https://example.org/private");
  };
  await observe();
  assert.deepEqual(reports, [{ type: "clear", watch, reason: "restricted" }]);
});

test("hit tests are bound to one document, viewport, zoom and revision", async () => {
  const { observe, window, chrome, page, locate, reports, calls } = start();
  await observe();
  page();
  await flush();
  locate();
  await flush();
  assert.deepEqual(reports.at(-1), {
    type: "located",
    watch,
    revision,
    request: "receipt",
    ok: true,
  });
  assert.equal(calls.at(-1).documentId, "document-1");
  window.left++;
  locate();
  await flush();
  assert.equal(reports.at(-1).ok, false);
  window.left--;
  chrome.tabs.getZoom = async () => 1;
  locate();
  await flush();
  assert.equal(reports.at(-1).ok, false);
  assert.equal(calls.filter((c) => c.type === "locate").length, 1);
});

test("a navigation invalidates a pending page update and a late hit-test reply", async () => {
  const { observe, chrome, tab, sender, page, locate, reports } = start();
  await observe();
  page();
  await flush();
  const result = Promise.withResolvers();
  const send = chrome.tabs.sendMessage;
  chrome.tabs.sendMessage = (id, msg, options) =>
    msg.type === "locate" ? result.promise : send(id, msg, options);
  locate();
  await flush();
  page();
  sender.documentId = "document-2";
  chrome.tabs.onUpdated.emit(7, { status: "loading" }, tab);
  result.resolve({ ok: true });
  await flush();
  assert.deepEqual(reports.slice(1), [
    { type: "clear", watch },
    { type: "located", watch, revision, request: "receipt", ok: false },
  ]);
  page();
  await flush();
  assert.equal(reports.at(-1).document, "document-2");
});

test("same-URL reload renews a lost document without waiting for the next heartbeat", async () => {
  const { observe, chrome, tab, sender, page, reports, calls } = start();
  await observe();
  const send = chrome.tabs.sendMessage;
  sender.documentId = "document-2";
  chrome.tabs.sendMessage = (id, msg, options) =>
    options.documentId === sender.documentId
      ? send(id, msg, options)
      : Promise.reject(new Error("Document unloaded"));
  chrome.tabs.onUpdated.emit(7, { status: "complete" }, tab);
  await flush();
  page();
  await flush();
  assert.equal(calls.at(-1).documentId, "document-2");
  assert.equal(reports.at(-1).document, "document-2");
});
