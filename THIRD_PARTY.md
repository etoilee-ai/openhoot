# Sources and third-party notices

The [MIT License](LICENSE) covers OpenHoot’s code and documentation, including the code inherited from Catch and the Qwen streaming transcription patch. OpenHoot retains the original authorship and upstream copyright notices. Dependencies, downloadable models, fonts and artwork have their own terms.

## Project history

OpenHoot was extracted from Catch’s `island-demo/` directory at commit `73cf839386414d13d8263402c62cea2e395183cf`. The extraction preserved that directory’s three commits and their authors. OpenHoot builds independently of Catch.

The [Qwen streaming patch](packages/core/native/QwenASR/) comes from `Vincent0700/voice-kit` at commit `1e64a157dbf21dd23df68426241a88d776626175`. The [transcription build script](scripts/lib/prepare-transcribe.cmake) records its origin and how the build applies it.

The [HTML result renderer](packages/desktop/src/OpenHootPageRendering/) and [offline tests](tests/OpenHootPageTests/) derive from the owner-supplied GenerativeUI SDK, revision `4bcfcb67596702a75fc96884df1dfc2357c63cb0` (2026-11-12). The original import record identifies `SDK/Sources/GenerativeUI` as the source. The Mac app uses the renderer to display saved HTML. The Tailwind browser resource has its own notice below.

## Mac app

The [packaging script](packages/desktop/scripts/build.sh) copies the project license, Swift dependency licenses and inference engine notices into `OpenHoot.app/Contents/Resources/licenses/`. Resource bundles carry notices for the assets they include.

| Component | Use and notices |
| --- | --- |
| SwiftNIO, Swift Atomics, Swift Collections and Swift System | Local app-to-helper communication and supporting libraries. [Package.resolved](Package.resolved) records the exact versions and revisions. |
| [Sparkle 2.10.1](https://github.com/sparkle-project/Sparkle/tree/2.10.1) | The Mac app uses Sparkle for signed updates. The release workflow uses its archive signer and binary patch tools. [License and included notices](https://github.com/sparkle-project/Sparkle/blob/2.10.1/LICENSE) |
| apple-like-waves | SpectrumCore and SpectrumUI draw the audio waveform. The app includes the pinned [MIT License](https://github.com/kmgcc/apple-like-waves/blob/41ecd8592200d93e087ec70d65f32902d63b4520/LICENSE). |
| [transcribe.cpp](https://github.com/handy-computer/transcribe.cpp) | Local speech recognition. The [build script](scripts/lib/prepare-transcribe.cmake) verifies the archive digest and includes the MIT License and upstream third-party notices. |
| [llama.cpp](https://github.com/ggml-org/llama.cpp) | Local text polishing. The [build script](scripts/lib/prepare-polish.cmake) verifies the archive digest and includes licenses for llama.cpp, JSON for Modern C++ and cpp-httplib. |
| [Vercel agent-desktop 1.4.1](https://github.com/vercel-labs/agent-desktop/releases/tag/v1.4.1) | Skydive controls Mac apps through the native CLI and its macOS helper. The [build script](scripts/lib/prepare-agent-desktop.cmake) verifies the archive for each architecture. Both executables ship with the [Apache License 2.0](packages/desktop/app/Resources/agent-desktop-LICENSE.txt). |
| Silero VAD | The bundled voice activity detector identifies speech in audio. [Silero Team MIT License](packages/core/src/OpenHootKit/Resources/Silero-LICENSE.txt) |
| Tailwind CSS browser build | The desktop result renderer uses a [pinned browser asset](packages/desktop/src/OpenHootPageRendering/Resources/tailwind-version.json). [Tailwind Labs MIT License](packages/desktop/src/OpenHootPageRendering/Resources/TAILWIND-LICENSE.txt) |

## Model files

OpenHoot distributes unmodified speech and polish model files through the [OpenHoot model bucket on Hugging Face](https://huggingface.co/buckets/OpenHoot/models). Each model keeps its own license. See the license and attribution files alongside the weights for each revision.

The [speech catalog](packages/core/src/OpenHootModelLibrary/models.json) and [polish catalog](packages/core/src/OpenHootModelLibrary/polish.json) identify the original publishers in `repository`. OpenHoot uses that identifier to find existing files in the local Hugging Face cache. For entries marked `isDownloadable`, the bucket stores each file under `<family ID>/<revision>/<filename>`. The [variant list](packages/core/src/OpenHootModelLibrary/variants.json) records filenames, sizes, SHA-256 hashes and any revision override.

| Recommended models | Speech recognition | Text polishing |
| --- | --- | --- |
| English | [Parakeet Unified English 0.6B](https://huggingface.co/buckets/OpenHoot/models/tree/parakeet-unified-en-0.6b-gguf) | [S1-mini by Superwhisper](https://huggingface.co/buckets/OpenHoot/models/tree/s1-mini) |
| Chinese | [Qwen3-ASR 0.6B](https://huggingface.co/buckets/OpenHoot/models/tree/qwen3-asr-0.6b-gguf) | [Utter Dictation Polish](https://huggingface.co/buckets/OpenHoot/models/tree/utter-polish-0.6b) |

The bucket excludes [five speech models](docs/guides/usage.md#reuse-installed-models) that OpenHoot can use only from existing installations or the local Hugging Face cache.

## Website fonts

The website serves the following fonts under the SIL Open Font License 1.1. Their authors retain copyright. Each link opens the corresponding license text.

- [Poppins](packages/website/public/fonts/Poppins-OFL.txt)
- [Geist and Geist Mono](packages/website/public/fonts/OFL.txt)
- [Instrument Serif](packages/website/public/fonts/Instrument-Serif-OFL.txt)
- [Bricolage Grotesque](packages/website/public/fonts/Bricolage-Grotesque-OFL.txt)

## Artwork and brand assets

The maintainers confirmed the following distribution scope.

### Website artwork

The [two wallpapers](packages/website/public/hero/) and [OpenHoot owl](assets/brand/svg/mark.svg) may be published with the source and displayed on the website and its built copies. The owl also appears in the [home screen icon](packages/website/app/apple-icon.tsx) and [link preview](packages/website/app/opengraph-image.tsx).

### Mac icons

The default icons may be published with the source and distributed with builds of the app that use them. [Stable builds](assets/brand/AppIcon-Stable.icns) use a white owl on a near-black background. [Preview and development builds](assets/brand/AppIcon-Preview.icns) add a red Preview badge.

Including these assets does not imply that OpenHoot published or endorsed a build. For original attribution or separate use in another product or brand, [contact the maintainers](mailto:contact@openhoot.ai) to confirm the applicable rights.
