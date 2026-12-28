let fixtureServeOptions193 = #"""
SERVE_OPTIONS = (
    ServeOption(
        "--host",
        "network",
        dict(
            type=parse_host,
            default="127.0.0.1",
            metavar="ADDRESS",
            help="HTTP bind address (default: 127.0.0.1; 0.0.0.0 for all IPv4 "
            "interfaces; unix:PATH for a UNIX socket); clients use an IP "
            "address, localhost or a name given with --allowed-host",
        ),
    ),
    ServeOption(
        "--allowed-host",
        "network",
        dict(
            action="append",
            default=[],
            metavar="HOST",
            help="additional HTTP Host name to accept, e.g. mymac.local; does not "
            "change the bind address (repeatable)",
        ),
    ),
    ServeOption(
        "--allowed-origin",
        "network",
        dict(
            action="append",
            default=[],
            type=parse_allowed_origin,
            metavar="ORIGIN",
            help="origin whose pages may call the API from a browser or webview, "
            "e.g. tauri://localhost; '*' for any (repeatable)",
        ),
        text=_origin_text,
    ),
    ServeOption(
        "--api-key",
        "network",
        dict(
            type=parse_api_key,
            metavar="KEY",
            help="require this key as a bearer token or x-api-key on every route "
            "but the chat page, /health and /ready (default: SPLASH_API_KEY)",
        ),
        environment="SPLASH_API_KEY",
        secret=True,
    ),
    ServeOption(
        "--no-webui",
        "network",
        dict(action="store_true", default=False, help="disable the chat page"),
    ),
    ServeOption(
        "--max-memory",
        "memory",
        dict(
            type=parse_max_memory,
            default=None,
            metavar="SIZE",
            help="Metal memory budget in place of the automatic one, e.g. 28G, up "
            "to the GPU's recommended working set less a margin (default: auto, "
            "which also leaves a tenth of the Mac's memory unwired)",
        ),
        engine=EngineArgument(1, text=_auto_text, required=True),
    ),
    ServeOption(
        "--max-context",
        "memory",
        dict(
            type=parse_max_context,
            default=None,
            metavar="TOKENS",
            help="context token limit, e.g. 100K or 1M (K = 1024 tokens, M = "
            "1000000 tokens), up to the model's limit, at most "
            f"{MAX_CONTEXT_TOKENS}; past its "
            "native window a model with YaRN turns it on, which is static and "
            "changes answers at every length, so pass more than the native "
            "window only when a request needs it (default: auto, the native "
            "window or the most memory holds; a MoE model's experts come "
            "before any context past 64K tokens, so a longer TOKENS than auto "
            "serves reads more of them from the SSD)",
        ),
        engine=EngineArgument(0, text=_auto_text, required=True),
    ),
    ServeOption(
        "--ple-memory",
        "memory",
        dict(
            type=parse_ple_memory,
            default=None,
            metavar="SIZE",
            help="RAM row cache of the PLE n-gram table of a model that has one "
            "(Qwen3.8-Flash-Next, Qwen4-35B-A3B), e.g. 2G, which streams the "
            "rest from the SSD; off loads the whole table, 28.8 GB of "
            "Flash-Next's IQ4_NL GGUF, 11.5 GB of Qwen4-35B-A3B's "
            "(default: auto, a cache of at most the "
            "rows of a 128K-token prompt, less where memory is short); the same "
            "for Mistral 5 Nano's token table, which auto loads where the "
            "experts load and memory is left",
        ),
        engine=EngineArgument("--ple-memory"),
        needs="streamed_table",
    ),
    ServeOption(
        "--ple-file-cache",
        "memory",
        dict(
            choices=("on", "off", "auto"),
            default="auto",
            help="read the streamed PLE table's rows through the macOS file "
            "cache, so that rows read before, by this server or an earlier "
            "one, are copies of their kept pages instead of SSD reads (three "
            "a row of an MLX checkpoint, one of a GGUF): on while macOS "
            "reports normal memory pressure; auto only an MLX checkpoint's "
            "table on a Mac of 48 GB or more, while its file cache is also "
            "above its floor, and as off otherwise; off reads every row "
            "uncached; the pages are outside --max-memory, macOS takes them "
            "back as other file pages, and they are dropped under memory "
            "pressure (default: auto)",
        ),
        engine=EngineArgument("--ple-file-cache"),
        needs="streamed_table",
    ),
    ServeOption(
        "--expert-memory",
        "memory",
        dict(
            type=parse_expert_memory,
            default=None,
            metavar="SIZE",
            help="RAM for the routed experts of a MoE model, e.g. 16G: they "
            "stream through a store of exactly this size, which neither grows "
            "nor gives memory back, and read the other experts from the SSD "
            "when a token routes them; a size that holds every expert, or "
            "off, loads them all (default: auto, which loads them all where "
            "memory holds them, and otherwise gives them what the context "
            "leaves, giving back down to their floor while requests need it; "
            "see streamed experts)",
        ),
        engine=EngineArgument("--expert-memory"),
        needs="experts",
    ),
    ServeOption(
        "--expert-file-cache",
        "memory",
        dict(
            choices=("off", "on"),
            default="off",
            help="whether the reads of streamed experts a decode step waits "
            "for go through the macOS file cache while memory pressure is "
            "normal (default: off): on keeps them as reclaimable file pages "
            "outside --max-memory, up to about the size of the expert files, "
            "so an expert read before is no SSD read, and a read that finds "
            "no page can take longer; see streamed experts",
        ),
        engine=EngineArgument("--expert-file-cache"),
        needs="experts",
    ),
    ServeOption(
        "--sparse-kv-memory",
        "memory",
        dict(
            type=parse_sparse_kv_memory,
            default=None,
            metavar="SIZE",
            help="RAM cache of the KV blocks a block-sparse model (Qwen3.8-"
            "Flash-Next, Qwen4-35B-A3B) reads of requests whose KV is on the SSD, e.g. "
            "1200M; one below its floor is refused (default: auto, the memory the plan "
            "sets aside to read their history)",
        ),
        engine=EngineArgument("--sparse-kv-memory"),
        needs="sparse_kv",
    ),
    ServeOption(
        "--weights",
        "memory",
        dict(
            choices=("original", "auto"),
            default="original",
            help="how a model's weights load (default: original): original loads "
            "every weight as the model's files store it; auto loads the BF16 "
            "and F16 projections, experts and output head in the form the "
            "engine picks, Q8_0 at about half their memory and of the bytes "
            "a token reads, as Splash 1.7.3 loaded a checkpoint's; experts "
            "MXFP8 holds exactly load as MXFP8 under either",
        ),
        engine=EngineArgument("--weights"),
    ),
    ServeOption(
        "--kv-format",
        "memory",
        dict(
            choices=("int8", "bf16", "nvfp4", "q4_gs32_zpf16"),
            default="int8",
            help="target KV cache storage (default: int8); bf16 uses about "
            "twice the memory; nvfp4, for Qwen4-35B-A3B alone, and "
            "q4_gs32_zpf16, for Muse Glimmer alone, store the 4-bit KV the "
            "model was trained with, Muse Glimmer's sliding windows staying "
            "bf16",
        ),
        engine=EngineArgument("--kv-format"),
    ),
    ServeOption(
        "--state-format",
        "memory",
        dict(
            choices=("fp32", "bf16"),
            default="fp32",
            help="recurrent state storage of running requests (default: fp32); "
            "bf16 halves it, so that memory runs more requests at once, and "
            "rounds it each time it is stored; cached states store int8 codes "
            "in either format unless --cached-states exact",
        ),
        engine=EngineArgument("--state-format"),
        needs="recurrent_state",
    ),
    ServeOption(
        "--cached-states",
        "memory",
        dict(
            choices=("int8", "exact"),
            default="int8",
            help="recurrent state storage of cached states (default: int8): int8 "
            "codes take about a quarter of an fp32 state, and a restored state "
            "can differ at near ties; exact keeps --state-format's, so a "
            "restore gives back the state it cached, but the rows after it are "
            "computed again in chunks of their own and the draft's context comes "
            "back from 4-bit codes, so a request the cache serves need not "
            "repeat a cold one's output",
        ),
        engine=EngineArgument("--cached-states"),
        needs="recurrent_state",
    ),
    ServeOption(
        "--idle-release",
        "memory",
        dict(
            type=parse_idle_release,
            default=None,
            metavar="DURATION",
            help="time without a request before the engine unwires its memory and "
            "frees the weights, its steps' scratch and the cache's memory: "
            "seconds, or with an s, m or h suffix, e.g. 30m (default: 10m); off "
            "keeps them, though POST /v1/memory/release still frees them",
        ),
        text=idle_release_text,
        engine=EngineArgument("--idle-release", text=idle_release_text),
    ),
    ServeOption(
        "--max-cache-disk",
        "cache",
        dict(
            type=parse_max_cache_disk,
            default=None,
            metavar="SIZE",
            help="SSD quota for cached KV pages and states: auto follows the "
            "volume, a quarter of its free space beyond a floor of 10G (5%% of "
            "a volume under 200G), at most 32G; a size such as 16G is held as "
            "given while the volume keeps that floor; 0 disables (default: auto)",
        ),
        engine=EngineArgument(2),
    ),
    ServeOption(
        "--max-cache-disk-writes",
        "cache",
        dict(
            type=parse_max_cache_disk_writes,
            default=0,
            metavar="SIZE",
            help="the most the SSD cache writes a day on average, e.g. 200G; "
            "once it is spent the cache keeps to memory until it refills "
            "(default: 0, no limit)",
        ),
        engine=EngineArgument("--max-cache-disk-writes"),
    ),
    ServeOption(
        "--cache-history-spacing",
        "cache",
        dict(
            type=parse_cache_history_spacing,
            default=DEFAULT_CACHE_HISTORY_SPACING,
            metavar="TOKENS",
            help="how far apart the SSD cache writes the points of a "
            "conversation's earlier turns once it goes on, from 4K: a turn "
            "regenerated or edited there recomputes from the nearest one, so a "
            "smaller spacing recomputes less and writes more (default: 8K)",
        ),
        engine=EngineArgument("--cache-history-spacing"),
    ),
    ServeOption(
        "--persistent-cache",
        "cache",
        dict(
            action="store_true",
            default=False,
            help="keep the SSD cache across restarts, encrypted",
        ),
        engine=EngineArgument(
            "--persistent-cache", text=lambda _kept: str(paths.THINKING_KEY)
        ),
    ),
    ServeOption(
        "--cache-dir",
        "cache",
        dict(
            type=parse_cache_dir,
            default=None,
            metavar="DIRECTORY",
            help="where --persistent-cache keeps its files; needs "
            "--persistent-cache (default: ~/Library/Caches/Splash/prefix-cache)",
        ),
        engine=EngineArgument("--cache-dir"),
    ),
    ServeOption(
        "--served-model-name",
        "api",
        dict(
            action="append",
            default=[],
            type=parse_served_model_name,
            metavar="NAME",
            help="additional API model name (repeatable); responses report the "
            "loaded model ID unless --announce-served-name",
        ),
    ),
    ServeOption(
        "--announce-served-name",
        "api",
        dict(
            action="store_true",
            default=False,
            help="report the first --served-model-name in API responses and list "
            "it first in /v1/models; /status keeps the loaded model ID (needs "
            "--served-model-name)",
        ),
    ),
    ServeOption(
        "--sampling-default",
        "api",
        dict(
            action="append",
            default=[],
            type=parse_sampling_default,
            metavar="NAME=VALUE",
            help="the value of a sampling parameter for requests that set "
            "none (repeatable): "
            + ", ".join(SAMPLING_FIELDS)
            + " (default: the served family's published sampling for "
            "temperature, top_p, top_k and min_p, else the value that leaves "
            "the logits unchanged)",
        ),
        text=lambda item: f"{item[0]}={item[1]}",
    ),
    ServeOption(
        "--reasoning-effort",
        "api",
        dict(
            type=parse_reasoning_effort,
            metavar="EFFORT",
            help="effort of every Chat, Responses and Messages request, whatever "
            "the request asks: "
            + ", ".join(REASONING_EFFORTS[:-1])
            + f" or {REASONING_EFFORTS[-1]}; none (or off) turns thinking off "
            "where the model can (default: SPLASH_REASONING_EFFORT, else each request's own)",
        ),
        environment="SPLASH_REASONING_EFFORT",
        needs="reasoning_switch",
    ),
    ServeOption(
        "--default-reasoning-effort",
        "api",
        dict(
            type=parse_reasoning_effort,
            metavar="EFFORT",
            help="effort of Chat and Responses requests that set none: "
            + ", ".join(REASONING_EFFORTS[:-1])
            + f" or {REASONING_EFFORTS[-1]}, off being none (default: "
            "SPLASH_DEFAULT_REASONING_EFFORT, else the model template's)",
        ),
        environment="SPLASH_DEFAULT_REASONING_EFFORT",
        needs="reasoning_switch",
    ),
    ServeOption(
        "--thinking-token-budget",
        "api",
        dict(
            type=parse_thinking_token_budget,
            metavar="N",
            help="thinking tokens of a request that sets no "
            "thinking_token_budget, after which its thinking closes (default: "
            "SPLASH_THINKING_TOKEN_BUDGET, else no cap)",
        ),
        environment="SPLASH_THINKING_TOKEN_BUDGET",
    ),
    ServeOption(
        "--strict-thinking",
        "api",
        dict(
            type=parse_strict_thinking,
            nargs="?",
            const="on",
            default="off",
            metavar="auto|on|off",
            help="while a request's thinking is open, never end its output on "
            "a stop token: some reasoning models end a turn inside their "
            "thinking, which leaves an answer of reasoning alone. auto holds "
            "only the requests that offer tools, an agent's turns; on every "
            "thinking request; off none. A request generated under a grammar "
            "ends no thinking on a stop token either way; the flag alone is on "
            "(default: SPLASH_STRICT_THINKING, else off)",
        ),
        environment="SPLASH_STRICT_THINKING",
        needs="prompt_switches_reasoning",
    ),
    ServeOption(
        "--thinking-end-text",
        "api",
        dict(
            metavar="TEXT",
            help="text that ends thinking where a thinking budget runs out, such "
            "as a sentence that turns to the answer, then </think> as its last "
            "token, which stands for the model's own close of thinking (Inkling "
            f"2's <|end_message|>); at most {MAX_THINKING_END_TOKENS} tokens (default: "
            "SPLASH_THINKING_END_TEXT, else the close the chat template writes "
            "after a reasoning)",
        ),
        environment="SPLASH_THINKING_END_TEXT",
    ),
    ServeOption(
        "--chat-template-file",
        "api",
        dict(
            type=parse_chat_template_file,
            default=None,
            metavar="FILE",
            help="a Jinja chat template to render every request with, in place "
            "of the model's own; read once at startup (default: the model's)",
        ),
    ),
    ServeOption(
        "--max-request-size",
        "requests",
        dict(
            type=parse_request_size,
            default=DEFAULT_MAX_REQUEST_BYTES,
            metavar="SIZE",
            help="maximum HTTP request body size, e.g. 128M (default: 128M); "
            "shared input budget is max(512M, twice this limit)",
        ),
    ),
    ServeOption(
        "--max-image-pixels",
        "requests",
        dict(
            type=parse_max_image_pixels,
            default=images.MAX_PIXELS,
            metavar="PIXELS",
            help=f"maximum resized pixels per image, {images.MIN_PIXELS}–"
            f"{images.MAX_PIXELS} (default: {images.MAX_PIXELS}); for "
            "Inkling-2-Mini, PIXELS / 256 is the most 20-pixel patches an "
            "image keeps its size within "
            f"({images.max_patches(images.MAX_PIXELS):,} at the default); "
            "bounds the vision scratch one image needs",
        ),
        engine=EngineArgument(
            "--max-image-patches", text=lambda pixels: str(images.max_patches(pixels))
        ),
        needs="vision",
    ),
    ServeOption(
        "--request-timeout",
        "requests",
        dict(
            type=parse_request_timeout,
            default=None,
            metavar="DURATION",
            help="time before a queued or in-flight request expires with 504: "
            "seconds, or with an s, m or h suffix, e.g. 30m (default: none)",
        ),
    ),
    ServeOption(
        "--shutdown-timeout",
        "requests",
        dict(
            type=parse_shutdown_timeout,
            default=DEFAULT_SHUTDOWN_TIMEOUT,
            metavar="DURATION",
            help="on a stop (SIGTERM or Ctrl+C), the time requests already "
            "running get to finish while new and waiting ones get 503; a second "
            "signal stops at once: seconds, or with an s suffix, at most "
            f"{MAX_SHUTDOWN_TIMEOUT:g}; 0 or off ends them at once (default: "
            f"{DEFAULT_SHUTDOWN_TIMEOUT:g})",
        ),
        text=lambda seconds: "off" if seconds == 0 else str(seconds),
    ),
    ServeOption(
        "--queue-size",
        "requests",
        dict(
            type=parse_queue_size,
            default=None,
            metavar="REQUESTS",
            help="requests admitted at once, running or waiting, at least "
            f"--max-concurrent-requests and at most {MAX_QUEUE_SIZE}; more get "
            "503 (default: auto, twice "
            f"--max-concurrent-requests and at least {DEFAULT_QUEUE_SIZE})",
        ),
    ),
    ServeOption(
        "--max-concurrent-requests",
        "requests",
        dict(
            type=parse_concurrent_requests,
            default=DEFAULT_CONCURRENT_REQUESTS,
            metavar="REQUESTS",
            help="requests the engine runs at once, 1 to "
            f"{MAX_CONCURRENT_REQUESTS}; more let more clients be answered "
            "together, each slower, and take memory for their states and "
            "arenas: where that streams more of the weights or leaves less "
            "context than four would, the start logs both, and /status "
            "reports four's context; for 32 or more, --state-format bf16 "
            "lets memory run more of them (default: "
            f"{DEFAULT_CONCURRENT_REQUESTS})",
        ),
        engine=EngineArgument("--max-concurrent-requests"),
    ),
    ServeOption(
        "--decode-share",
        "requests",
        dict(
            type=parse_decode_share,
            default=None,
            metavar="SHARE",
            help="decode time owed per unit of prefill time while other requests "
            "decode: higher keeps their output faster beside a long prompt and "
            "slows that prompt (default: 0.5; 0 alternates one command each)",
        ),
        engine=EngineArgument("--decode-share"),
    ),
    ServeOption(
        "--decode-gap",
        "requests",
        dict(
            type=parse_decode_gap,
            default=DEFAULT_DECODE_GAP_MS,
            metavar="MS",
            help="the longest a prompt's prefill runs at once while other "
            f"requests decode, in milliseconds from 1 to {MAX_DECODE_GAP_MS}: "
            "their wait between tokens stays within about it and one decode "
            "cycle, which it bounds too while that prompt waits; lower keeps "
            "their output smoother, slows that prompt and verifies fewer "
            "draft rows a cycle beside it, and shortens its prefill down to "
            "512 rows at once (the Neural Engine split's least rows where "
            "the split is on) or one layer of a pass, so where those already "
            "take longer it changes only the decode cycle's bound "
            f"(default: {DEFAULT_DECODE_GAP_MS})",
        ),
        engine=EngineArgument("--decode-gap"),
    ),
    ServeOption(
        "--gpu-share",
        "requests",
        dict(
            type=parse_gpu_share,
            default=100,
            metavar="PERCENT",
            help="the share of the time the engine keeps the GPU at work, "
            f"{LEAST_GPU_SHARE_PERCENT} to 100: below 100 each command, prefill "
            "or decode, owes a pause of its time times 100 / PERCENT - 1, which "
            "the engine waits once 50 ms is owed, so that the GPU draws less "
            "power and the fans may slow down while answers come about that "
            "much slower; POST /v1/gpu-share changes it while the server runs "
            "(default: 100, no pauses)",
        ),
        engine=EngineArgument("--gpu-share"),
    ),
    ServeOption(
        "--disable-ane",
        "requests",
        dict(
            action="store_true",
            default=False,
            help="prefill on the GPU alone (default: a dense model's long "
            "prompts also use the Neural Engine when that is faster)",
        ),
        engine=EngineArgument("--ane", text=_spelled("off")),
        needs="dense_ffn",
    ),
    ServeOption(
        "--recalibrate-ane",
        "requests",
        dict(
            action="store_true",
            default=False,
            help="calibrate the Neural Engine's share of long prompts again at "
            "this start instead of taking the one this Mac kept",
        ),
        engine=EngineArgument("--ane-calibration", text=_spelled("again")),
        needs="dense_ffn",
    ),
    ServeOption(
        "--activations",
        "requests",
        dict(
            choices=("auto", "bf16"),
            help="on M5 and later, auto rounds activations to 8 bits where the "
            "GPU multiplies them twice as fast and leaves the others bf16: "
            "prompts of more than 64 tokens through MLX 4-, 5- and 8-bit "
            "weights in groups of 64 and GGUF Q8_0, Q5_K, Q4_K and most IQ2 "
            "to IQ4 ones (int8-activation prefill), Muse Glimmer decode, on an "
            "M5 rotated PQ2_0 decode, and attention over the INT8 KV cache (but "
            "Muse Glimmer's and Mistral 5's); there it "
            "also holds the residual streams of Qwen4 and Qwen3.8-Flash-Next "
            "in bf16, not fp32; bf16 does neither, for evaluations and bf16 parity "
            "(default: bf16 for Inkling-2, auto for every other model)",
        ),
        engine=EngineArgument("--activations"),
    ),
    ServeOption(
        "--loop-adapter",
        "requests",
        dict(
            type=parse_loop_adapter,
            default=None,
            metavar="FOLDER",
            help="a looped Qwen4 adapter's folder (loop_adapter_mlx.json and "
            ".safetensors, as Looped-Qwen4-35B-A3B ships them), local or of a "
            "Hub repository as OWNER/REPO:FOLDER, such as "
            "sliderforthewin/Looped-Qwen4-35B-A3B:mlx/default_t2, which runs "
            "the loop it names over a Qwen4-35B-A3B target: its middle layers "
            "two or three times a token, with the KV and state of each pass "
            "(default: none)",
        ),
        engine=EngineArgument("--loop-adapter"),
        needs="loops",
    ),
    ServeOption(
        "--verify-rows",
        "requests",
        dict(
            choices=("auto", "all"),
            default="auto",
            help="rows each decode cycle verifies: all verifies up to eight rows a "
            "request, whatever output it has left. To repeat greedy or seeded output, "
            "run one request at a time with the same cached prefixes and memory to spare: "
            "a repeat the prefix cache serves can differ, so compare cold runs, "
            "each with a fresh cache_salt "
            "(default: auto, where each cycle takes the step of the most "
            "expected accepted tokens per cost, by the costs the Mac measured "
            "at a start and the cost of a long history and the acceptance "
            "learned from earlier cycles, or, on a model whose experts "
            "stream, the rows worth their time by its cycles' cost line, "
            "which is faster but lets those outputs differ from run to run)",
        ),
        engine=EngineArgument("--verify-rows"),
    ),
    ServeOption(
        "--allow-idle-sleep",
        "requests",
        dict(
            action="store_true",
            default=False,
            help="let the Mac sleep automatically while requests run (default: it "
            "stays awake until they finish; the display may still sleep)",
        ),
        engine=EngineArgument("--idle-sleep", text=_spelled("allow")),
    ),
)
"""#
