import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { once } from "node:events";
import { readFile } from "node:fs/promises";
import { createServer as createHttpServer } from "node:http";
import { createServer } from "node:net";
import { fileURLToPath } from "node:url";
import { setTimeout as delay } from "node:timers/promises";
import { after, before, test } from "node:test";
import { createRequire } from "node:module";

const requireWebsite = createRequire(
  new URL("../../packages/website/package.json", import.meta.url),
);

const website = fileURLToPath(new URL("../../packages/website/", import.meta.url));
let server;
let origin;
let output = "";
const installerPath = "/macos/arm64/openhoot-macos-arm64.dmg";
let installerAvailable = true;
const distribution = createHttpServer((request, response) => {
  if (request.url === "/macos/arm64/appcast.xml") {
    response.writeHead(200, { "last-modified": "Mon, 01 Jun 2026 10:06:00 GMT" });
    response.end(
      '<sparkle:shortVersionString>2026.6.3</sparkle:shortVersionString><enclosure url="https://example.org/update.zip"/>',
    );
    return;
  }
  if (request.method === "HEAD" && request.url === installerPath && installerAvailable) {
    response
      .writeHead(200, {
        "content-type": "application/x-apple-diskimage",
        "content-length": "1000",
        "last-modified": "Mon, 01 Jun 2026 10:05:00 GMT",
      })
      .end();
    return;
  }
  response.writeHead(404).end();
});

before(async () => {
  distribution.listen(0, "127.0.0.1");
  await once(distribution, "listening");
  const reservation = createServer();
  reservation.listen(0, "127.0.0.1");
  await once(reservation, "listening");
  const port = reservation.address().port;
  await new Promise((resolve) => reservation.close(resolve));
  origin = `http://127.0.0.1:${port}`;
  server = spawn(
    process.execPath,
    [
      requireWebsite.resolve("next/dist/bin/next"),
      "start",
      "--hostname",
      "127.0.0.1",
      "--port",
      String(port),
    ],
    {
      cwd: website,
      env: {
        ...process.env,
        NODE_ENV: "production",
        NEXT_TELEMETRY_DISABLED: "1",
        VERCEL: "",
        OPENHOOT_DOWNLOAD_BASE_URL: `http://127.0.0.1:${distribution.address().port}`,
      },
      stdio: ["ignore", "pipe", "pipe"],
    },
  );
  for (const stream of [server.stdout, server.stderr])
    stream.on("data", (chunk) => {
      output = (output + chunk.toString()).slice(-6000);
    });
  for (let attempt = 0; attempt < 100; attempt++) {
    if (server.exitCode !== null) throw new Error(`Website exited before readiness: ${output}`);
    try {
      const response = await fetch(`${origin}/`, {
        signal: AbortSignal.timeout(1000),
      });
      await response.text();
      if (response.ok) return;
    } catch {
      /* Retry while the owned local server starts. */
    }
    await delay(100);
  }
  throw new Error(`Website did not become ready: ${output}`);
});

after(async () => {
  distribution.close();
  if (!server || server.exitCode !== null) return;
  const exited = once(server, "exit");
  server.kill("SIGTERM");
  const killTimer = setTimeout(() => server.kill("SIGKILL"), 5000);
  killTimer.unref();
  await exited;
  clearTimeout(killTimer);
});

test("the installation guide and direct route offer the same DMG", async () => {
  const url = `http://127.0.0.1:${distribution.address().port}${installerPath}`;
  const response = await fetch(origin + "/download");
  assert.equal(response.status, 200);
  const html = (await response.text()).split("</main>")[0];
  assert.ok(html.includes(`href="${url}"`));
  assert.match(
    html,
    /Open openhoot-macos-arm64\.dmg in Downloads\. Drag OpenHoot\.app to Applications\./,
  );
  assert.match(html, /2026\.6\.3/);
  assert.match(html, /Screen &amp; System Audio Recording for Voice Assistant/);
  assert.match(html, /Download the recommended model or choose another under “Show more”/);
  assert.doesNotMatch(html, /import a local file|\.zip|extracted app/i);
  const direct = await fetch(origin + "/download/mac", { redirect: "manual" });
  assert.equal(direct.status, 302);
  assert.equal(direct.headers.get("location"), url);
});

