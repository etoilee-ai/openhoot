import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { createContext, runInContext } from "node:vm";

const script = readFileSync(
  new URL("../../packages/desktop/chrome/content.js", import.meta.url),
  "utf8",
);
const watch = "observation";
const observe = { type: "watch", watch };

// Simulate the extension's private world, without opening a browser or a network port.
function fixture() {
  const reports = [];
  const timers = new Map();
  const nodes = [];
  const window = new EventTarget();
  let input;
  const listen = window.addEventListener.bind(window);
  window.addEventListener = (name, listener, options) => {
    if (name === "input") input = listener;
    listen(name, listener, options);
  };
  const document = new EventTarget();
  const location = { href: "http://example.test/private-route", protocol: "http:" };
  window.visualViewport = Object.assign(new EventTarget(), {
    width: 600,
    height: 400,
    offsetLeft: 0,
    offsetTop: 0,
  });
  document.visibilityState = "visible";
  document.hasFocus = () => true;
  document.elementFromPoint = (x, y) =>
    nodes.findLast(
      ({ rect, isConnected }) =>
        isConnected && x >= rect.left && x < rect.right && y >= rect.top && y < rect.bottom,
    );
  document.createTreeWalker = (root, kind) => {
    const entries = kind === 1 ? nodes.slice() : (root.parts ?? []);
    return { nextNode: () => entries.shift() };
  };
  function add(localName, left, attrs = {}) {
    const node = {
      localName,
      attrs,
      isConnected: true,
      get type() {
        return attrs.type;
      },
      get value() {
        return assert.fail("Values are private");
      },
      getAttribute: (name) => attrs[name] ?? null,
      hasAttribute: (name) => Object.hasOwn(attrs, name),
      getRootNode: () => document,
      closest(selector) {
        if (attrs.type && selector.includes(`[type="${attrs.type}"]`)) return node;
        if (attrs.hidden && selector.includes("[hidden]")) return node;
        if (attrs.disabled && selector.includes(":disabled")) return node;
        if (selector.startsWith("input,textarea") && ["input", "textarea"].includes(localName))
          return node;
      },
      rect: { top: 10, bottom: 40, left, right: left + 50 },
      getBoundingClientRect() {
        return node.rect;
      },
      checkVisibility: () => true,
    };
    nodes.push(node);
    return node;
  }
  let onMessage, mutate;
  const runtime = {
    id: "extension",
    onMessage: {
      addListener(fn) {
        assert.equal(onMessage, undefined);
        onMessage = fn;
      },
    },
    sendMessage: async (message) => {
      reports.push(structuredClone(message));
    },
  };
  const context = createContext({
    performance: { now: () => 100 },
    window,
    top: window,
    document,
    location,
    crypto,
    AbortController,
    chrome: { runtime },
    NodeFilter: { SHOW_ELEMENT: 1, SHOW_TEXT: 4 },
    setTimeout(fn, delay) {
      timers.set(delay, fn);
      return delay;
    },
    clearTimeout(delay) {
      timers.delete(delay);
    },
    MutationObserver: class {
      constructor(callback) {
        mutate = callback;
      }
      disconnect() {}
      observe() {}
    },
  });
  runInContext(script, context);
  runInContext(script, context);
  function send(message) {
    let ok;
    onMessage(message, { id: runtime.id }, (response) => {
      ok = response.ok;
    });
    return ok;
  }
  return {
    send,
    reports,
    document,
    location,
    add,
    mutate,
    timers,
    edit: (event) => input(event),
    view: window.visualViewport,
    locate: (revision, id = 1) => send({ type: "locate", watch, revision, id }),
  };
}

test("observes only during a live lease and invalidates on navigation, blur and replacement", () => {
  const { add, send, reports, locate, timers, mutate, document, location } = fixture();
  const button = add("button", 10, { "aria-label": "Open" });
  mutate();
  assert.equal(timers.size, 0);
  assert.ok(send(observe));
  const { revision } = reports[0];
  assert.match(revision, /^[a-f0-9]{16}$/);
  assert.ok(locate(revision));
  send(observe);
  assert.equal(reports[1].revision, revision);
  assert.equal(JSON.stringify(reports).includes("private-route"), false);
  button.isConnected = false;
  add("button", 10, { "aria-label": "Open" });
  assert.equal(locate(revision), false);
  mutate();
  timers.get(0)();
  const replacement = reports.at(-1);
  const replacementID = replacement.items[0].id;
  assert.notEqual(replacementID, 1);
  assert.equal(locate(revision), false);
  assert.ok(locate(replacement.revision, replacementID));
  location.href += "#next";
  assert.equal(locate(replacement.revision, replacementID), false);
  document.hasFocus = () => false;
  send(observe);
  assert.deepEqual(reports.at(-1), { type: "clear", watch });
  document.hasFocus = () => true;
  send(observe);
  const final = reports.at(-1).revision;
  assert.notEqual(final, revision);
  assert.ok(locate(final));
  timers.get(3000)();
  assert.equal(locate(final), false);
  mutate();
  assert.equal(timers.size, 0);
});

