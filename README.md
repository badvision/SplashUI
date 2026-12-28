# SplashUI

A menu-bar UI + lifecycle manager for running [Splash](https://github.com/incoai/splash) —
Inco AI's local inference engine for Apple silicon — as a **standalone service**.

<img width="515" height="895" alt="image" src="https://github.com/user-attachments/assets/f2f76cd3-1932-48d4-8634-c612b21463df" />

You get:

- An OpenAI-compatible API on `127.0.0.1:8123` serving Qwen3.8-27B (Splash-tuned, with
  DFlash-2 speculative decoding)
- A menu-bar app (SplashUI) that owns the engine's lifecycle and shows a live telemetry
  panel: decode rate, TTFT, ITL, KV cache, ANE split, SSD prefix cache, system memory/swap, and a
  per-request log — every counter has hover help
- LCARS-style console: elbow framing, numbered rails in the classic LCARS palette
  (orange, lilac, ice blue, honey), condensed readouts, and segmented meters — local
  macOS fonts only, no web font downloads

## Requirements

- Apple silicon (arm64), macOS 14 or newer
- ~16 GB of disk for the model (installed to `~/SplashUI/models`)
- 32 GB+ unified memory recommended (the engine holds weights + KV in RAM)
- Xcode Command Line Tools (`xcode-select --install`) for building the UI

The engine itself and the model are fetched by `install.sh` — this repo contains only
the UI + lifecycle scripts.

## Quick start

```sh
./install.sh   # engine release (pinned, sha256-verified) + model; idempotent
./build.sh     # builds build/SplashUI.app
./start.sh     # starts the engine server, then the menu-bar UI (adopts it)
```

Click the menu-bar icon to show/hide live status. Right-click it for **Open Status**,
**Settings…**, or **Quit SplashUI**. The status screen's upper-right hamburger also
opens the separate Settings screen; its **STATUS** cap returns to telemetry.
Settings scrolls internally, with the shared restart control always reachable.
`./stop.sh` tears everything down.

## Using the API

```sh
curl http://127.0.0.1:8123/v1/chat/completions \
  -H "x-api-key: splash-standalone-1" -H "Content-Type: application/json" \
  -d '{"model":"mlx-community/Qwen3.8-27B-4bit","stream":true,"messages":[{"role":"user","content":"hi"}]}'
```

Point any OpenAI-compatible client at `http://127.0.0.1:8123/v1` with the key above.

## Configuration

The menu-bar app (`build/SplashUI.app`) reads all engine/model/profile configuration from
**`config.json`** — its in-app Settings surface (panel section 06) owns the values. The file
lives at `~/Library/Application Support/SplashUI/config.json` (created with documented defaults
on first run) and is the single source of truth. The app reads no environment variables — the
pre-panel `SPLASH_*` env vars are deprecated and no longer have any effect on the app.

Profiles expose the resolved runtime's startup options in GENERAL / MODEL / MEMORY / API
tabs. GENERAL holds profile identity, compute settings and launch preview; MEMORY also
contains cache settings. Unsupported flags stay hidden without deleting saved values.
Every change auto-saves after debounced validation; unsupported combinations remain
saveable with warnings. Settings expands to 820px while status stays 520px, using one
shared header and one-row footer. Existing common model folders are discovered automatically;
nonexistent folders are omitted, and manual additions must point to real directories.
ACTIVATE PROFILE atomically commits the whole draft and stamps that profile's last-used
time. It does **not** restart the engine: a restart-required prompt shows the current
in-flight request count, and **CONFIRM RESTART** explicitly applies the changed plan.
The shared **RESTART** footer button flashes while changes await restart and opens this prompt. Reverting to the running plan
clears it without restarting. Port and the masked API key remain global-only.

If the engine fails to start, SplashUI stays open and shows an error modal with
the engine's output and exit status. Choose **Open Settings**, correct the configuration,
and press **Start** to try again. A spawned process is not considered ready until the
engine reports readiness; a failed restart also keeps settings available.
Startup failures remain stopped until an explicit Start/Restart; dismissing the
error never retries. **Copy to Clipboard** copies the complete error through the
native pasteboard bridge. AUTO first checks the selected repo id against the local
Hub cache, regardless of its original library. On 1.5.0+, an available GGUF/MLX
model directory is prepared directly with `--model-dir`; AUTO stays on the newest
Homebrew launcher instead of switching to the old module kit. One-level folder
names are served as `local/<name>` because the launcher requires an OWNER/REPO
API ID even when it reads a local path. Legacy Splash packages still need the
module-form engine. A selected Hub ID without a directory retains the by-ID path.
The profile's `offline` option controls the launcher's offline flag: unset means
on for a local-folder source and off for a Hub source. Local preparation never
contacts the Hub for its target **or its draft**: the family's DFlash2 draft
must already be cached, or `draft_model` must point to a local draft directory.
In local-dir mode `revision` is invalid. The optional `mmproj` MODEL setting
names a separate GGUF vision projector and cannot be combined with
`language_only`; one projector beside a local GGUF is selected automatically.
With several projectors, choose one explicitly (or serve text only). Missing
files surface the engine's recoverable startup error. For indexed checkpoints
with nested vision shards, 1.5.0's local preparer still rejects shard
filenames containing `/`. SplashUI retains the compatible by-ID route for
nested shards and cached GGUF models with ambiguous projectors. Only the
nested-shard case needs an app-owned flat cache: its index is rewritten and
weights, metadata, and the cached draft are linked without modifying the
original Hub cache or Homebrew keg. Older launchers retain their existing
cached GGUF and offline routes.

`./install.sh` still reads a couple of its own vars for the one-shot install (it predates the
panel and is unaffected). `start.sh` no longer exports any of them — it launches its own engine
directly from a fixed argv (see "How it works"); the menu-bar app ignores env and reads
`config.json`.

The environment variables formerly documented here are retired. Each one maps to a
`config.json` setting (edit these in the panel's Settings section, or in the file directly):

| Retired env var        | config.json replacement                                                                 |
|------------------------|-----------------------------------------------------------------------------------------|
| `SPLASH_KIT_DIR`       | `globals.engine.manual_path` (with `globals.engine.mode: "manual"`)                     |
| `SPLASHUI_HOME`        | retired — AUTO discovers installed Homebrew versions, not an assumed SplashUI kit      |
| `SPLASH_VERSION`       | not user-facing — version read from the installed kit's `release.json`                  |
| `SPLASH_PORT`          | `globals.port`                                                                          |
| `SPLASH_KEY`           | `globals.api_key`                                                                       |
| `SPLASH_MODEL_ROOT`    | `globals.model_folders` plus the active profile's `model` choice (`profiles[].model`)   |
| `SPLASH_MAX_CACHE_DISK`| profile option `max_cache_disk`                                                         |
| `SPLASH_IDLE_RELEASE`  | profile option `idle_release`                                                           |
| `SPLASH_ANE`           | profile option `ane` (default on)                                                       |

## How it works

- `start.sh` is a **full reset**: it stops any UI + server on the port, starts a fresh
  server (timestamped log, `/tmp/splashui.log` symlink), waits for `ready`, then launches
  the app, which **adopts** the running server (the panel marks it "external").
- The engine is an "engine kit" — a directory holding `engine/splash`, a bundled
  `python`, and the `server` package. Both the release tarball's kit dir and a Homebrew
  keg's `libexec/` are exactly that. The launch contract is keyed to the kit's on-disk
  `release.json` version:
  - **1.3.0-style** (tarball install): runs the bundled python in module form
    (`-m server.server <model-dir> --tokenizer <model-dir> --binary ./engine/splash`)
    and passes the **on-disk model dir positionally**, so an already-installed model is
    reused — never re-downloaded. A model dir is required; without one the UI names the
    locations it tried.
  - **1.3.1–1.4.x** (Homebrew launcher): runs `install/launcher.py serve --model
    <owner/repo>` and downloads or uses the cached model by id. It cannot
    prepare a model from an arbitrary local directory.
  - **1.5.0**: uses the same by-ID launch for ID-only selections and the
    launcher’s `--model-dir <path>` for selected local GGUF/MLX directories.
    `--model` names the model exposed by the API; local directories do not need
    a matching Hub repository. A separate `--mmproj <file>` is available in
    the profile’s MODEL settings for GGUF vision. 1.3.0 Splash packages are
    still incompatible with the launcher.
  - **1.6.1**: adds one launcher flag, `--activations` (auto | bf16, default
    auto), exposed as a per-profile option next to the other request settings;
    the default is omitted from the argv. It also carries the kit's
    `install/families.py` `option_report`, hand-authored into the contract as
    per-family facts: the planner drops any unusable flag the selected model's
    family cannot use (e.g. Flint: `--state-format`, `--language-only`, ...)
    even when the profile sets it, and validates `--max-context` against the
    family's `max_context_tokens` ceiling (262144 for Flint, 1010000 for the
    Qwen families) instead of the flat 1010000 YaRN bound. The settings UI
    hides the gated option controls for the selected profile (hidden, not
    disabled, the version-gating pattern). Older contracts and unresolved
    families keep the flat ceiling and no gating. The 1.6.1 `serve_options.py`
    `EngineArgument`/`engine_argv` pass-through and its `SamplingDefaults`
    request defaults are server-side only: the app builds no argv for them and
    gives them no settings surface.
  - **1.7.0**: adds three launcher flags over 1.6.1, each a per-profile option:
    `--cached-states` (int8 | exact, default int8 — the recurrent state storage
    of cached states, memory tab; unusable for Flint, which has no recurrent
    state, per the keg's `option_report`), `--reasoning-effort` (none | minimal
    | low | medium | high | xhigh | max, no default — it forces the effort of
    **every** request, unlike `--default-reasoning-effort` which covers only
    requests that set none) and `--chat-template-file` (a Jinja template path,
    unset = the model's own; rendered for every request, read once at startup).
    The engine's `check_serve_arguments` now hard-errors when **both**
    `--reasoning-effort` and `--default-reasoning-effort` are passed, so the
    app enforces the exclusivity: when a profile sets the forced effort, the
    per-request default is dropped from the argv with a warning (warn, never
    block — the same treatment as the per-family and `requires` drops).
    `--verify-rows` loses its `needs=experts` gate and is now usable by all
    five families (it is no longer in Qwen3.8-27B's unusable list). `families.py`
    is otherwise byte-identical to 1.6.1's. Reviewed and **not** adopted:
    `--host` additionally accepts `unix:PATH` (a UNIX socket bind) — the app
    polls the engine over HTTP on 127.0.0.1:port for its telemetry, so it
    continues to emit only the IP form and offers no socket option.
  - **1.7.1**: adds three launcher flags over 1.7.0:
    `--sampling-default NAME=VALUE` (repeatable; per-profile API option,
    rendered as a comma-separated append field in the API tab — each entry is
    validated with the engine's own request-field rules: the 7 sampling names,
    `top_k` an integer >= -1, numbers inside their `request_fields.py` ranges
    with `top_p`/`repetition_penalty` strictly positive), `--max-concurrent-requests`
    (1–8, default 4; per-profile, requests group) and `--recalibrate-ane`
    (per-profile boolean toggle in the Compute tab; re-runs the ANE long-
    sequence calibration at startup instead of reusing the kept one). The
    engine's `check_serve_arguments` hard-errors `--recalibrate-ane` together
    with `--disable-ane`, so `buildArgv` enforces that exclusivity: a profile
    that turns ANE off drops the flag with a warning (warn, never block — the
    same treatment as the other cross-checks). `install/families.py` is
    byte-identical to 1.7.0's, but its executed `option_report` adds
    `--recalibrate-ane` to the unusable list of every family without
    `dense_ffn` (all except Qwen3.8-27B), hand-authored into the 1.7.1
    contract; the panel hides the control for the selected profile, and a
    family-usable flag is dropped from the argv with a warning when set.
    Reviewed and **not** adopted: none — all three new flags are adopted.
  - **1.7.2**: no new launcher flags — the shared table is 1.7.1's (the real
    keg's `serve_options.py` differs by two `needs=` renames and help text
    only: `--thinking-token-budget` / `--thinking-end-text` now gate on the
    `prompt_switches_reasoning` family fact — the effort *turning* the
    model's reasoning on and off — instead of `reasoning_switch`). The
    family table gains a sixth family, **Inkling-2-Mini** (`incoai/
    Inkling-2-Mini-DFlash2` draft; config.json `model_type`
    `inkling2_loop`, verified against the real
    `thinkingmachines/Inkling-2-Mini` config.json): in 1.7.2 its vision
    tower is not served, it has no recurrent state, and its prompt tells
    the model the effort without switching the reasoning, so the executed
    `option_report` (hand-authored into the contract) makes
    `--thinking-token-budget`, `--thinking-end-text`, `--max-image-pixels`
    and `--language-only` unusable for it — while `--reasoning-effort` /
    `--default-reasoning-effort` stay usable, the one behavior the rename
    changes for any family. The settings panel hides the gated controls
    for the selected profile as before, and a set-but-unusable flag is
    dropped from the argv with a warning.
  - **1.7.3**: no new launcher flags — the shared table is 1.7.2's (the real
    keg's `serve_options.py` differs by a help string only). The executed
    `option_report` (hand-authored into the contract) is unchanged for the
    five established families; **Inkling-2-Mini** gets its vision tower
    (projectors serve beside the GGUF/MLX checkpoints, with a text-only
    fallback for conversions without one), so `--max-image-pixels` and
    `--language-only` leave its unusable list — the panel shows them for it
    again, and a set flag emits as usual. The profile tabs also change: a
    new **VISION** tab owns the image/vision options (the image cap, the
    language-only switch, and the `--mmproj` projector path), and the chat
    template + reasoning-effort pair move to the **MODEL** tab — the API tab
    keeps the request, sampling, and served-name options.
  - **1.7.4**: adds two launcher flags over 1.7.3. `--weights`
    (choices `original|auto`, default `original`: the model's files load as
    stored; `auto` loads the BF16/F16 projections, experts and output head in
    the engine-picked form, about half the memory — how 1.7.3 loaded a
    checkpoint) lands in the **MEMORY** tab, and `--shutdown-timeout`
    (a duration of at most 15s, or `0`/`off`, default `5`: on a stop the
    running requests get to finish while new and waiting ones get 503) lands
    in the **API** tab. The static engine default of `--activations` is
    gone — the default is now PER-FAMILY (the engine's family facts:
    Inkling-2 `bf16`, every other model `auto`), carried by the contract per
    family (`FamilyOptionFacts.defaultActivations`, from the executed
    `option_report`): a launch omits the profile value only against *that
    family's* default (an explicit `auto` on a `bf16` family is emitted, or
    the engine would silently run bf16), and the panel shows the family's
    default as the unset display. `--kv-window-trim` is gone from the 1.7.4
    CLI (the app never emitted it). All six families' unusable lists and
    context windows are unchanged from 1.7.3 (the `families.py` diff is the
    new `activations`/`sampling` report keys and comments only).
  - **1.7.5**: adds one launcher flag over 1.7.4. `--cache-history-spacing`
    (a token count from 4K up with a K/M suffix, default 8K: how far apart
    the SSD cache writes the points of a conversation's earlier turns once
    it goes on — a turn regenerated or edited there recomputes from the
    nearest point written, so a smaller spacing recomputes less and writes
    more) lands in the **CACHE** tab as a free-form token count, disabled
    while the SSD cache (`--max-cache-disk`) is off — the engine's
    `check_serve_arguments` hard-errors a non-default spacing with the SSD
    cache off, so the app carries it as a `requires` and drops the flag with
    a warning rather than letting the engine refuse the start. The app
    accepts the plain-count form at save time (as `--max-context` does); the
    4K..ceiling range and the K/M suffix are the engine's own start-time
    backstop. `install/families.py` is byte-identical to 1.7.4's — the
    release's new model, Ternary Bonsai 2.5 27B, serves as its
    Qwen3.8-27B-family cousin, so it needs no new family, and the executed
    `option_report` is 1.7.4's byte-for-byte. Reviewed and **not** adopted:
    `SPLASH_DATA_DIR` (moves where the engine stores installed models) —
    the app reads no `SPLASH_*` environment variables (config.json is the
    single source of configuration).
  - **1.7.6**: no new launcher flags — the shared table is 1.7.5's (the real
    keg's `serve_options.py` differs by a ceiling rename and help text only:
    `MAX_YARN_CONTEXT_TOKENS` 1010000 becomes `MAX_CONTEXT_TOKENS` 1048576,
    so `--max-context` and `--cache-history-spacing` take up to 1,048,576
    tokens). The family table gains a seventh family, **Qwen4-35B-A3B**
    (RadixArk's causal DFlash2 draft; config.json `model_type` `qwen4_moe`,
    verified against `Qwen/Qwen4-35B-A3B` and both MLX conversion repos on
    the Hub — the flat `qwen4_exp` value stays Qwen3.8-Flash-Next's; GGUF
    repos carry no config.json, so a GGUF target is decided by the engine as
    for every other GGUF model). Its executed `option_report` facts: a
    block-sparse family (it keeps `--ple-memory` and `--sparse-kv-memory`),
    no ANE pair, a native 1,048,576-token window with no YaRN past it, and
    an engine-default `--activations` of `bf16` (as Inkling-2's — an
    explicit `auto` is emitted, a set `bf16` omitted). The per-family
    `--max-context` ceiling carries the new maximum: Qwen4-35B-A3B plans to
    1048576, the 1.7.5-era families keep their own 1010000 windows. Its
    Qwen4 chat template takes `xhigh|high|low|off` alone; the engine
    renders the other efforts onto that set server-side, so the app's
    7-way effort choices ride through unchanged.
  - **1.7.7**: adds one launcher flag over 1.7.6. `--loop-adapter`
    (requests; a folder holding `loop_adapter_mlx.json` and
    `.safetensors`, as Looped-Qwen4-35B-A3B ships them) runs the loop it
    names over a **Qwen4-35B-A3B** target — its middle layers two or three
    times a token, with the KV and state of each pass — and lands in the
    **API** tab as a free-form folder path, contract-driven with zero
    hand-built controls. The engine's own parser validates the folder at
    start (and refuses an adapter on a non-Qwen4 target: "a loop adapter
    runs on a Qwen4 target alone"), so the app carries no hand-built
    validation — a bad folder fails the start recoverably, like any other
    invalid launch setting (and a GGUF target carries no config.json, so
    the family is unknown at plan time anyway). `install/families.py` is
    byte-identical to 1.7.6's — no new family — and the executed
    `option_report` is 1.7.6's byte-for-byte. The file's other change is
    the reasoning-effort parser accepting `off` as an alias of `none`
    (`named_effort` — the Qwen4 template's name for it); the app's
    7-way effort choices are unchanged and never emit `off`.
  - **1.7.8**: adds one launcher flag over 1.7.7. `--strict-thinking`
    (api; store_true, default off, env `SPLASH_STRICT_THINKING`) — the
    release's "finish thinking": while a request's thinking is open, never
    end its output on a stop token (some reasoning models end a turn inside
    their thinking, which leaves an answer of reasoning alone) — and lands
    in the **API** tab as an ON/OFF toggle, contract-driven with zero
    hand-built controls, emitted only when set. The engine gates it on the
    `prompt_switches_reasoning` family fact, so 1.7.8's executed
    `option_report` makes it unusable for **Flint** and **Inkling-2-Mini**
    (their chat formats tell the model the effort without switching the
    reasoning) and the plan drops it there with a warning.
    `--loop-adapter` gains a Hub-repository form (`OWNER/REPO:FOLDER`, e.g.
    `sliderforthewin/Looped-Qwen4-35B-A3B:mlx/default_t2` — the launcher
    downloads it into the Hub cache and serves it as a local folder) beside
    the local-folder form, and `needs=loops`: only **Qwen4-35B-A3B** runs
    looped passes, so the report lists it unusable for every other family
    (the contract carries the executed lists). `install/families.py` adds
    no family — its diff is the new `loops` fact, True for Qwen4-35B-A3B
    alone. Nothing else on the new CLI surface to adopt (the rest of the
    release is the concurrent-Inkling crash fix, chat/streaming fixes, and
    download/serving reliability).
  - **1.8.2**: `--strict-thinking` becomes a mode value (`auto`/`on`/`off`,
    default `off`) instead of a bare flag; `--ple-file-cache` gains `auto`
    and defaults to it; and the new `--gpu-share` (whole percent 50–100,
    default 100) throttles the GPU's duty cycle. Family registry, model_type
    rules and per-family facts are 1.8.0's — the executed 1.8.2
    `option_report` is byte-identical, and the `families.py` diff is
    install-side only.
  - **1.9.1**: adds one launcher flag over 1.9.0 and one KV format.
    `--expert-file-cache` (memory; `off|on`, default off) keeps the reads of
    streamed experts a decode step waits for in the macOS file cache while
    memory pressure is normal — reclaimable file pages outside `--max-memory`,
    so a repeated expert read is not an SSD read. `--kv-format` gains
    `q4_gs32_zpf16`, offered for **Muse-Glimmer-1.5-30B** alone (its sliding
    windows stay bf16). `families.py` is byte-identical to 1.9.0's; the
    executed `option_report` adds `--expert-file-cache` to Qwen3.8-27B's and
    Muse's unusable lists and `q4_gs32_zpf16` to Muse's `kv_formats` — the
    other six families' facts are 1.9.0's byte-for-byte.
  - **1.9.2**: no new flags — the option table is 1.9.1's shape (the diff is
    help text only: `--activations` and `--verify-rows` reworded, and
    `--thinking-end-text`/`--thinking-token-budget` drop `needs=thinking_budget`,
    which never gated them in any family's unusable list). The executed
    `option_report` flips two families' `--activations` default `bf16` → `auto`
    — **Muse-Glimmer-1.5-30B** and **Qwen4-35B-A3B** (Inkling-2-Mini stays
    `bf16`) — and adds a per-family `tower_sources` fact the app does not
    consume yet.
  - **1.9.3**: adds the **Mistral 5 Nano** family **NemoChonk-Nano-95B-A7B**
    (draft `tlwu/NemoChonk-Nano-95B-A7B-DFlash2`; `model_type` rule
    `mistral_large5`, verified against the real Hub config). No new flags —
    the option table is 1.9.2's shape (help-text-only diff, plus the
    `needs=` rename `ple_table` → `streamed_table`, which never gated either
    option). The executed `option_report` adds a `min_p` key to every
    family's published sampling (the engine applies it; the contract carries
    no sampling).
  - **1.9.0**: adds one launcher flag over 1.8.2. `--decode-gap`
    (requests; whole milliseconds 1 to the engine's loop-stall budget,
    default 500) — the longest a prompt's prefill may run at once while
    other requests decode; lower keeps their output smoother and slows
    that prompt. `--queue-size` now defaults `auto` (twice
    `--max-concurrent-requests`, at least 32) instead of 32, and
    `--max-concurrent-requests` rises 8 → 64. A new family,
    **Muse-Glimmer-1.5-30B**, joins the registry (the GGUF
    `meta-models/Muse-Glimmer-1.5-30B-GGUF:INT4-Q4_K`, draft
    `meta-models/Muse-Glimmer-1.5-30B-assistant`; `model_type`
    `muse_glimmer`, verified against the real Hub `config.json`; `bf16`
    activations by default, 1M-token context, image and video). The other
    seven families' facts are 1.8.0's — the executed 1.9.0
    `option_report` is byte-for-byte theirs.
  - **1.8.0**: adds the opt-in **MEMORY** setting `--ple-file-cache on|off`
    (default off). It lets streamed **MLX PLE** tables use the macOS file cache
    outside `--max-memory`; it does **not** change GGUF reads. The control is
    hidden for families without PLE. `--kv-format` gains `nvfp4`, offered only
    for **Qwen4-35B-A3B** when its family is known; other families and older
    engines refuse an unsupported selection before launch. The default remains
    `int8`. **Flint** and **Inkling-2-Mini** now support `--thinking-token-budget`
    and `--thinking-end-text`, while `--strict-thinking` stays unavailable for
    both. Qwen4's default draft becomes `incoai/Qwen4-35B-A3B-DFlash2`; offline
    starts can still reuse the cached `RadixArk/Qwen4-35B-A3B-Dflash2` draft,
    including through the app's isolated flat cache. Its unset activations remain
    `bf16`, and an explicit `auto` is passed through. There are no new families.
    The engine also updates Qwen3.5-122B-A10B's request-default temperature to
    `0.6`; the app leaves sampling defaults to the engine unless the profile sets
    an override. No new environment override is adopted.
  AUTO selects the highest valid installed Homebrew Splash version (numeric
  ordering across Apple-silicon and Intel prefixes). Only models the launcher
  cannot prepare, such as a legacy Splash package, use the module-kit fallback.
  MANUAL uses exactly the chosen kit and refuses incompatible model formats.
- The app polls `/status` (1 s) and `/metrics` (1 s) and renders the panel in a
  WKWebView. The decode readout is the *committed* output rate: counter delta divided by
  the real elapsed time between samples. DFlash-2 draft tokens that fail verification do
  not count, so it matches the per-request tok/s in the completion log.
  no `Request` log line. Prefill shows a percentage of the request's uncached tail plus a
  completion ETA (`~12 s`) autoregressed from the prefill rate — the live per-prefill
  sample, falling back to the 15 s latch, then the engine's session prefill rate — so it
  climbs from the start even on a warm idle engine; tok/s stays a separate live readout.
  The tray/pill read `NN%` once a percentage is available. The last prefill sample is
  held for up to 15 s after prefill ends.
- Recent request rows prefer an explicit log id; otherwise a single app-side sequence,
  seeded once from the engine's terminal counters, numbers both Done and Cancelled rows.
  These display ids are unique across terminal kinds and do not depend on status/log
  timing. Engine footprint is OS process RSS (`ps`, KiB converted to bytes), distinct
  from Eng mem, which is the engine's own memory accounting.
- The engine port is the ground truth: the app only *launches* a server when the port is
  not actually serving, and only treats it as *gone* when the port stops answering.
- No launchd persistence: quit the app and supervision goes with it (the server keeps
  serving). `start.sh` is the canonical way back.

## Upgrading the engine

Upgrade with `brew upgrade splash`; AUTO then selects the newest installed
keg. The app reads the keg's `release.json` and applies the exact
hand-authored launch contract for that version — what each contract adds is
listed in the kit description above. A version without an authored contract
runs on the latest authored one with a visible `FALLBACK MAPPING` indicator
(the launch still proceeds).

- Engine settings apply only after an explicitly confirmed restart; the app
  prompts with the in-flight request count and never restarts on its own.
- Reviewed and **not** adopted: `unix:PATH` for `--host` (new in 1.7.0) — the
  app polls the engine over HTTP on 127.0.0.1:port, so it keeps emitting only
  the IP bind and offers no socket option.
- `start.sh` remains the separate legacy 1.3.0 full-reset script; it does not
  select the Homebrew keg.
- The per-version contract diffs (truth-file byte-identity, executed
  `option_report` provenance, family-rule verification) live in the
  `contractXXX` comments in `Sources/ui_logic.swift` and the release commits.

## License

MIT (this UI + scripts). The Splash engine is Apache-2.0 ([incoai/splash](https://github.com/incoai/splash));
the model is Inco AI's, distributed on Hugging Face under its own license.
