/** Public distribution feed for Apple silicon preview downloads. */
const PREVIEW_BASE = "https://updates-dev.openhoot.ai";
/** How long the feed may take before the download page gives up and says so, instead of hanging. */
const FEED_TIMEOUT_MS = 5000;

export type MacBuild = { url: string; version?: string };

/** The newest signed, notarized Mac build named by the update feed. Throws when the feed cannot be read or
    names no archive on the update host itself, or does not answer within FEED_TIMEOUT_MS. */
export async function latestMacBuild(): Promise<MacBuild> {
  const base = (process.env.OPENHOOT_DOWNLOAD_BASE_URL ?? PREVIEW_BASE).replace(/\/+$/, "");
  const directory = `${base}/macos/arm64/`;
  const response = await fetch(`${directory}appcast.xml`, {
    cache: "no-store",
    signal: AbortSignal.timeout(FEED_TIMEOUT_MS),
  });
  if (!response.ok) throw new Error(`update feed answered ${response.status}`);
  const feed = await response.text();
  const url = feed.match(/<enclosure\s[^>]*\burl="([^"]+)"/)?.[1];
  // Match a direct ZIP link without restricting valid filename characters on custom feeds.
  if (
    !url?.startsWith(directory) ||
    !url.endsWith(".zip") ||
    /[/\\?#]|%2f|%5c/i.test(url.slice(directory.length))
  )
    throw new Error("update feed names no archive");
  const version = feed.match(/sparkle:shortVersionString(?:="|>)([0-9][0-9A-Za-z.-]*)/)?.[1];
  return { url, version };
}
