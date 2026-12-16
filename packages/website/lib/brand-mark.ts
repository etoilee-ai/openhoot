import { readFile } from "node:fs/promises";
import { join } from "node:path";

function readArtwork(file: "icon.svg" | "mark.svg") {
  return readFile(join(process.cwd(), "../../assets/brand/svg", file));
}

// Prerender both URLs so deployment never has to copy a symlink out of public/.
export async function brandSvg(file: "icon.svg" | "mark.svg") {
  const svg = await readArtwork(file);
  return new Response(svg, { headers: { "Content-Type": "image/svg+xml" } });
}

/** Embed the same SVG in generated PNGs without fetching the site at build time. */
export async function openHootIconUri() {
  const svg = await readArtwork("icon.svg");
  return `data:image/svg+xml;base64,${svg.toString("base64")}`;
}