test("keeps only unchanged targets live through unrelated edits, reordering and overlays", () => {
  const { add, send, reports, locate, document } = fixture();
  const link = add("a", 20, { href: "/private-target", "aria-label": "Account" });
  const other = add("button", 90, { "aria-label": "Sort" });
  send(observe);
  const { revision, items } = reports[0];
  assert.ok(locate(revision, items[0].id));
  document.activeElement = other;
  other.attrs["aria-label"] = "Sorted";
  send(observe);
  const update = reports.at(-1);
  assert.equal(update.items[1].id, items[0].id);
  assert.ok(locate(revision, items[0].id));
  assert.equal(locate(revision, items[1].id), false);
  assert.ok(locate(revision, update.items[0].id));
  link.attrs.href = "/new-target";
  assert.equal(locate(revision, items[0].id), false);
  send(observe);
  const renewed = reports.at(-1).items[1].id;
  assert.notEqual(renewed, items[0].id);
  assert.equal(JSON.stringify(reports).includes("-target"), false);
  const cover = add("div", 20);
  send(observe);
  assert.equal(locate(revision, renewed), false);
  cover.isConnected = false;
  send(observe);
  assert.equal(locate(revision, renewed), false);
  assert.ok(locate(revision, reports.at(-1).items[1].id));
});

test("rechecks nested icon hits, viewport, geometry, state and obstructions at dispatch", () => {
  const { add, send, reports, locate, view } = fixture();
  const button = add("button", 0, { "aria-label": "Save" });
  const icon = add("span", 0);
  icon.parentElement = button;
  view.offsetLeft = 10;
  send(observe);
  const { revision, items } = reports[0];
  assert.equal(items[0].x, 0);
  assert.equal(items[0].w, 40);
  assert.ok(locate(revision));
  view.width--;
  assert.equal(locate(revision), false);
  view.width++;
  button.rect.right++;
  assert.equal(locate(revision), false);
  button.rect.right--;
  button.attrs.disabled = true;
  assert.equal(locate(revision), false);
  button.attrs.disabled = false;
  assert.ok(locate(revision));
  add("div", 0);
  assert.equal(locate(revision), false);
  send(observe);
  assert.deepEqual(reports.at(-1).items, []);
});

test("a trusted edit after a hit wakes one page report without exposing the text", () => {
  const { add, document, reports, locate, edit, timers, send } = fixture();
  document.activeElement = add("input", 50, { type: "text" });
  send(observe);
  edit({ isTrusted: true });
  assert.equal(timers.has(0), false);
  assert.ok(locate(reports[0].revision));
  edit({ isTrusted: false });
  assert.equal(timers.has(0), false);
  edit({ isTrusted: true, data: "Private" });
  timers.get(0)();
  assert.equal(reports.length, 2);
  assert.deepEqual(reports[1], reports[0]);
  edit({ isTrusted: true });
  assert.equal(timers.has(60), false);
});

test("omits private fields, hidden text and editor contents, and reserves surfaces for vision", () => {
  const { add, send, reports, locate, document } = fixture();
  const password = add("input", 0, { type: "password", placeholder: "Secret" });
  add("input", 50, { type: "file", placeholder: "Secret" });
  add("input", 100, { type: "hidden", placeholder: "Secret" });
  const editor = add("textarea", 150);
  editor.parts = [{ parentElement: editor, data: "Secret" }];
  document.activeElement = editor;
  const canvas = add("canvas", 200);
  canvas.parts = [{ parentElement: canvas, data: "Secret" }];
  const button = add("button", 250);
  const hidden = add("span", 350, { hidden: true });
  button.parts = [
    { parentElement: button, data: "Apply" },
    { parentElement: hidden, data: "Secret" },
  ];
  add("input", 300, { type: "checkbox", disabled: true }).checked = true;
  send(observe);
  const { items, revision } = reports[0];
  assert.equal(JSON.stringify(items).includes("Secret"), false);
  assert.deepEqual(
    items.map((item) => item.role),
    ["textfield", "canvas", "button", "checkbox"],
  );
  assert.equal(items[0].focused, true);
  assert.equal(items[1].x, canvas.rect.left);
  assert.equal(locate(revision, 2), false);
  assert.equal(items[2].label, "Apply");
  assert.equal(items[3].checked, true);
  assert.equal(locate(revision, 4), false);
  document.activeElement = password;
  assert.equal(locate(revision, 3), false);
  send(observe);
  assert.deepEqual(reports.at(-1), { type: "clear", watch });
});

test("coalesces visible changes and stops forwarding page mutations immediately on release", () => {
  const { add, send, reports, timers, mutate, locate } = fixture();
  const button = add("button", 120, { "aria-label": "Next" });
  send(observe);
  const { revision } = reports[0];
  mutate();
  timers.get(0)();
  assert.equal(reports.length, 1);
  button.attrs["aria-label"] = "A".repeat(200);
  mutate();
  mutate();
  assert.equal(locate(revision), false);
  timers.get(60)();
  assert.equal(reports.length, 2);
  assert.equal(reports[1].items[0].label.length, 72);
  assert.notEqual(reports[1].items[0].id, reports[0].items[0].id);
  assert.ok(locate(reports[1].revision, reports[1].items[0].id));
  assert.ok(send({ type: "watch", watch: null }));
  mutate();
  assert.equal(locate(reports[1].revision, reports[1].items[0].id), false);
  assert.equal(timers.size, 0);
});
