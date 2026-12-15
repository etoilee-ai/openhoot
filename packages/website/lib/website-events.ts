type WebsiteEvent =
  | { event: "website_page_viewed"; page: "home" | "download" | "privacy" | "terms" }
  | { event: "website_download_requested"; source: "automatic" | "manual" }
  | { event: "website_download_unavailable"; source: "page" };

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
  void fetch("/api/analytics", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ id, ...value }),
    credentials: "omit",
    referrerPolicy: "strict-origin",
    redirect: "error",
    keepalive: true,
  }).catch(() => {
    // Offline or blocked. Never delay a download or retry in the background.
  });
}
