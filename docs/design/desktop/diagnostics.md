# Local diagnostics

In OpenHoot Dev, choose **Settings → General → Diagnostics page → Open**, or **Open diagnostics** from the island context menu. The app opens `/debug` on its local helper port. The bundled page is also available with the helper running on its own.

## Data sources

- `/health` returns the process ID, capture state, build metadata and status of local logs and request tracing. The `detector` field is null when no intent model is configured, including when the helper runs on its own. An app-hosted helper can report the configured agent and model.
- `/api/trace` returns a snapshot. The live diagnostics request can supply the last cursor to wait for changes. The helper periodically returns even if nothing changed. Live speech diagnostics show the model, buffered audio, capture duration and transcript updates. Older runs can still show reconnect and audio recovery statistics.
- The run index and event pages read local request journals. Missing files and read failures should be visible.

## Verification

Use a separate data root, compare the process ID and [build manifest](../../contracts/build-source.md), then quit and verify the helper releases its port. Treat diagnostics as private. [Runtime logs](logging.md) · [Request logging](../../guides/usage.md#request-logging)
