import { readFile } from "node:fs/promises";
import { join } from "node:path";

/** Embed the same SVG in generated PNGs without fetching the site at build time. */
export async function openHootIconUri() {
  const svg = await readFile(join(process.cwd(), "public/brand/icon.svg"), "base64");
  return `data:image/svg+xml;base64,${svg}`;
}
