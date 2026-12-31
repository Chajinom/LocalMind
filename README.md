# LocalMind

**[Versión en español](README.es.md)**

LocalMind is a native macOS, local-first, agentic AI workspace for Apple Silicon. It is written in Swift 6 and SwiftUI, uses `llama.cpp` through a private UNIX socket, and keeps chats, memories, embeddings and agent activity on your Mac by default.

> **Status: public alpha / engineering lab.** LocalMind is not a finished product and it is not a drop-in replacement for a cloud coding agent. The repository is published so others can inspect the architecture, reproduce the benchmarks, test the app and contribute. Expect rough edges.

## Why this project is interesting

Most local-model demos measure chat quality or synthetic benchmark scores. LocalMind tries something harder: putting small local models inside a real agent harness that can inspect repositories, edit files, run compiler checks and recover from mistakes on a real 16 GB Apple Silicon Mac.

The public repository includes both the app and the evidence gathered so far:

- a native macOS app with local chat, memory, RAG, model management and agent tools;
- a zero-trust agent harness with tool-call repair, approval boundaries and verification reminders;
- a reproducible SwiftPM coding benchmark (`benchmarks/reto-b-swiftpm`);
- raw benchmark reports, final diffs and a hidden audit showing where the winning model still fails;
- practical notes on Gemma, Ministral and MiniCPM5 on memory-constrained Apple Silicon.

## Important safety warning

LocalMind can read files, edit projects, run shell commands and interact with macOS applications when the user enables those capabilities. This is powerful and inherently risky.

Before using agent mode:

- use a disposable test workspace first;
- keep Code Workshop Autopilot off unless you understand what it does;
- review permission prompts carefully;
- never point the agent at the only copy of important work;
- keep backups or use git;
- do not put API keys or secrets in files the agent is asked to inspect.

The optional OpenRouter integration is cloud-based and remains inactive until an API key is configured. Local models run locally, but any web/search/cloud tool you explicitly use can send data off the machine.

## Current feature set

- SwiftUI macOS app, no Electron, Python runtime or Docker requirement.
- Local inference through `llama.cpp` on a private UNIX socket, not localhost TCP.
- Automatic hardware-aware context sizing and memory-pressure-aware engine fitting.
- GGUF discovery/import with zero-copy scanning of Ollama/LM Studio-style directories.
- Local memory system with lexical/vector retrieval and optional neural embeddings.
- Chat, research tools, document reading, local knowledge workflows and memory browser.
- Code Workshop with repository map, file reading/editing, compiler verification and explicit MiniCPM coding mode.
- Optional OpenRouter cloud models with per-session cost accounting.
- Experimental Living Responses: trusted local SwiftUI components can accompany answers, starting with a live clock card and a native news digest fed by live RSS headlines.
- Experimental macOS integrations for Mail, Calendar, Reminders, Notes, Shortcuts and desktop awareness.

## Hardware expectations

The main development machine was a 16 GB Apple Silicon Mac. That constraint shapes the project.

Recommended starting points:

| Use case | Model | Approx. weights | Notes |
|---|---|---:|---|
| General chat/research | Gemma 4 12B QAT `Q4_0` | 7 GB | Best general-purpose balance tested so far. |
| Coding Workshop | MiniCPM5 15B-A2.5B `Q4_K_M` | 8.5 GB | Fastest successful coding agent in the benchmark. |
| Tool-call discipline experiments | Ministral 3 14B `Q4_K_M` | 8.2 GB | Strong tool discipline, but slower interactively. |

On a 16 GB Mac, do **not** expect to keep Gemma and MiniCPM loaded simultaneously. Their weights alone are roughly 15 GB before KV cache, macOS and application memory. Switch models deliberately.

## Quick start

### Requirements

- macOS 15 or newer on Apple Silicon;
- Xcode with Swift 6 support;
- Homebrew;
- enough disk space for the app plus one or more GGUF models.

Install build tools:

```bash
brew install xcodegen llama.cpp
```

### Build the core package

```bash
git clone https://github.com/Chajinom/LocalMind.git LocalMind
cd LocalMind
swift build --package-path Packages/LocalMindCore
swift test --package-path Packages/LocalMindCore
```

Some tests are live/integration tests and are skipped unless their environment variables are explicitly enabled.

### Build and run the app

```bash
./Scripts/bootstrap-llama-cpp.sh
xcodegen generate
xcodebuild -project LocalMind.xcodeproj \
  -scheme LocalMind \
  -configuration Debug \
  -derivedDataPath .build-app \
  build
open .build-app/Build/Products/Debug/LocalMind.app
```

The app is ad-hoc signed for local development. It is not notarized.

To build a local DMG instead:

```bash
./Scripts/package-dmg.sh
open LocalMind.dmg
```

## Model setup

You can import GGUF files from the app's model hub or place them manually in:

```text
~/Library/Application Support/LocalMind/models/
```

### MiniCPM5 coding model

Recommended file:

```text
openbmb/MiniCPM5-15B-A2.5B-GGUF
MiniCPM5-15B-A2.5B-Q4_K_M.gguf
```

