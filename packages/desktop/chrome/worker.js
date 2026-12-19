/* global chrome */

// The native app grants one foreground watch. A tab ID alone survives navigation,
// so bind every message and hit test to the actual top-level document as well.
let port;
let watch;
let page;
let generation = 0;
let heartbeat;

async function foreground() {
  const window = await chrome.windows.getLastFocused();
  if (!window.focused || window.incognito || window.type !== "normal") return;
  const [tab] = await chrome.tabs.query({ windowId: window.id, active: true });
  if (!tab?.url || tab.incognito || tab.pendingUrl || tab.url.length > 8192) return;
  const url = new URL(tab.url);
  if (!["https:", "http:"].includes(url.protocol) || url.username || url.password) return;
  return {
    tab: tab.id,
    url: tab.url,
    windowId: window.id,
    window: {
      x: window.left,
      y: window.top,
      w: window.width,
      h: window.height,
    },
  };
}

function matches(target, view) {
  return target.tab === view?.tab && target.url === view.url && target.windowId === view.windowId;
}

function send(target, data) {
  return chrome.tabs.sendMessage(target.tab, data, { documentId: target.document });
}

function invalidate(reason) {
  const previous = page;
  page = undefined;
  if (watch && (previous || reason)) {
    port?.postMessage({ type: "clear", watch, ...(reason && { reason }) });
  }
  if (!previous) return;
  // The old document may have already gone away. Its lease expires independently.
  send(previous, { type: "watch", watch: null }).catch(() => {});
}

async function refresh() {
  if (!watch) return;
  const version = ++generation;
  const previous = page;
  try {
    const view = await foreground();
    if (version !== generation) return;
    if (!view) return invalidate("restricted");
    if (page && !matches(page, view)) invalidate();
    if (!page) {
      const [frame] = await chrome.scripting.executeScript({
        target: { tabId: view.tab },
        files: ["content.js"],
        injectImmediately: true,
      });
      if (version !== generation) return;
      if (frame?.frameId !== 0 || !frame.documentId) return invalidate("restricted");
      page = { ...view, document: frame.documentId, sequence: 0 };
    }
    const result = await send(page, { type: "watch", watch });
    if (version === generation && !result?.ok) invalidate("restricted");
  } catch {
    if (version !== generation) return;
    // A reload can keep both the URL and tab ID but lose the content script.
    // Reattach now on a lost lease, never spin on a restricted origin.
    const lost = previous && previous === page;
    invalidate(lost ? undefined : "restricted");
    if (lost) refresh();
  }
}

function observe(value) {
  ++generation;
  clearInterval(heartbeat);
  invalidate();
  watch = value;
  if (watch) {
    refresh();
    heartbeat = setInterval(refresh, 1000);
  }
}

async function publish(target, message) {
  const sequence = ++target.sequence;
  const [view, zoom] = await Promise.all([foreground(), chrome.tabs.getZoom(target.tab)]).catch(
    () => [],
  );
  if (target !== page || sequence !== target.sequence) return;
  if (!matches(target, view) || !Number.isFinite(zoom)) return invalidate("mismatch");
  const { revision, width, height, items } = message;
  Object.assign(target, { revision, zoom, window: view.window });
  port.postMessage({
    type: "page",
    watch,
    revision,
    width,
    height,
    items,
    tab: target.tab,
    document: target.document,
    url: view.url,
    window: view.window,
    zoom,
  });
}

chrome.runtime.onMessage.addListener((message, sender, reply) => {
  if (
    !page ||
    message?.watch !== watch ||
    sender.id !== chrome.runtime.id ||
    sender.frameId !== 0 ||
    sender.documentId !== page.document ||
    sender.tab?.id !== page.tab ||
    sender.tab.incognito ||
    sender.url !== page.url
  )
    return;
  reply({ ok: true });
  if (message.type === "page") publish(page, message);
  if (message.type === "clear") {
    ++page.sequence;
    page.revision = undefined;
    port.postMessage({ type: "clear", watch, reason: "inactive" });
  }
});

async function locate(channel, message) {
  const target = page;
  const { revision, request, id } = message;
  const current = () => target === page && message.watch === watch && target?.revision === revision;
  let ok = false;
  if (
    target &&
    revision &&
    current() &&
    target.tab === message.tab &&
    target.document === message.document
  ) {
    const [view, zoom] = await Promise.all([foreground(), chrome.tabs.getZoom(target.tab)]).catch(
      () => [],
    );
    if (
      current() &&
      matches(target, view) &&
      zoom === target.zoom &&
      Object.keys(view.window).every((key) => view.window[key] === target.window[key])
    ) {
      const result = await send(target, { type: "locate", watch, revision, id }).catch(() => null);
      ok = current() && result?.ok === true;
    }
  }
  if (channel === port && message.watch === watch) {
    port.postMessage({ type: "located", watch, revision, request, ok });
  }
}

// Never keep launching a missing host in the background. A browser activation
// or explicit click wakes a dormant service worker.
let retry;
let nextAttempt = 0;
function connect(attempt = 0) {
  if (port || Date.now() < nextAttempt) return;
  clearTimeout(retry);
  nextAttempt = Date.now() + 1000;
  const channel = chrome.runtime.connectNative("ai.openhoot.skydive");
  port = channel;
  channel.onMessage.addListener((message) => {
    if (port !== channel) return;
    attempt = 0;
    if (message.type === "watch") observe(message.watch);
    if (message.type === "locate") locate(channel, message);
  });
  channel.onDisconnect.addListener(() => {
    void chrome.runtime.lastError;
    if (port !== channel) return;
    port = undefined;
    observe(null);
    const delay = [1500, 5000, 15000][attempt];
    if (delay) retry = setTimeout(() => connect(attempt + 1), delay);
  });
}

function changed() {
  connect();
  invalidate();
  refresh();
}

chrome.action.onClicked.addListener(() => {
  nextAttempt = 0;
  changed();
});
chrome.runtime.onStartup.addListener(() => connect());
chrome.runtime.onInstalled.addListener(() => connect());
chrome.windows.onFocusChanged.addListener(changed);
chrome.tabs.onActivated.addListener(changed);
chrome.tabs.onUpdated.addListener((id, update, tab) => {
  if (!tab.active || (page && page.tab !== id)) return;
  if (update.url || update.status === "loading") changed();
  else if (update.status === "complete") refresh();
});
chrome.tabs.onRemoved.addListener((id) => {
  if (page?.tab === id) changed();
});
