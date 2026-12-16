// Keep LaunchServices in charge of macOS permissions. Each launch gets a private Unix
// socket, so even a killed launcher disconnects only the app it started.
import { spawn } from "node:child_process";
import { once } from "node:events";
import { existsSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { createServer } from "node:net";

const args = process.argv.slice(2);
const clients = new Set();
let building;
let stopping = false;

function stop(signal) {
  if (stopping) return;
  stopping = true;
  if (signal === "SIGINT" && process.stdout.isTTY) console.log("\n[dev] Stopping…");
  building?.stdio[3].end();
  // The app owns shutdown of its helper and tasks. Half-close so we can still
  // print the final log records.
  for (const client of clients) client.end();
}

for (const signal of ["SIGINT", "SIGHUP", "SIGTERM"]) process.on(signal, stop);
process.stdout.on("error", stop);
// pnpm can be killed without forwarding a signal to its child. The package scripts
// exec this runner directly so the kernel changes its parent in that case.
const parent = process.ppid;
if (parent === 1) stop();
setInterval(() => {
  if (process.ppid !== parent) stop();
}, 300).unref();

async function launch() {
  let relaunch = false;
  let outcome;
  const server = createServer((client) => {
    clients.add(client);
    client.on("close", () => clients.delete(client));
    client.on("error", (error) => {
      if (!stopping) console.error("[dev] Console disconnected:", error.message);
    });
    let pending = "";
    client.setEncoding("utf8");
    client.on("data", (chunk) => {
      const lines = (pending + chunk).split("\n");
      pending = lines.pop();
      for (const line of lines) {
        if (line === "relaunch") {
          relaunch = true;
          continue;
        }
        console.log(line);
      }
    });
    if (stopping) client.end();
  });

  // Keep the path below Darwin's sockaddr_un limit even in a deeply nested checkout.
  const directory = mkdtempSync("/tmp/openhoot-dev-");
  const path = directory + "/console";
  try {
    server.listen(path);
    await once(server, "listening");
    if (stopping) return false;
    console.log("[dev] OpenHoot Dev · Press Ctrl+C to quit");
    const open = spawn("open", ["-n", "-W", "--env", `OPENHOOT_DEV_CONSOLE=${path}`, ...args], {
      stdio: "inherit",
    });
    const [code, signal] = await once(open, "exit");
    if (code !== 0 && !stopping) {
      console.error(`[dev] LaunchServices exited with ${signal ?? code}.`);
      process.exitCode = code ?? 1;
      stop();
    }
    // open -W only reports launch errors. Read the app's own result after it exits,
    // independently of the best-effort diagnostic stream.
    if (!stopping && existsSync(path + ".exit")) outcome = readFileSync(path + ".exit", "utf8");
  } finally {
    // Wait for the last helper log and any reopen request before replacing this session.
    await new Promise((resolve) => server.close(resolve));
    rmSync(directory, { recursive: true, force: true });
  }
  if (stopping || outcome === "duplicate") return false;
  if (outcome === "stopped") return relaunch;
  console.error(
    outcome === "startup-failed"
      ? "[dev] OpenHoot Dev could not start."
      : "[dev] OpenHoot Dev exited without confirming a clean shutdown.",
  );
  process.exitCode = 1;
  return false;
}

if (!stopping && args[0] === "--build") {
  args.shift();
  const build = ["scripts/lib/dev-build.sh"];
  if (args[0] === "--onboarding") build.push(args.shift());
  // Keep the build in its own process group. fd 3 closes when we stop or die.
  building = spawn("bash", build, {
    detached: true,
    stdio: ["inherit", "inherit", "inherit", "pipe"],
  });
  const [code] = await once(building, "exit");
  building.stdio[3].destroy();
  building = undefined;
  if (code !== 0 && !stopping) process.exitCode = code ?? 1;
}

if (!stopping && !process.exitCode) {
  while (await launch()) console.log("[dev] Reopening OpenHoot Dev…");
}
