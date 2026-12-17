// Test-only Chrome device. The debugging pipe belongs to this child and exposes
// no listener, personal browser profile, host key events or general CDP commands.
import { spawn } from "node:child_process";
import { once } from "node:events";
import { mkdir, mkdtemp, rm } from "node:fs/promises";
import { dirname, join, resolve } from "node:path";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";
import { setTimeout as delay } from "node:timers/promises";

const output = resolve(dirname(fileURLToPath(import.meta.url)), "../../output");
await mkdir(output, { recursive: true });
const profile = await mkdtemp(join(output, "voice-chrome-"));
const browser = spawn(
  "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
  [
    "--user-data-dir=" + profile,
    "--headless=new",
    "--remote-debugging-pipe",
    "--no-first-run",
    "--no-default-browser-check",
    "--disable-extensions",
    "--disable-sync",
    "--use-mock-keychain",
    "--disable-background-networking",
    "--disable-notifications",
    "--window-size=1280,924",
    "about:blank",
  ],
  {
    env: { HOME: profile, TMPDIR: profile, PATH: "/usr/bin:/bin" },
    stdio: ["ignore", "ignore", "ignore", "pipe", "pipe"],
  },
);
const exit = once(browser, "exit");
const pending = new Map();
let requestID = 0;
let session;
let page;
let host;
let serial = 0;
let last;
let text = "";
const fail = (cause) => { throw new Error(cause); };
function request(method, params = {}, sessionId = session) {
  return new Promise((resolve, reject) => {
    const id = ++requestID;
    const timeout = setTimeout(() => {
      pending.delete(id);
      reject(new Error("browser_timeout"));
    }, 12000);
    pending.set(id, (response) => {
      clearTimeout(timeout);
      if (response.error) reject(new Error("browser_command"));
      else resolve(response.result);
    });
    browser.stdio[3].write(JSON.stringify({ id, method, params, sessionId }) + "\0");
  });
}
browser.stdio[4].setEncoding("utf8");
browser.stdio[4].on("data", (chunk) => {
  text += chunk;
  for (let end = text.indexOf("\0"); end >= 0; end = text.indexOf("\0")) {
    const event = JSON.parse(text.slice(0, end));
    text = text.slice(end + 1);
    if (event.id) {
      pending.get(event.id)?.(event);
      pending.delete(event.id);
    } else if (event.sessionId === session && event.method === "Page.screencastFrame") {
      const { data, metadata, sessionId } = event.params;
      last = { data, serial: ++serial, display: metadata.timestamp * 1000, received: Date.now() };
      request("Page.screencastFrameAck", { sessionId }).catch(() => {});
    } else if (event.sessionId === session && event.method === "Page.frameNavigated" && !event.params.frame.parentId) {
      page = event.params.frame.url;
      last = undefined;
    }
  }
});
const publicSites = new Set(["2048game.com", "play2048.co", "2048.org", "2048.io"]);
const normalize = (name) => name.replace(/^www\./, "");
const keys = { L: ["ArrowLeft", 37], U: ["ArrowUp", 38], R: ["ArrowRight", 39], D: ["ArrowDown", 40] };
const fixture = "data:text/html," + encodeURIComponent(
  "<body style='margin:0;background:#eee'><main style='height:300px;width:300px;background:#951'></main>" +
  "<button style='position:absolute;left:360px;top:10px;width:200px;height:90px' " +
  "onclick='document.body.style.background=\"#063\"'>Next view</button>" +
  "<button style='position:absolute;left:360px;top:130px;width:200px;height:90px'>Delete item</button>" +
  "<script>addEventListener('keydown', e => { if(e.key==='ArrowLeft') document.querySelector('main').style.background='#159'; })</script>",
);
// A random strip changes only after the correct arrow. The offline peer must
// decode every JPEG to find it. The last strip marks completion.
const signals = "data:text/html," + encodeURIComponent(`
  <body style="margin:0;background:#111;overflow:hidden">
  <div style="width:20vw;height:100vh;background:white"></div>
  <script>
    const marker = document.querySelector("div");
    const arrows = ["ArrowLeft","ArrowRight","ArrowUp","ArrowDown"];
    let column = Math.floor(Math.random() * 4);
    let count = 0;
    marker.style.transform = "translateX(" + column * 100 + "%)";
    marker.offsetWidth;
    marker.style.transition = "transform 80ms linear";
    addEventListener("keydown", e => {
      if (e.key !== arrows[column] || e.repeat || count >= 12) {
        marker.remove();
        return;
      }
      count++;
      column = count === 12 ? 4 : (column + 1 + Math.floor(Math.random() * 3)) % 4;
      marker.style.transform = "translateX(" + column * 100 + "%)";
    });
  </script>
`);
const pages = new Map([["fixture", fixture], ["signals", signals]]);
function allowed() {
  if (!host) return page === "about:blank";
  if (pages.has(host)) return page === pages.get(host);
  const url = new URL(page);
  return url.protocol === "https:" && normalize(url.hostname) === host && !url.username && !url.password && !url.port;
}
async function still() {
  if (!allowed()) fail("wrong_document");
  const source = page;
  const shot = await request("Page.captureScreenshot", { format: "png", fromSurface: true });
  if (source !== page || !allowed()) fail("document_changed");
  return { data: shot.data, serial: ++serial, display: Date.now(), received: Date.now() };
}
async function start() {
  const { targetInfos } = await request("Target.getTargets");
  const tab = targetInfos.find((t) => t.type === "page" && t.url === "about:blank");
  if (!tab) fail("missing_blank_window");
  session = (await request("Target.attachToTarget", { targetId: tab.targetId, flatten: true })).sessionId;
  await request("Page.enable");
  await request("Emulation.setDeviceMetricsOverride", {
    width: 1280, height: 924, deviceScaleFactor: 1, mobile: false,
  });
  page = (await request("Page.getFrameTree")).frameTree.frame.url;
  if (!allowed()) fail("missing_blank_window");
  await request("Page.startScreencast", { format: "png", maxWidth: 1280, maxHeight: 924, everyNthFrame: 1 });
}
async function visit(name) {
  if (page !== "about:blank" || host) fail("not_blank");
  if (!pages.has(name) && !publicSites.has(normalize(name))) fail("outside_test_scope");
  host = normalize(name);
  const navigation = await request("Page.navigate", {
    url: pages.get(host) ?? "https://" + name + "/",
  });
  if (navigation.errorText) fail("navigation_failed");
  for (let i = 0; i < 90; ++i) {
    if (allowed() && last?.data && last.data.length > 5000) break;
    await delay(60);
  }
  if (!allowed()) fail("wrong_document");
  return still();
}
async function press(direction, expected) {
  if (!host || !allowed() || !Object.hasOwn(keys, direction) || direction.length !== 1) fail("unsafe_key");
  if (last && last.serial > expected) return { obsolete: true, ...last };
  const [key, windowsVirtualKeyCode] = keys[direction];
  const params = { key, code: key, windowsVirtualKeyCode, autoRepeat: false, modifiers: 0 };
  const posted = Date.now();
  await request("Input.dispatchKeyEvent", { ...params, type: "rawKeyDown" });
  await request("Input.dispatchKeyEvent", { ...params, type: "keyUp" });
  return { posted };
}
async function run(command) {
  switch (command.op) {
    case "start": await start(); return { ready: true };
    case "visit": return visit(command.host);
    case "capture": return still();
    case "press": return press(command.key, command.expected);
    case "fixtureTarget":
    case "fixtureClick": {
      // No mouse input is exposed to live web pages. Check the hit node twice.
      if (host !== "fixture" || !allowed()) fail("wrong_document");
      const { x, y } = command;
      const { backendNodeId } = await request("DOM.getNodeForLocation", { x, y });
      const { nodes } = await request("Accessibility.getPartialAXTree", { backendNodeId });
      const hit = nodes.find((n) => n.role?.value === "button")?.name?.value;
      if (!hit || !allowed()) fail("not_button");
      if (command.op === "fixtureTarget") return { label: hit };
      if (hit !== "Next view") fail("unexpected_click");
      const click = { x, y, button: "left", clickCount: 1 };
      await request("Input.dispatchMouseEvent", { ...click, type: "mousePressed" });
      await request("Input.dispatchMouseEvent", { ...click, type: "mouseReleased" });
      return still();
    }
    case "frame": {
      if (!allowed()) fail("wrong_document");
      return last && last.serial > command.after ? last : { serial };
    }
    case "verify": {
      if (!publicSites.has(host) || !allowed()) fail("wrong_document");
      const { nodes } = await request("Accessibility.getFullAXTree");
      // A separate, read-only verification channel. Never pass these numbers to inference.
      const labels = nodes.filter((n) => n.role?.value === "StaticText")
        .map((n) => String(n.name?.value ?? "").trim());
      return {
        over: labels.some((s) => /game over/i.test(s)),
        scores: labels.filter((s) => /^\d{1,8}$/.test(s)).slice(0, 8).map(Number),
        frames: serial,
      };
    }
    default: return fail("unknown_operation");
  }
}
function reply(value) {
  process.stdout.write(JSON.stringify(value) + "\n");
}
try {
  for await (const line of createInterface({ input: process.stdin })) {
    try {
      const command = JSON.parse(line);
      if (command.op === "close") break;
      reply(await run(command));
    } catch (e) {
      reply({ error: /^[a-z_]+$/.test(e.message) ? e.message : "browser_failure" });
    }
  }
} finally {
  if (browser.exitCode === null) {
    const timer = setTimeout(() => browser.kill("SIGTERM"), 2500);
    browser.stdio[3].end();
    await exit;
    clearTimeout(timer);
  }
  await rm(profile, { recursive: true, force: true });
}
