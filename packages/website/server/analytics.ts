import { createHash } from "node:crypto";

const origin = "https://openhoot.ai";
const limit = 1024;
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
type Field = (value: unknown) => boolean;
type Schema = Record<string, Field>;
const oneOf =
  (...options: string[]): Field =>
  (v) =>
    typeof v === "string" && options.includes(v);
const flag: Field = (v) => typeof v === "boolean";
const timing: Field = (v) =>
  v === undefined || (typeof v === "number" && Number.isInteger(v) && v >= 0 && v <= 3_600_000);

const web: Record<string, Schema> = {
  website_page_viewed: { page: oneOf("home", "assistant", "download", "privacy", "terms") },
  website_download_requested: { source: oneOf("automatic", "manual", "direct") },
  website_download_unavailable: { source: oneOf("page", "direct") },
};
const desktop: Record<string, Schema> = {
  app_launched: { first: flag, setup: oneOf("onboarding", "ready") },
  onboarding_completed: { result: oneOf("ready", "deferred") },
  model_import_finished: {
    model_type: oneOf("speech", "polish"),
    result: oneOf("success", "failed", "cancelled"),
  },
  openhoot_input_finished: {
    result: oneOf(
      "inserted",
      "copied",
      "unconfirmed",
      "copyFailed",
      "recognitionFailed",
      "captureFailed",
      "timeout",
      "empty",
      "cancelled",
    ),
    recognition_ms: timing,
    polish_ms: timing,
    polish_failed: flag,
    first_delivery: flag,
  },
  openhoot_task_used: { result: oneOf("handled", "no_action") },
  openhoot_task_finished: {
    result: oneOf("done", "failed", "cancelled"),
    failure: oneOf("none", "timeout", "account", "setup", "network", "storage", "agent", "other"),
  },
  app_unclean_exit_detected: {},
  app_crash_reported: {},
};
const release: Schema = {
  release_channel: oneOf("preview", "stable"),
  app_version: (v) => typeof v === "string" && /^\d{1,5}\.\d{1,5}\.\d{1,8}$/.test(v),
  build_number: (v) => typeof v === "string" && /^[1-9]\d{0,9}$/.test(v),
};

// Macs can update after the website. Validate and forward each outcome under its current name.
const previousDesktopEvents = new Map([
  ["voice_input_finished", "openhoot_input_finished"],
  ["voice_task_used", "openhoot_task_used"],
  ["voice_task_finished", "openhoot_task_finished"],
]);

// Never proxy a client-supplied PostHog payload. Only the named scalar fields can leave this server.
function eventFor(input: unknown, browser: boolean) {
  if (input === null || typeof input !== "object" || Array.isArray(input)) return;
  const fields = input as Record<string, unknown>;
  const { id, event: name } = fields;
  if (typeof id !== "string" || !uuid.test(id) || typeof name !== "string") return;
  const event = browser ? name : (previousDesktopEvents.get(name) ?? name);
  const catalog = browser ? web : desktop;
  if (!Object.hasOwn(catalog, event)) return;
  const schema: Schema = browser ? catalog[event] : { ...release, ...catalog[event] };
  if (Object.keys(fields).some((k) => k !== "id" && k !== "event" && !Object.hasOwn(schema, k)))
    return;
  const properties: Record<string, unknown> = {
    distinct_id: (browser ? "web:" : "mac:") + id,
    platform: browser ? "website" : "desktop",
    environment: fields.release_channel === "preview" ? "preview" : "prod",
    analytics_schema: "openhoot_v1",
    $process_person_profile: false,
    $geoip_disable: true,
  };
  for (const [key, valid] of Object.entries(schema)) {
    if (!valid(fields[key])) return;
    if (Object.hasOwn(fields, key)) properties[key] = fields[key];
  }
  return { event, properties };
}

// Bound cost per function instance without recording addresses or creating a persistent store.
let minute = 0;
const requests = new Map<string, number>();
function allow(request: Request) {
  const now = Math.floor(Date.now() / 60000);
  if (minute !== now) {
    minute = now;
    requests.clear();
  }
  const address = request.headers.get("x-vercel-forwarded-for") ?? "";
  const key = createHash("sha256").update(address).digest("hex");
  const count = requests.get(key) ?? 0;
  if (count >= 120 || (count === 0 && requests.size >= 4096)) return false;
  requests.set(key, count + 1);
  return true;
}

function active(request: Request) {
  return (
    process.env.VERCEL_ENV === "production" &&
    new URL(request.url).origin === origin &&
    request.headers.get("sec-gpc") !== "1" &&
    request.headers.get("dnt") !== "1"
  );
}

async function send(event: NonNullable<ReturnType<typeof eventFor>>) {
  // Use only the production token for the OpenHoot project.
  const token = process.env.OPENHOOT_POSTHOG_PROJECT_740206_TOKEN;
  if (!token || !/^phc_[a-zA-Z0-9_-]+$/.test(token)) return 503;
  try {
    const response = await fetch("https://us.i.posthog.com/i/v0/e/", {
      method: "POST",
      redirect: "error",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ api_key: token, ...event }),
      signal: AbortSignal.timeout(3000),
    });
    return response.ok ? 204 : 502;
  } catch {
    return 502;
  }
}

export async function collect(request: Request): Promise<number> {
  if (!active(request)) return 204;
  const from = request.headers.get("origin");
  if (from !== null && from !== origin) return 403;
  if (request.headers.get("content-type")?.split(";")[0].trim() !== "application/json") return 415;
  if (!allow(request)) return 429;
  if (Number(request.headers.get("content-length")) > limit) return 413;
  const reader = request.body?.getReader();
  if (!reader) return 400;
  let input: unknown;
  try {
    const bytes = new Uint8Array(limit);
    let size = 0;
    for (;;) {
      const { value, done } = await reader.read();
      if (done) break;
      if (size + value.length > limit) {
        await reader.cancel();
        return 413;
      }
      bytes.set(value, size);
      size += value.length;
    }
    input = JSON.parse(new TextDecoder().decode(bytes.subarray(0, size)));
  } catch {
    return 400;
  }
  const checked = eventFor(input, from === origin);
  if (!checked || checked.properties.source === "direct") return 400;
  // Count only fixed labels on validated browser events. No IDs or source URLs in logs.
  // The header is never included in the PostHog payload.
  if (from === origin) {
    const step = request.headers.get("x-directory-step");
    if (
      step === "landing" &&
      checked.event === "website_page_viewed" &&
      (checked.properties.page === "home" || checked.properties.page === "download")
    ) {
      console.info("openhoot.directory landing");
    }
    if (step === "download" && checked.event === "website_download_requested") {
      console.info("openhoot.directory download");
    }
  }
  return send(checked);
}

export async function directDownload(request: Request, available: boolean) {
  if (request.method !== "GET" || !active(request) || !allow(request)) return;
  const event = available ? "website_download_requested" : "website_download_unavailable";
  const checked = eventFor({ id: crypto.randomUUID(), event, source: "direct" }, true);
  if (checked && (await send(checked)) !== 204) console.warn("Download statistics unavailable");
}
