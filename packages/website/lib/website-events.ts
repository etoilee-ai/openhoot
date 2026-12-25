type WebsiteEvent =
  | { event: "website_page_viewed"; page: "home" | "assistant" | "download" | "privacy" | "terms" }
  | { event: "website_download_requested"; source: "automatic" | "manual" }
  | { event: "website_download_unavailable"; source: "page" };

// Only a coarse expiry minute crosses the full-page navigation to /download.
// Consume it on the first request so retries cannot add a second conversion.
const pending = "openhoot.directory.until";
function directoryStep(value: WebsiteEvent) {
  const minute = Math.floor(Date.now() / 60000);
  if (
    value.event === "website_page_viewed" &&
    (value.page === "home" || value.page === "download") &&
    location.hash === "#ref=directory"
  ) {
    try {
      history.replaceState(history.state, "", location.pathname + location.search);
      sessionStorage.setItem(pending, String(minute + 30));
    } catch {
      // The landing still happened even when tab storage is unavailable.
    }
    return "landing";
  }
  try {
    const until = Number(sessionStorage.getItem(pending));
    if (!until) return;
    if (until <= minute || until > minute + 30) {
      sessionStorage.removeItem(pending);
      return;
    }
    if (value.event === "website_download_requested") {
      sessionStorage.removeItem(pending);
      return "download";
    }
    // Do not carry attribution into a new direct or external visit in this tab.
    if (
      value.event === "website_page_viewed" &&
      !document.referrer.startsWith(location.origin + "/") &&
      (performance.getEntriesByType("navigation")[0] as PerformanceNavigationTiming | undefined)
        ?.type !== "reload"
    ) {
      sessionStorage.removeItem(pending);
    }
  } catch {
    // No storage or navigation data. Leave the ordinary page and download events alone.
  }
}

// One random identifier in memory for this document. No cookies, cross-visit ID or URL parameters.
let id: string | undefined;
export function reportWebsite(value: WebsiteEvent) {
  if (
    location.origin !== "https://openhoot.ai" ||
    navigator.doNotTrack === "1" ||
    ("globalPrivacyControl" in navigator && navigator.globalPrivacyControl === true) ||
    !globalThis.crypto?.randomUUID
  )
    return;
  id ??= crypto.randomUUID();
  const step = navigator.webdriver ? undefined : directoryStep(value);
  void fetch("/api/analytics", {
    method: "POST",
    headers: { "Content-Type": "application/json", ...(step && { "X-Directory-Step": step }) },
    body: JSON.stringify({ id, ...value }),
    credentials: "omit",
    referrerPolicy: "strict-origin",
    redirect: "error",
    keepalive: true,
  }).catch(() => {
    // Offline or blocked. Never delay a download or retry in the background.
  });
}
