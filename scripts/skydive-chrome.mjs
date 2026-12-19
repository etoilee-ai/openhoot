// Register only the native host. Chrome retains control of extension installation and site access.
import { accessSync, constants, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { createHash } from "node:crypto";
import { homedir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("../", import.meta.url));
const extension = join(root, "packages/desktop/chrome");
const manifest = JSON.parse(readFileSync(join(extension, "manifest.json"), "utf8"));
const id = createHash("sha256")
  .update(Buffer.from(manifest.key, "base64"))
  .digest("hex")
  .slice(0, 32)
  .replace(/./g, (digit) => String.fromCharCode(97 + parseInt(digit, 16)));
const binary = join(
  resolve(process.argv[2] ?? join(root, "output/OpenHoot.app")),
  "Contents/MacOS/OpenHoot",
);
accessSync(binary, constants.X_OK);
const directory = join(homedir(), "Library/Application Support/Google/Chrome/NativeMessagingHosts");
const name = "ai.openhoot.skydive";
const path = join(directory, name + ".json");
const host = {
  name,
  description: "OpenHoot Skydive web controls",
  path: binary,
  type: "stdio",
  allowed_origins: [`chrome-extension://${id}/`],
};
mkdirSync(directory, { recursive: true, mode: 0o700 });
try {
  writeFileSync(path, JSON.stringify(host, null, 2) + "\n", { mode: 0o600, flag: "wx" });
} catch (error) {
  if (error.code !== "EEXIST") throw error;
  const existing = JSON.parse(readFileSync(path, "utf8"));
  if (
    existing.name !== name ||
    existing.type !== "stdio" ||
    existing.path !== binary ||
    JSON.stringify(existing.allowed_origins) !== JSON.stringify(host.allowed_origins)
  ) {
    throw new Error(`Existing host differs. Check ${path} before switching installations.`, {
      cause: error,
    });
  }
}
console.log(
  `Native host ready at ${path}\nIn chrome://extensions, enable Developer mode and choose Load unpacked. Select ${extension}.`,
);