test("a missing DMG offers retry and no archive even with a live ZIP feed", async (t) => {
  installerAvailable = false;
  t.after(() => {
    installerAvailable = true;
  });
  const direct = await fetch(origin + "/download/mac", { redirect: "manual" });
  assert.equal(direct.status, 503);
  assert.equal(direct.headers.get("location"), null);
  const unavailable = await (await fetch(origin + "/download")).text();
  assert.match(unavailable, /data-state="failed"/);
  assert.match(unavailable, /class="vp-again" href="\/download"/);
  assert.doesNotMatch(unavailable, /openhoot-macos-arm64\.dmg|\.zip|2026\.6\.3/);
});

test("the built collector skips local traffic without setting cookies or returning data", async () => {
  const response = await fetch(origin + "/api/analytics", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: "{}",
  });
  assert.equal(response.status, 204);
  assert.equal(response.headers.get("set-cookie"), null);
  assert.equal(await response.text(), "");
  assert.equal((await fetch(origin + "/api/analytics")).status, 405);
});

test("the public site has no console, accounts, legacy telemetry or management routes", async () => {
  for (const path of [
    "/admin",
    "/admin/login",
    "/admin/members",
    "/admin/tasks",
    "/login",
    "/api/v1/session",
    "/api/v1/telemetry",
    "/api/v1/account-auth/session",
    "/api/v1/members",
    "/_openhoot/page-preview-runtime.json",
  ]) {
    const response = await fetch(`${origin}${path}`, { redirect: "manual" });
    await response.text();
    assert.equal(response.status, 404, path);
  }
  const result = await fetch(`${origin}/api/v1/telemetry`, { method: "POST", body: "{}" });
  await result.text();
  assert.equal(result.status, 404);
});

