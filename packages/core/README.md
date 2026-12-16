# OpenHootCore

The Mac app starts this local Swift helper. It handles speech recognition, optional text polish, local storage and speech delivery for Voice Assistant. It sends voice turns to the desktop that opened the session. ChatGPT credentials and model requests stay in the desktop app. See [behavior](../../docs/design/core/behavior.md) and the [app and helper contract](../../docs/contracts/app-helper.md).

## Source map

- [OpenHootCoreService](src/OpenHootCoreService/) owns process lifecycle. [OpenHootComposition](src/OpenHootComposition/) assembles the implementations the app uses.
- [OpenHootContracts](src/OpenHootContracts/) defines messages. [OpenHootTransport](src/OpenHootTransport/) restricts the listener to this Mac.
- [OpenHootApplication](src/OpenHootApplication/), [OpenHootPorts](src/OpenHootPorts/) and [OpenHootDomain](src/OpenHootDomain/) separate workflows, interfaces and domain logic.
- [OpenHootModelLibrary](src/OpenHootModelLibrary/) checks local model files. [OpenHootLocalSpeech](src/OpenHootLocalSpeech/) and [OpenHootKit](src/OpenHootKit/) run recognition and text cleanup.
- [OpenHootIntelligence](src/OpenHootIntelligence/) interprets spoken requests. [OpenHootExecution](src/OpenHootExecution/) manages local Codex and Claude Code setup, model access, task execution and cancellation.
- [OpenHootPersistence](src/OpenHootPersistence/) maintains local records. [OpenHootTelemetry](src/OpenHootTelemetry/) writes [local logs](../../docs/design/desktop/logging.md).

## Focused checks

From the repository root, use the [Swift wrapper](../../scripts/lib/swift.sh).

```sh
bash scripts/lib/swift.sh test --filter LocalTranscriptionTests
bash scripts/lib/swift.sh build --product OpenHootCore
bash scripts/check.sh transport "$(bash scripts/lib/swift.sh build --show-bin-path)/OpenHootCore"
```

Use isolated directories for tests. Keep existing records intact. [Build and test](../../BUILD.md) · [Module boundaries](../../docs/architecture/system.md)

## Rebuild the model catalog

Normal builds use the checked-in [variants.json](src/OpenHootModelLibrary/variants.json). To reproduce it from the repository root with Node.js 24, run the following commands.

```sh
mkdir -p output
node scripts/models/transcription-catalog.mjs > output/variants.json
cmp packages/core/src/OpenHootModelLibrary/variants.json output/variants.json
```

The [generator](../../scripts/models/transcription-catalog.mjs) fetches speech metadata and benchmarks from pinned GitHub revisions and file metadata from the Hugging Face revisions in [polish.json](src/OpenHootModelLibrary/polish.json). It downloads no model weights. Review any differences against the [model sources and notices](../../THIRD_PARTY.md#model-files) before replacing the catalog.

To use a local polish manifest, pass its path as the only argument. Each entry in its `models` array must match the family’s `id`, `repository` and `revision` and supply `variants` in the same format as the checked-in catalog. The generator still fetches the speech metadata.
