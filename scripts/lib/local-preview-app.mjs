import { execFileSync } from "node:child_process";
import {
  existsSync,
  mkdirSync,
  readFileSync,
  realpathSync,
  renameSync,
  rmSync,
  rmdirSync,
  writeFileSync,
} from "node:fs";
import { basename, dirname, join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";

export function atomic(path, value) {
  const next = path + "." + crypto.randomUUID();
  writeFileSync(next, typeof value === "string" ? value : JSON.stringify(value, null, 2) + "\n", {
    mode: 0o600,
    flag: "wx",
  });
  renameSync(next, path);
}

export const readJSON = (path) => JSON.parse(readFileSync(path, "utf8"));

export function verify(app) {
  if (realpathSync(app) !== app) throw new Error("Expected a real Preview path");
  const id = execFileSync(
    "/usr/bin/plutil",
    ["-extract", "CFBundleIdentifier", "raw", "-o", "-", join(app, "Contents/Info.plist")],
    { encoding: "utf8" },
  ).trim();
  const info = readJSON(join(app, "Contents/Resources/build-info.json"));
  if (
    id !== "ai.adastralab.openhoot.preview" ||
    info.buildEnvironment !== "preview" ||
    info.releaseChannel != null ||
    !/^[1-9]\d*$/.test(info.buildNumber)
  )
    throw new Error("Expected a locally built OpenHoot Preview");
  execFileSync("/usr/bin/codesign", ["--verify", "--deep", "--strict", app]);
  return info;
}

function processes(app) {
  const rows = execFileSync("/bin/ps", ["-ww", "-axo", "pid=,comm="], { encoding: "utf8" }).split(
    "\n",
  );
  const pid = (name) =>
    rows.flatMap((row) => {
      const match = row.match(/^\s*(\d+)\s+(.+)$/);
      return match?.[2] === join(app, "Contents/MacOS", name) ? [match[1]] : [];
    });
  return { main: pid("OpenHoot"), helpers: [...pid("OpenHootCore"), ...pid("OpenHootPolish")] };
}

const ready = (runtime) =>
  existsSync(join(runtime, "ready")) ? readFileSync(join(runtime, "ready"), "utf8") : "";

// Only the client can decide it is safe to exit. Never send signals to an app or helper.
async function waitForExit(app, runtime) {
  const request = join(runtime, "restart");
  try {
    for (let n = 0; n < 1800; n++) {
      const { main, helpers } = processes(app);
      if (!main.length && !helpers.length) return;
      if (main.length > 1) throw new Error("Multiple copies of the managed Preview are running");
      if (main.length && main[0] === ready(runtime) && n % 5 === 0) atomic(request, main[0]);
      if (n === 0 && main.length && main[0] !== ready(runtime))
        console.log("Waiting for the unmanaged Preview to quit.");
      await sleep(1000);
    }
    throw new Error("Preview is still busy. Rebuild when idle.");
  } finally {
    rmSync(request, { force: true });
  }
}

export async function launch(app, runtime, managed = true) {
  if (processes(app).main.length) throw new Error("Preview is already open");
  rmSync(join(runtime, "ready"), { force: true });
  rmSync(join(runtime, "restart"), { force: true });
  execFileSync("/usr/bin/open", ["-n", "-g", "--env", "OPENHOOT_LOCAL_PREVIEW=" + runtime, app]);
  for (let n = 0; n < 120; n++) {
    await sleep(500);
    const { main, helpers } = processes(app);
    if (main.length === 1 && helpers.length && (!managed || main[0] === ready(runtime))) return;
    if (n > 10 && !main.length) break;
  }
  throw new Error("Preview did not confirm its helper connection");
}

// Keep the previous bundle available until the next client reports a working connection.
export async function replace({ app, candidate, runtime, home, live, managed = true }) {
  const backup = join(home, "backups", crypto.randomUUID());
  mkdirSync(backup, { recursive: true });
  const prior = join(backup, "OpenHoot.app");
  verify(candidate);
  if (existsSync(app)) {
    const current = verify(app);
    if (current.buildId !== live.id) throw new Error("Preview was changed by a different launcher");
    await waitForExit(app, runtime);
    renameSync(app, prior);
  }
  try {
    renameSync(candidate, app);
    await launch(app, runtime, managed);
  } catch (error) {
    const { main, helpers } = processes(app);
    if (main.length || helpers.length)
      throw new Error(error.message + ". Quit the unresponsive copy before restoring " + prior, {
        cause: error,
      });
    if (existsSync(app)) renameSync(app, candidate);
    if (existsSync(prior)) {
      renameSync(prior, app);
      await launch(app, runtime, live.managed);
    }
    throw error;
  }
  return existsSync(prior) ? { ...live, path: prior } : null;
}

// Only retire a displaced, manager-built rollback target. Never scan or remove adopted apps.
export function pruneBackup(home, obsolete, { live, previous }) {
  if (
    !obsolete?.managed ||
    !obsolete.id ||
    !previous ||
    obsolete.id === live.id ||
    obsolete.id === previous.id ||
    obsolete.path === previous.path
  )
    return;
  const folder = dirname(obsolete.path);
  if (
    dirname(folder) !== join(home, "backups") ||
    !/^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/.test(basename(folder)) ||
    obsolete.path !== join(folder, "OpenHoot.app") ||
    !existsSync(obsolete.path)
  )
    return;
  if (verify(obsolete.path).buildId !== obsolete.id) return;
  const { main, helpers } = processes(obsolete.path);
  if (main.length || helpers.length) return;
  rmSync(obsolete.path, { recursive: true });
  rmdirSync(folder);
}
