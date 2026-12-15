// Rebuild variants.json from public, pinned metadata. See packages/core/README.md.
import { deepStrictEqual } from "node:assert";
import { readFile } from "node:fs/promises";

const resources = new URL("../../packages/core/src/OpenHootModelLibrary/", import.meta.url);
const readJSON = async (path) => JSON.parse(await readFile(path, "utf8"));

async function fetchJSON(url) {
  const response = await fetch(url, { signal: AbortSignal.timeout(30_000) });
  if (!response.ok) throw new Error(`${response.status} fetching ${url}`);
  return response.json();
}

function catalogAt(commit) {
  return fetchJSON(
    `https://raw.githubusercontent.com/handy-computer/models/${commit}/packages/models/catalog.json`,
  );
}

const [polishPath] = process.argv.slice(2);
if (process.argv.length > 3 || polishPath === "")
  throw new Error("Usage: transcription-catalog.mjs [polish-manifest.json]");
const [speech, polish, local, current, previous] = await Promise.all([
  readJSON(new URL("models.json", resources)),
  readJSON(new URL("polish.json", resources)),
  polishPath ? readJSON(polishPath) : null,
  catalogAt("13e860924a8283d497e7aa472591f594bfcf777a"),
  // Three model families keep their original download pins for compatibility with installed weights.
  catalogAt("2d77f8810ee9539a90328a4c59b420326b225d39"),
]);

// Settings labels this reference explicitly. Check its conditions whenever the source is updated.
deepStrictEqual(current.benchmarks, {
  quant: "Q8_0",
  accuracy: { dataset: "fleurs", split: "test" },
  speed: {
    accelerated: { machine: "ryzen-4750u", backend: "vulkan" },
    cpu: { machine: "ryzen-4750u", backend: "cpu" },
  },
});
const pins = new Map(
  [...previous.models, ...current.models].map((model) => [
    model.repository + "@" + model.revision,
    model,
  ]),
);
const references = new Map(current.models.map((model) => [model.repository, model]));

function speechAssets(group) {
  const weights = pins.get(group.repository + "@" + group.revision);
  const reference = references.get(group.repository);
  if (!weights || !reference)
    throw new Error(`No catalog entry for ${group.id} at ${group.revision}`);
  // The publisher measures the model's default quant, which can differ from the catalog reference.
  const result =
    reference.quant === current.benchmarks.quant ? current.results[reference.id] : undefined;
  const benchmark = result && {
    englishWER: result.accuracy.en?.error,
    mandarinCER: result.accuracy.zh?.error,
    accelerated: result.performance.accelerated,
    cpu: result.performance.cpu,
  };
  const variants = Object.entries(weights.files).map(([quant, file]) => ({
    quant,
    files: [{ role: "model", name: file.filename, bytes: file.size, sha256: file.sha256 }],
  }));
  return { benchmark, variants };
}

// Exclude the older Utter file and Qwen vision projectors in the same repositories.
const polishPrefixes = new Map([
  ["utter-polish-0.6b", "qwen3-0.6b-polish-v8b-"],
  ["s1-mini", "s1-mini-"],
  ["qwen3.5-4b", "Qwen3.5-4B-"],
]);

async function polishAssets(group) {
  if (!polishPath) {
    const prefix = polishPrefixes.get(group.id);
    if (!prefix) throw new Error(`Missing polish filename prefix for ${group.id}`);
    const { sha, siblings } = await fetchJSON(
      `https://huggingface.co/api/models/${group.repository}/revision/${group.revision}?blobs=true`,
    );
    deepStrictEqual(sha, group.revision);
    const variants = siblings
      .filter(({ rfilename }) => rfilename.startsWith(prefix) && rfilename.endsWith(".gguf"))
      .map(({ rfilename: name, size: bytes, lfs }) => ({
        quant: name.slice(prefix.length, -5).toUpperCase(),
        files: [{ role: "model", name, bytes, sha256: lfs?.sha256 }],
      }))
      .sort((a, b) => (a.quant < b.quant ? -1 : a.quant > b.quant ? 1 : 0));
    return { variants };
  }

  const model = local.models.find(
    (model) =>
      model.id === group.id &&
      model.repository === group.repository &&
      model.revision === group.revision,
  );
  if (!model) throw new Error(`No matching polish weights for ${group.id}`);
  const variants = model.variants.map(({ quant, files, revision }) => ({
    quant,
    revision,
    files: files.map(({ role, name, bytes, sha256 }) => ({ role, name, bytes, sha256 })),
  }));
  return { variants };
}

const families = {};
for (const group of [...speech, ...polish]) {
  const assets = group.polish ? await polishAssets(group) : speechAssets(group);
  const { variants } = assets;
  if (
    !variants.length ||
    variants.some(({ quant }) => typeof quant !== "string" || !quant.trim()) ||
    new Set(variants.map((v) => v.quant)).size !== variants.length
  ) {
    throw new Error(`Missing or duplicate variants for ${group.id}`);
  }
  for (const { files } of variants) {
    if (
      !files.length ||
      files.some(
        (f) =>
          f.role !== "model" ||
          !Number.isSafeInteger(f.bytes) ||
          f.bytes <= 0 ||
          !/^[0-9a-f]{64}$/.test(f.sha256) ||
          !/^[^/\\]+\.gguf$/i.test(f.name),
      )
    ) {
      throw new Error(`Invalid weight file for ${group.id}`);
    }
  }
  families[group.id] = assets;
}
process.stdout.write(JSON.stringify(families, null, 2) + "\n");