Example manual download:

```bash
mkdir -p "$HOME/Library/Application Support/LocalMind/models"
curl -L --fail \
  -o "$HOME/Library/Application Support/LocalMind/models/MiniCPM5-15B-A2.5B-Q4_K_M.gguf" \
  "https://huggingface.co/openbmb/MiniCPM5-15B-A2.5B-GGUF/resolve/main/MiniCPM5-15B-A2.5B-Q4_K_M.gguf"
```

Reference SHA-256 for the file used in the benchmark:

```text
658e7b698a9ad0a7bd061b9a676a48c5c6acc0cf8bb98e327d6b3c8b306cf523
```

Verify with:

```bash
shasum -a 256 "$HOME/Library/Application Support/LocalMind/models/MiniCPM5-15B-A2.5B-Q4_K_M.gguf"
```

MiniCPM5 requires a modern `llama.cpp` build that recognizes `minicpm5_moe`. LocalMind vendors a companion `llama-server-next` for this family and launches MiniCPM with `--min-p 0`, which was necessary to avoid repetition/degeneration in testing.

### Gemma general model

Recommended starting file:

```text
google/gemma-4-12B-it-qat-q4_0-gguf
gemma-4-12b-it-qat-q4_0.gguf
```

Example manual download:

```bash
mkdir -p "$HOME/Library/Application Support/LocalMind/models"
curl -L --fail \
  -o "$HOME/Library/Application Support/LocalMind/models/gemma-4-12b-it-qat-q4_0.gguf" \
  "https://huggingface.co/google/gemma-4-12B-it-qat-q4_0-gguf/resolve/main/gemma-4-12b-it-qat-q4_0.gguf"
```

Use Gemma for everyday chat, research and multimodal experiments. Use MiniCPM explicitly in the Code Workshop when you want the coding-oriented model. There is no invisible automatic model router yet; model switching is expensive on 16 GB machines.

## Benchmark headline

The key result so far is not “MiniCPM is perfect”. It is more specific and more useful:

> MiniCPM5, in non-thinking mode with `--min-p 0`, 32K context and a 45-iteration cap, became the first tested local model to complete the visible SwiftPM Reto B benchmark: 6/6 tests passing, verified independently, at zero cloud cost.

Measured run:

- duration: 819.6 seconds;
- 40 agent steps;
- 11 `code_verify` calls;
- 13/14 successful edits;
- reported generation speed: 32.1 tok/s;
- total model tokens processed: 560,074, largely because the long agent context was repeatedly reprocessed;
- cloud cost: $0.00.

The hidden audit then found three production-quality edge-case failures:

- failed cache loaders can poison an in-flight key;
- unary plus (`+2`) is not accepted by the generated parser;
- mission scores are not recomputed correctly after TTL expiry.

That is the real lesson: a visible benchmark win is evidence of progress, not proof of production correctness.

See:

- `docs/benchmarks.md`
- `benchmarks/results/minicpm5-reto-b-win-report.md`
- `benchmarks/results/minicpm5-hidden-audit.log`
- `benchmarks/results/minicpm5-reto-b-win.diff`

## Reproduce the SwiftPM benchmark

Copy the pristine broken fixture to a disposable directory:

```bash
BENCH_WS="$(mktemp -d /tmp/localmind-reto-b.XXXXXX)"
cp -R benchmarks/reto-b-swiftpm "$BENCH_WS/reto-b"
swift test --package-path "$BENCH_WS/reto-b"   # expected: the intentional bugs fail
```

Then run the agent benchmark, adjusting the model path:

```bash
PILOT_MIN_P=0 \
PILOT_SERVER_CONTEXT=32768 \
PILOT_MAX_ITERATIONS=45 \
./benchmarks/scripts/run_reto_b_pilot.sh \
  minicpm5 \
  "$BENCH_WS/reto-b" \
  "$HOME/Library/Application Support/LocalMind/models/MiniCPM5-15B-A2.5B-Q4_K_M.gguf"
```

The script starts a temporary `llama-server`, runs the LocalMind agent harness through `swift test`, saves logs under `benchmarks/results/live/`, and cleans up the server process.

Full details and interpretation are in `docs/benchmarks.md`.

## Repository layout

```text
App/                         SwiftUI application target
Packages/LocalMindCore/      modular Swift package
Scripts/                     llama.cpp vendoring and DMG packaging
benchmarks/                  benchmark fixture, scripts and curated results
docs/                        installation, model, security and benchmark guides
project.yml                  XcodeGen source of truth
```

## Contributing

Contributions are welcome, especially in these areas:

- reproducible local-agent benchmarks;
- hidden audits and adversarial tests;
- safer agent permissions and approval UX;
- memory/context compaction;
- model-specific launch profiles;
- Apple Silicon performance measurements.

Read `CONTRIBUTING.md` before opening a pull request. Please do not submit model weights, personal chat logs, private memory databases or secrets.

## License

LocalMind source code is licensed under Apache-2.0. See `LICENSE` and `NOTICE`.

Model weights are **not** included in this repository. Each model remains subject to its own license and terms of use.
