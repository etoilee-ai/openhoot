const STABLE_ORIGIN = "https://updates.openhoot.ai";
const TIMEOUT_MS = 5000;

export type MacBuild = { url: string; version?: string };

/** Public downloads always use the stable feed. Local development can use a loopback server. */
function downloadOrigin() {
  const base = process.env.OPENHOOT_DOWNLOAD_BASE_URL;
  if (!process.env.VERCEL && base && URL.canParse(base)) {
    const url = new URL(base);
    if (url.protocol === "http:" && url.hostname === "127.0.0.1") return url.origin;
  }
  return STABLE_ORIGIN;
}

/** The release job replaces the fixed DMG before publishing the Sparkle feed.
 * Hide the version during that gap or when its freshness cannot be established. */
async function versionLabel(directory: string, options: RequestInit) {
  const feed = await fetch(`${directory}appcast.xml`, options);
  if (!feed.ok) return;
  const xml = await feed.text();
  const version = xml.match(
    /<sparkle:shortVersionString>(\d+\.\d+\.\d+)<\/sparkle:shortVersionString>/,
  )?.[1];
  return { version, modified: Date.parse(feed.headers.get("last-modified") ?? "") };
}

/** Check the Apple silicon installer without transferring the image through the website.
 * The Sparkle feed can supply a display version only. Its archive links are for in-app updates. */
export async function latestMacBuild({ includeVersion = false } = {}): Promise<MacBuild> {
  const directory = `${downloadOrigin()}/macos/arm64/`;
  const url = `${directory}openhoot-macos-arm64.dmg`;
  const options = {
    cache: "no-store",
    redirect: "error",
    signal: AbortSignal.timeout(TIMEOUT_MS),
  } as const;
  const [response, label] = await Promise.all([
    fetch(url, { ...options, method: "HEAD" }),
    includeVersion ? versionLabel(directory, options).catch(() => undefined) : undefined,
  ]);
  if (response.status !== 200) throw new Error(`Mac installer answered ${response.status}`);
  const type = response.headers.get("content-type")?.split(";")[0].trim().toLowerCase();
  const length = response.headers.get("content-length");
  if (type !== "application/x-apple-diskimage" || (length !== null && !(Number(length) > 0)))
    throw new Error("Invalid Mac disk image response");
  const modified = Date.parse(response.headers.get("last-modified") ?? "");
  const version = label && label.modified >= modified ? label.version : undefined;
  return { url, version };
}