test("the site serves the OpenHoot icon, browser and home screen icons, and share card", async () => {
  const html = await (await fetch(origin)).text();
  assert.match(html, /<img [^>]*src="\/brand\/mark\.svg"/);
  assert.match(html, /<link rel="icon"[^>]*href="\/brand\/icon\.svg"/);
  for (const file of ["icon", "mark"]) {
    const icon = await fetch(origin + `/brand/${file}.svg`);
    assert.equal(icon.status, 200);
    assert.match(icon.headers.get("content-type"), /^image\/svg\+xml/);
    const svg = await icon.text();
    const source = new URL(`../../assets/brand/svg/${file}.svg`, import.meta.url);
    assert.equal(svg, await readFile(source, "utf8"));
    assert.match(svg, /<svg\b[^>]*viewBox=/);
    assert.doesNotMatch(svg, /<image\b|data:image\//);
  }
  for (const [image, width, height] of [
    [html.match(/<link rel="apple-touch-icon"[^>]*href="([^"]+)"/)?.[1], 180, 180],
    [html.match(/property="og:image" content="([^"]+)"/)?.[1], 1200, 630],
  ]) {
    assert.ok(image, `Missing ${width}×${height} image`);
    const { pathname, search } = new URL(image, origin);
    const response = await fetch(origin + pathname + search);
    assert.equal(response.status, 200, image);
    assert.match(response.headers.get("content-type"), /^image\/png/);
    const png = Buffer.from(await response.arrayBuffer());
    assert.equal(png.readUInt32BE(16), width, image);
    assert.equal(png.readUInt32BE(20), height, image);
  }
});

test("the homepage keeps the brand headline and showcases dictation alone", async () => {
  const response = await fetch(origin);
  assert.equal(response.status, 200);
  const html = await response.text();
  assert.match(html, /<link rel="canonical" href="https:\/\/openhoot\.ai\/?"/);
  assert.match(html, /property="og:url" content="https:\/\/openhoot\.ai\/?"/);
  assert.match(html, /property="og:image" content="https:\/\/openhoot\.ai\/opengraph-image/);
  const intro = "Dictation and Voice Assistant for Mac. Free forever and open source.";
  assert.ok(html.includes(`<p class="vh-sub">${intro}</p>`));
  const title = "OpenHoot — Free Mac Dictation for Names and Technical Terms";
  assert.ok(html.includes(`<title>${title}</title>`));
  assert.match(
    html.replaceAll("<!-- -->", ""),
    /<h1[^>]*>Between Thinking and Doing, <span>Just Speak\.<\/span><\/h1>/,
  );
  for (const meta of ['property="og:title"', 'name="twitter:title"']) {
    assert.ok(html.includes(`${meta} content="${title}"`));
  }
  for (const meta of [
    'name="description"',
    'property="og:description"',
    'name="twitter:description"',
  ]) {
    const description = html.split(`${meta} content="`)[1]?.split('"')[0];
    assert.match(description, /English or Chinese.*Optional cloud proofreading.*proper nouns/);
  }
  for (const meta of ['property="og:image:alt"', 'name="twitter:image:alt"']) {
    assert.ok(
      html.includes(`${meta} content="OpenHoot — Between Thinking and Doing, Just Speak."`),
    );
  }
  assert.doesNotMatch(html, /vh-demo-note|Scripted demo|vh-terminal|Draft PR opened/);
  assert.doesNotMatch(html, /vh-get-note|vh-get-marks|vh-replay-progress/);
  assert.match(html, /property="og:site_name" content="OpenHoot"/);
  assert.match(html, /href="\/" aria-current="page">Dictation/);
  assert.match(html, /class="vh-mail-body"/);
  assert.match(
    html,
    /role="img" aria-label="A dictated email reply[^"]*Rekrist[^"]*Raycast[^"]*Undo/,
  );
  assert.match(html, /Dictation and cloud proofreading demo/);
  assert.match(html, /Which tools do you use to organize your notes/);
  assert.match(html, /aria-label="Dictation examples"/);
  assert.match(html, /class="vh-polish-compare"/);
  assert.match(html, /What you said/);
  assert.match(html, /With polish/);
  assert.match(html, /aria-label="Messages: “I’m running ten minutes late\.”"/);
  assert.doesNotMatch(
    html,
    /vh-editor-film|vh-win vh-calendar|vh-win vh-messages|Voice Assistant demo|Claude Code|vh-task-guide/,
  );
});

test("the first desktop shows the misheard name before correcting only that word", () => {
  const { dictation, reviewSteps } = requireWebsite("./components/home/hero/dictation.ts");
  const phases = ["speaking", "draft", "checking", "preview", "corrected"];
  assert.deepEqual(["speaking", ...reviewSteps.map((step) => step.phase)], phases);
  const untilCorrection = reviewSteps.slice(0, -1).reduce((ms, step) => ms + step.duration, 0);
  assert.ok(untilCorrection <= 1500);
  assert.ok(reviewSteps.at(-1).duration >= 2500);
  for (const lang of ["en", "zh", "ja"]) {
    const { spoken, draft } = dictation(lang);
    assert.match(draft, /Obsidian.*Rekrist.*Alfred/);
    assert.equal(draft.replace("Rekrist", "Raycast"), spoken);
  }
  assert.equal(
    dictation("zh").spoken,
    "我最近在用 Obsidian 整理笔记，配合 Raycast 和 Alfred，效果还不错。",
  );
});

test("proofreading keeps English names in Chinese speech and uses English throughout the English demo", () => {
  const { proofreadingSamples } = requireWebsite("./components/home/hero/proofreading-samples.ts");
  for (const lang of ["zh", "en"]) {
    for (const sentence of proofreadingSamples[lang]) {
      for (const form of ["original", "correction"]) {
        const text = sentence
          .map((part) => (typeof part === "string" ? part : part[form]))
          .join("");
        assert.equal(/\p{Script=Han}/u.test(text), lang === "zh");
        assert.match(text, /[A-Za-z]/);
      }
    }
  }
  assert.deepEqual(
    proofreadingSamples.zh.flat().filter((part) => typeof part !== "string"),
    [
      { original: "Probsit", correction: "Perplexity" },
      { original: "Cloud", correction: "Claude" },
      { original: "Beyer Dynamic", correction: "Beyerdynamic" },
      { original: "Nercrest", correction: "Le Creuset" },
    ],
  );
});

test("each proofreading example is corrected, held for 2.5 seconds and advanced in a loop", () => {
  const { initialPlayback, playbackDelay, proofreadingSamples, updatePlayback } = requireWebsite(
    "./components/home/hero/proofreading-samples.ts",
  );
  for (const lang of ["en", "zh", "ja"]) {
    let frame = initialPlayback;
    for (const index of proofreadingSamples[lang].keys()) {
      assert.deepEqual(frame, { index, applied: false, paused: false });
      assert.equal(playbackDelay(frame), 700);
      frame = updatePlayback(frame, "tick", lang);
      assert.deepEqual(frame, { index, applied: true, paused: false });
      assert.equal(playbackDelay(frame), 2500);
      frame = updatePlayback(frame, "tick", lang);
    }
    assert.deepEqual(frame, initialPlayback);
  }
});

test("undo, pause and reduced motion stop automatic proofreading until playback resumes", () => {
  const { initialPlayback, playbackDelay, updatePlayback } = requireWebsite(
    "./components/home/hero/proofreading-samples.ts",
  );
  const step = (frame, action) => updatePlayback(frame, action, "zh");
  const corrected = step(initialPlayback, "tick");
  const undone = step(corrected, "undo");
  assert.equal(undone.applied, false);
  assert.equal(playbackDelay(undone), null);
  assert.deepEqual(step(undone, "tick"), undone);
  assert.deepEqual(step(undone, "toggle"), initialPlayback);
  const paused = step(corrected, "toggle");
  assert.equal(playbackDelay(paused), null);
  assert.deepEqual(step(initialPlayback, "reduceMotion"), paused);
  assert.deepEqual(step(undone, "apply"), paused);
  assert.deepEqual(step(paused, "next"), { index: 1, applied: true, paused: true });
  assert.deepEqual(step(corrected, "next"), { index: 1, applied: false, paused: false });
});

test("the homepage previews proofreading separately from local polish", async () => {
  const html = await (await fetch(origin)).text();
  const proof = html.split('id="proofreading"')[1]?.split("</section>")[0];
  assert.ok(proof);
  assert.ok(html.indexOf('id="proofreading"') < html.indexOf('class="vh-polish"'));
  assert.match(proof, /Cloud proofreading demo/);
  assert.match(
    proof,
    /Yesterday I tried <mark>Probsit<\/mark> and Anthropic’s <mark>Cloud<\/mark> Sonnet\./,
  );
  assert.match(proof, /<del>Probsit<\/del>.*?<ins>Perplexity<\/ins>/);
  assert.match(proof, /<del>Cloud<\/del>.*?<ins>Claude<\/ins>/);
  assert.match(proof, /aria-label="Pause examples"/);
  assert.match(proof, /aria-label="Next example"/);
  assert.match(proof, /aria-live="off"/);
  assert.match(proof, /<button[^>]*>Replace<\/button>/);
  assert.doesNotMatch(
    proof,
    /vh-proof-note|vh-after-kicker|<details|subscription credits|Settings → Capture/,
  );
});

test("the assistant route explains agent access and keeps task demos separate", async () => {
  const response = await fetch(origin + "/assistant");
  assert.equal(response.status, 200);
  const html = await response.text();
  assert.match(html, /<link rel="canonical" href="https:\/\/openhoot\.ai\/assistant"/);
  assert.match(
    html,
    /<title>Voice Assistant Beta for Mac .*Codex and Claude Code .*OpenHoot<\/title>/,
  );
  assert.match(html, /href="\/assistant" aria-current="page">Voice Assistant/);
  assert.match(html, /Voice Assistant demo/);
  assert.match(html, /class="vh-windows".*?vh-calendar.*?vh-messages.*?vh-editor/);
  assert.match(
    html,
    /class="vh-editor-film".*?data-clip="coast".*?data-clip="city".*?data-clip="peaks"/,
  );
  assert.match(html, /class="vh-editor-command".*?Cut the city shot and play it back/);
  assert.match(html, /aria-label="Video Editor: “Cut the city shot and play it back\.”"/);
  assert.match(html, /class="vh-task-guide"/);
  assert.match(html, /use your subscription quota/);
  assert.doesNotMatch(
    html,
    /vh-mail-body|Rekrist|vh-polish-compare|vh-proof-stage|vh-highlights-grid|vh-close-key|Offline dictation/,
  );
  for (const name of ["coast", "city", "peaks"]) {
    const shot = await fetch(origin + "/hero/" + name + ".svg");
    assert.equal(shot.status, 200);
    assert.match(shot.headers.get("content-type"), /image\/svg\+xml/);
  }
  assert.match(
    html,
    /role="img" aria-label="[^"]*simulation[^"]*Voice Assistant[^"]*message[^"]*calendar[^"]*video[^"]*"/i,
  );
  assert.match(html, /Voice Assistant requires Codex or Claude Code on your Mac/);
  assert.doesNotMatch(
    html,
    /(?:voice|spoken|OpenHoot) tasks?\b|dictation only|design review moved/i,
  );
});

test("the public navigation links to the source repository and the Mac download", async () => {
  for (const page of ["/", "/assistant", "/download", "/privacy", "/terms", "/blog"]) {
    const html = await (await fetch(origin + page)).text();
    const nav = html.match(/<nav [^>]*aria-label="Main".*?<\/nav>/s)?.[0];
    assert.ok(nav, page);
    assert.match(nav, /href="\/"[^>]*>Dictation/);
    assert.match(nav, /href="\/assistant"[^>]*>Voice Assistant/);
    assert.ok(nav.includes('class="vh-beta">Beta</span>'), page);
    assert.ok(nav.includes('href="https://github.com/etoilee-ai/openhoot"'), page);
    assert.ok(nav.includes('href="/download"'), page);
  }
});

test("the homepage reuses a single desktop and shows the four product highlights", async () => {
  const html = await (await fetch(origin)).text();
  assert.equal(html.match(/class="vh-desk"/g)?.length, 1);
  assert.match(html, /class="vh-windows".*?vh-mail/);
  assert.doesNotMatch(html, /vh-lesson|vh-perks|vh-mini-wall|vh-trust-card/);
  const highlights = html.split('class="vh-highlights-grid"')[1]?.split("</section>")[0];
  assert.ok(highlights);
  assert.deepEqual(
    [...highlights.matchAll(/<h3>([^<]+)<\/h3>/g)].map((match) => match[1]),
    ["English and Chinese", "Open source", "Free to use", "Offline and private"],
  );
  assert.ok(highlights.includes('href="https://github.com/etoilee-ai/openhoot"'));
  assert.match(highlights, /MIT license/);
  assert.match(highlights, /Dictate without an account/);
  assert.match(highlights, /Cloud proofreading and agent services may cost extra/);
  assert.match(highlights, /your Mac transcribes speech offline\. Cloud proofreading is optional/);
  assert.match(highlights, /href="\/privacy"/);
});

test("the legal pages distinguish offline dictation, cloud proofreading, optional agents and earlier services", async () => {
  const text = async (path) => {
    const html = await (await fetch(origin + path)).text();
    return html
      .split("</main>")[0]
      .replaceAll("<!-- -->", "")
      .replace(/<[^>]+>/g, " ")
      .replace(/\s+/g, " ");
  };

  const privacy = await text("/privacy");
  assert.match(privacy, /covers the website at openhoot\.ai/);
  assert.match(privacy, /Effective 25 December 2026/);
  assert.match(
    privacy,
    /Local transcription OpenHoot transcribes speech locally\. Cloud proofreading is optional/,
  );
  assert.doesNotMatch(privacy, /Speech stays on your Mac/);
  assert.match(
    privacy,
    /Enable proofreading in Settings → Capture turns on by default when you first explicitly connect ChatGPT through Codex/,
  );
  assert.match(privacy, /Preparation sends no audio or text/);
  assert.match(privacy, /Astra: the full microphone recording and the final dictation draft/);
  assert.match(privacy, /Luna: the first transcript and the final dictation draft, without audio/);
  assert.match(
    privacy,
    /Neither request includes surrounding editor text, copied selections, personal dictionaries or custom polish instructions/,
  );
  assert.match(privacy, /Also proofread in fields OpenHoot can.{1,12}t read back/);
  assert.match(privacy, /even when the editor did not accept the paste/);
  assert.match(
    privacy,
    /Turn off Enable proofreading in Settings → Capture while Codex is connected to stop future cloud proofreading requests and clear the wider scope permission/,
  );
  assert.match(
    privacy,
    /Disconnecting Codex stops new cloud proofreading requests while disconnected, but does not clear either permission/,
  );
  assert.match(
    privacy,
    /The switch appears off and is unavailable while disconnected, even if proofreading was previously enabled/,
  );
  assert.match(privacy, /reconnect Codex and turn proofreading off before dictating again/);
  assert.match(
    privacy,
    /previously enabled proofreading and wider scope can resume on reconnection/,
  );
  assert.match(
    privacy,
    /Withdrawing consent: while Codex is connected, turn off Enable proofreading in Settings → Capture to stop future cloud proofreading requests and clear the wider scope permission/,
  );
  assert.match(privacy, /Disconnecting Codex alone does not withdraw these permissions/);
  assert.match(privacy, /cannot recall data already sent/);
  assert.match(privacy, /Proofreading is independent of optional Mac usage statistics/);
  assert.match(privacy, /OpenAI Cloud proofreading through your connected Codex account/);
  assert.match(
    privacy,
    /checks installed models and can reuse compatible files in the Hugging Face cache on your Mac without an internet connection/,
  );
  assert.doesNotMatch(privacy, /import local models?|model download and import/i);
  assert.match(
    privacy,
    /automatically downloads missing recommended models from Hugging Face, starting with the speech model and then the text polish model/,
  );
  assert.match(
    privacy,
    /automatically resume these downloads the next time you open it, even if you selected Set up later/,
  );
  assert.match(privacy, /cancel a download or choose other models during setup or in Settings/);
  assert.match(privacy, /Cancelled downloads do not resume automatically/);
  assert.doesNotMatch(
    privacy,
    /contacts Hugging Face only when you choose|model files you choose to download/,
  );
  assert.match(privacy, /Hugging Face receives your IP address, the requested file name/);
  assert.match(privacy, /download request contains no audio or transcripts/);
  assert.match(privacy, /model installation outcomes/);
  assert.match(
    privacy,
    /Hugging Face Speech and polish model downloads Requested file name, model revision and IP address/,
  );
  assert.match(privacy, /Share usage to help improve OpenHoot checkbox is selected by default/);
  assert.match(privacy, /clear it to keep sharing off/);
  assert.match(privacy, /sharing starts only when you finish setup or choose Set up later/);
  assert.match(privacy, /Updates preserve your existing choice/);
  assert.doesNotMatch(privacy, /off by default/);
  assert.match(privacy, /Help improve OpenHoot/);
  assert.match(privacy, /On first launch, OpenHoot creates a random installation identifier/);
  assert.match(
    privacy,
    /sends this identifier with new events to openhoot\.ai only when sharing is on/,
  );
  assert.match(
    privacy,
    /never include audio, your spoken words, transcripts, task instructions, execution details, results/,
  );
  assert.match(privacy, /cancels pending requests and stops new reports/);
  assert.match(privacy, /turn sharing back on, the app uses the same identifier/);
  assert.match(privacy, /never uploads activity that occurred while sharing was off/);
  assert.match(privacy, /for as long as you keep those preferences, even when sharing is off/);
  assert.doesNotMatch(privacy, /removes the local identifier|lasts until you turn sharing off/);
  assert.match(privacy, /Global Privacy Control or Do Not Track/);
  assert.match(privacy, /do not forward your IP address/);
  assert.match(privacy, /PostHog in the United States/);
  assert.doesNotMatch(
    privacy,
    /does not upload usage statistics|loads no advertising or analytics scripts/,
  );
  assert.match(privacy, /sets no account session or device cookies/);
  assert.match(
    privacy,
    /check for and download new versions without sending your audio, text or system profile/,
  );
  assert.doesNotMatch(privacy, /does not check for updates/);
  assert.match(privacy, /Records from earlier versions/);
  assert.doesNotMatch(privacy, /\bmeetings?\b/i);
  assert.match(privacy, /Auto-delete for synced records does not apply to this archive/);
  assert.match(
    privacy,
    /delete a local task record .*files the agent created in its workspace stay on your Mac/,
  );
  assert.match(privacy, /Website and Mac statistics and earlier logs in PostHog/);
  assert.match(privacy, /Withdrawing consent/);
  assert.match(privacy, /OpenHoot tasks and coding agents/);
  assert.match(privacy, /image of the active window/);
  assert.match(
    privacy,
    /may send task text, screen context, file contents and tool results to its provider/,
  );
  assert.doesNotMatch(privacy, /does not launch coding agents|when you sign in on the website/i);

  const terms = await text("/terms");
  assert.match(terms, /use the website at openhoot\.ai/);
  assert.match(terms, /Effective 15 December 2026/);
  assert.match(terms, /transcribes speech offline/);
  assert.match(terms, /reuse compatible models already on your Mac/);
  assert.doesNotMatch(terms, /import local models?/i);
  assert.match(terms, /Sharing Mac usage statistics is optional/);
  assert.match(terms, /checkbox is selected by default during first-time setup/);
  assert.match(terms, /clear it to keep sharing off/);
  assert.match(terms, /sharing starts only when you finish setup or choose Set up later/);
  assert.match(terms, /Updates preserve your existing choice/);
  assert.doesNotMatch(terms, /off by default/);
  assert.match(terms, /Website sign-in is no longer available/);
  assert.match(terms, /OpenHoot tasks on your Mac/);
  assert.match(terms, /OpenHoot tasks can use your subscription quota/);
  assert.match(terms, /Agents can read and change files, run commands/);
  assert.doesNotMatch(terms, /cannot run those tasks|website provides .*account services/i);
});

test("missing pages link back to OpenHoot", async () => {
  const response = await fetch(origin + "/missing");
  assert.equal(response.status, 404);
  const html = await response.text();
  assert.match(html, /Back to OpenHoot/);
  assert.match(html, /<img [^>]*src="\/brand\/mark\.svg"/);
});

test("Privacy and Terms are public static pages linked from the homepage", async () => {
  for (const [path, title] of [
    ["/privacy", "Privacy Policy"],
    ["/terms", "Terms of Service"],
  ]) {
    const response = await fetch(`${origin}${path}`);
    const html = await response.text();
    assert.equal(response.status, 200, path);
    assert.ok(html.includes(`<link rel="canonical" href="https://openhoot.ai${path}"`));
    assert.match(html, new RegExp(`<title>${title} — OpenHoot</title>`));
    assert.match(html, /ETOILEE PTE\. LTD\./);
    assert.match(html, /mailto:contact@openhoot\.ai/);
    assert.doesNotMatch(html, /noindex/);
    assert.doesNotMatch(html, /\[[A-Z][A-Z ]+\]/, "unfilled placeholder");
  }
  const home = await (await fetch(`${origin}/`)).text();
  assert.match(home, /<a href="\/privacy">Privacy<\/a>/);
  assert.match(home, /<a href="\/terms">Terms<\/a>/);
});

test("robots points to a sitemap containing only canonical public pages", async () => {
  const robots = await fetch(origin + "/robots.txt");
  assert.equal(robots.status, 200);
  assert.match(robots.headers.get("content-type"), /^text\/plain/);
  const rules = await robots.text();
  assert.match(rules, /^User-Agent: \*$/im);
  assert.match(rules, /^Allow: \/$/m);
  assert.match(rules, /^Disallow: \/api\/$/m);
  assert.match(rules, /^Disallow: \/download\/mac$/m);
  assert.match(rules, /^Sitemap: https:\/\/openhoot\.ai\/sitemap\.xml$/m);
  const response = await fetch(origin + "/sitemap.xml");
  assert.equal(response.status, 200);
  assert.match(response.headers.get("content-type"), /xml/);
  const xml = await response.text();
  const urls = [...xml.matchAll(/<loc>([^<]+)<\/loc>/g)].map((match) => match[1]);
  const paths = [
    "/",
    "/zh",
    "/ja",
    "/assistant",
    "/zh/assistant",
    "/ja/assistant",
    "/download",
    "/privacy",
    "/terms",
  ];
  assert.deepEqual(urls.sort(), paths.map((path) => "https://openhoot.ai" + path).sort());
  for (const path of paths) {
    const res = await fetch(origin + path, { redirect: "manual" });
    assert.equal(res.status, 200, path);
    const html = (await res.text()).split("</body>")[0];
    const canonical = html.match(/<link rel="canonical" href="([^"]+)"/)?.[1];
    assert.equal(new URL(canonical).href, "https://openhoot.ai" + path);
    assert.doesNotMatch(html, /name="robots" content="[^"]*noindex/);
    assert.ok(html.includes(`property="og:url" content="${canonical}"`));
    assert.match(html, /property="og:image" content="https:\/\/openhoot\.ai\/opengraph-image/);
    assert.doesNotMatch(html.split("</header>")[0], /href="\/blog"/);
    assert.match(html.split("<footer")[1], /href="\/blog"/);
  }
});

