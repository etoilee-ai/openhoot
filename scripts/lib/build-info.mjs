import { randomUUID } from "node:crypto";
import { execFileSync } from "node:child_process";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("../../", import.meta.url));
const environments = ["dev", "preview", "prod"];
export function buildEnvironment(env, native = false) {
  const channel = native ? env.OPENHOOT_RELEASE_CHANNEL : undefined;
  let target;
  if (channel) {
    if (!["preview", "stable"].includes(channel)) throw new Error("Invalid release channel");
    target = channel === "stable" ? "prod" : "preview";
  } else if (env.VERCEL_ENV) {
    target = { development: "dev", preview: "preview", production: "prod" }[env.VERCEL_ENV];
  } else {
    target = env.CI === "true" || env.CI === "1" ? "preview" : "dev";
  }
  if (
    !environments.includes(target) ||
    (env.OPENHOOT_ENV && !environments.includes(env.OPENHOOT_ENV))
  )
    throw new Error("Invalid build environment");
  if (env.OPENHOOT_ENV && (channel || env.VERCEL_ENV) && env.OPENHOOT_ENV !== target)
    throw new Error("Conflicting build environment");
  return env.OPENHOOT_ENV || target;
}
export function createBuildInfo({
  env = process.env,
  native = false,
  cwd = root,
  now = new Date(),
} = {}) {
  const git = (...args) => {
    try {
      return execFileSync("git", args, {
        cwd,
        encoding: "utf8",
        stdio: ["ignore", "pipe", "ignore"],
      }).trim();
    } catch {
      return null;
    }
  };
  const actualCommit = git("rev-parse", "HEAD");
  const suppliedCommit = env.GITHUB_SHA || env.VERCEL_GIT_COMMIT_SHA || null;
  if (actualCommit && suppliedCommit && actualCommit !== suppliedCommit)
    throw new Error("Build source does not match CI commit");
  const commitSha = actualCommit || suppliedCommit;
  if (commitSha && !/^[a-f0-9]{40}$/.test(commitSha)) throw new Error("Invalid build commit");
  const status = git("status", "--porcelain");
  const dirty = status === null ? null : status !== "";
  const releaseChannel = native ? env.OPENHOOT_RELEASE_CHANNEL || null : null;
  if (releaseChannel && (!commitSha || dirty !== false))
    throw new Error("Release metadata requires clean, identified sources");
  let version = null;
  let buildNumber = null;
  if (native) {
    const plist = readFileSync(resolve(cwd, "packages/desktop/app/Resources/Info.plist"), "utf8");
    const field = (name) =>
      plist.match(new RegExp(`<key>${name}</key>\\s*<string>([^<]+)</string>`))?.[1] ?? null;
    version = env.OPENHOOT_VERSION || field("CFBundleShortVersionString");
    buildNumber = env.OPENHOOT_BUILD_NUMBER || field("CFBundleVersion");
    if (!/^\d+\.\d+\.\d+$/.test(version ?? "") || !/^[1-9]\d*$/.test(buildNumber ?? ""))
      throw new Error("Invalid native version or build number");
  }
  return {
    schemaVersion: 1,
    buildId: randomUUID(),
    version,
    buildNumber,
    commitSha,
    dirty,
    builtAt: now.toISOString(),
    buildEnvironment: buildEnvironment(env, native),
    releaseChannel,
  };
}
if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const [kind, destination] = process.argv.slice(2);
  if (!["native", "website"].includes(kind) || !destination)
    throw new Error("Usage: build-info.mjs native|website destination");
  const info = createBuildInfo({ native: kind === "native" });
  mkdirSync(dirname(destination), { recursive: true });
  writeFileSync(destination, `${JSON.stringify(info, null, 2)}\n`);
}
