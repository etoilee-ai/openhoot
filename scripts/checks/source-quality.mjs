import { execFileSync, spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("../../", import.meta.url));
process.chdir(root);
const args = process.argv.slice(2);
const write = args.includes("--write");
const suites = args.filter((arg) => arg !== "--write");
const groups = ["web", "swift", "shell", "clang"];
if (suites.some((arg) => !groups.includes(arg))) {
  throw new Error("Expected web, swift, shell or clang, with optional --write");
}
const tracked = execFileSync("git", ["ls-files", "-z"], { encoding: "utf8" })
  .split("\0")
  .filter(Boolean);
function run(command, options, files) {
  if (!files.length) return;
  const result = spawnSync(command, [...options, ...files], { stdio: "inherit" });
  if (result.error) throw result.error;
  if (result.status !== 0) process.exit(result.status ?? 1);
}
for (const suite of suites.length ? suites : groups) {
  if (suite === "web") {
    const sources = tracked.filter(
      (file) =>
        /\.(?:[cm]?js|tsx?|s?css)$/.test(file) &&
        !file.includes("/OpenHootPageRendering/Resources/") &&
        !file.endsWith("/next-env.d.ts") &&
        !file.startsWith("packages/website/public/"),
    );
    if (write) run("prettier", ["--write", "--log-level", "warn"], sources);
    run("prettier", ["--check"], sources);
    run(
      "eslint",
      ["--max-warnings", "0"],
      sources.filter((file) => !file.endsWith("css")),
    );
  } else if (suite === "swift") {
    const files = tracked.filter((file) => file.endsWith(".swift"));
    if (write) run("swift", ["format", "format", "--parallel", "--in-place"], files);
    run("swift", ["format", "lint", "--strict", "--parallel"], files);
  } else if (suite === "shell") {
    const files = tracked.filter((file) => file.endsWith(".sh"));
    for (const file of files) run("bash", ["-n"], [file]);
    run("shellcheck", ["--severity=warning"], files);
  } else {
    // The Qwen patch is copied verbatim into its pinned upstream source tree.
    const files = tracked.filter(
      (file) => /\.(?:c|cpp|h|m|mm)$/.test(file) && !file.includes("/QwenASR/"),
    );
    if (write) run("clang-format", ["-i"], files);
    run("clang-format", ["--dry-run", "--Werror"], files);
  }
}