test("product translations have reciprocal links, language and content before hydration", async () => {
  const locales = [
    ["en", "", "proper nouns", "Say what you need."],
    ["zh-Hans", "/zh", "专有名词", "说出任务"],
    ["ja", "/ja", "固有名詞", "声で頼めば"],
  ];
  for (const product of ["", "/assistant"]) {
    for (const [lang, prefix, term, heading] of locales) {
      const path = prefix + product || "/";
      const html = (await (await fetch(origin + path)).text()).split("</body>")[0];
      assert.ok(html.includes(`<html lang="${lang}"`), path);
      const header = html.split("</header>")[0];
      const body = html.split("</header>")[1].split("<footer")[0];
      assert.ok(body.includes(product ? heading : term), path);
      for (const [code, subpath] of [...locales, ["x-default", ""]]) {
        const target = subpath + product || "/";
        const link = html.match(
          new RegExp(`<link rel="alternate" hreflang="${code}" href="([^"]+)"`, "i"),
        );
        assert.equal(new URL(link?.[1]).href, "https://openhoot.ai" + target);
        if (code !== "x-default") assert.ok(header.includes(`href="${target}"`), path);
      }
      const data = JSON.parse(
        html.match(/<script type="application\/ld\+json">([^<]+)<\/script>/)?.[1],
      );
      const [site, page] = data["@graph"];
      assert.equal(site["@type"], "WebSite");
      assert.equal(site.url, "https://openhoot.ai/");
      assert.equal(page["@type"], "WebPage");
      assert.equal(page.url, "https://openhoot.ai" + path);
      assert.equal(page.isPartOf["@id"], site["@id"]);
      assert.equal(page.inLanguage, lang);
      assert.ok(html.includes(`<title>${page.name}</title>`));
      if (!product) {
        assert.ok(page.description.includes(term));
        assert.match(body, /usage\.md#proofreading/);
      }
    }
  }
});

test("the blog index is useful but excluded from search until the first post", async () => {
  const response = await fetch(origin + "/blog");
  assert.equal(response.status, 200);
  const html = (await response.text()).split("</body>")[0];
  assert.match(html, /<meta name="robots" content="noindex, follow"/);
  assert.match(html, /<h1>OpenHoot Blog<\/h1>/);
  assert.match(html, /href="\/#proofreading"/);
  assert.match(
    html,
    /href="https:\/\/github\.com\/etoilee-ai\/openhoot\/blob\/main\/docs\/guides\/usage\.md"/,
  );
  assert.doesNotMatch(html.split("</header>")[0], /href="\/blog"/);
  assert.doesNotMatch(html, /<article\b|BlogPosting/);
});
