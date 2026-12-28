// Pure launch decisions for SplashUI — no AppKit, unit-testable.
// Run the tests: ./run_tests.sh (compiles this file + Tests/main.swift).

import Foundation
import Darwin

public struct SplashPaths {
    public var workDir: String?      // the kit dir (cwd): holds engine/ + python/ + server/
    public var executable: String?   // the bundled python binary that runs the server module
    public var modelRoot: String?    // the on-disk model dir (1.3.0 flavor loads it positionally, never re-downloading)
    public var port: Int
    public var apiKey: String
    public var maxCacheDisk: String
    public var idleRelease: String
    public var base: String
    public var engineArgs: [String]
    public var modelId: String?       // the model id actually served (flavor-aware)
    public var version: String?       // the engine kit version (release.json) actually running
    public var error: String?
}

// An "engine kit" is a directory holding the engine binary, a bundled python,
// and the server package. Both the release tarball's kit dir and the Homebrew
// keg's libexec/ are exactly that — same layout (`engine/splash`,
// `python/bin/python3`, `server/`), only the launch contract differs. The UI
// finds one by discovery, in order:
//   1. SPLASH_KIT_DIR — an explicit path-based install (always wins)
//   2. effective root/kit/splash-$SPLASH_VERSION-arm64-macos26 (install.sh layout)
//      — SPLASHUI_HOME, or the default install root when unset
//   3. a Homebrew keg when detected (`brew install incoai/tap/splash`) — the
//      fallback
// The model is a separate axis, found in order: SPLASH_MODEL_ROOT ->
// effective root/models -> ~/.lmstudio/models. A found dir
// tells a 1.3.0-style engine where to load from (reusing an installed model,
// never re-downloading). The model is always identified by its Hugging Face id
// regardless; the dir is only used by the 1.3.0 flavor. The launch contract is
// keyed to a kit's on-disk `release.json` version: 1.3.0-style loads the model
// DIR positionally (no download); 1.3.1+ (the Homebrew keg) loads by id via
// `install/launcher.py serve` (one-time download; a 1.3.0 model dir is not
// usable by it). When nothing resolves, the menu bar stays up and names every
// location tried instead of quitting. `home`, `brewKeg`, and `kitVersion` are
// injected for tests.
public func resolveSplashPaths(env: [String: String],
                               defaultRoot: String?,
                               home: String,
                               isDir: (String) -> Bool,
                               isExecutable: (String) -> Bool,
                               brewKeg: () -> String? = { nil },
                               kitVersion: (String) -> String? = { _ in nil }) -> SplashPaths {
    // The on-disk model (the 1.3.0 Splash package): loaded positionally by a
    // 1.3.0-style engine. A 1.3.1+ engine (the Homebrew keg) cannot read that
    // format at all — neither the launcher ("Splash no longer loads") nor the
    // engine binary — so it downloads and loads its own MLX model by id
    // instead; the local package is unusable by it.
    let dirModelId = "incoai/Qwen3.8-27B-Splash"
    let idModelId = "mlx-community/Qwen3.8-27B-4bit"
    let root = env["SPLASHUI_HOME"]
    let effRoot = root ?? defaultRoot
    let version = env["SPLASH_VERSION"] ?? "1.3.0"

    var errorParts: [String] = []
    func kitError(_ t: String) {
        errorParts.insert("engine kit not found\(t) — set SPLASH_KIT_DIR=/path/to/splash-X.Y.Z-arm64-macos26, "
            + "run `./install.sh`, or install via Homebrew (brew install incoai/tap/splash), at: \(t)", at: 0)
    }

    func isKit(_ d: String) -> Bool {
        isDir(d) && isExecutable(d + "/engine/splash") &&
        (isExecutable(d + "/python/bin/python") || isExecutable(d + "/python/bin/python3"))
    }
    func pythonOf(_ d: String) -> String? {
        if isExecutable(d + "/python/bin/python") { return d + "/python/bin/python" }
        if isExecutable(d + "/python/bin/python3") { return d + "/python/bin/python3" }
        return nil
    }

    var tried: [String] = []

    // Model discovery first: the engine selection depends on whether a local
    // model is present, because only a 1.3.0-style engine can load it.
    var modelCandidates: [String] = []
    if let m = env["SPLASH_MODEL_ROOT"], m != "" { modelCandidates.append(m) }
    if let r = effRoot, r != "" { modelCandidates.append(r + "/models/" + dirModelId) }
    modelCandidates.append(home + "/.lmstudio/models/" + dirModelId)
    let modelRoot = modelCandidates.first { isDir($0) }

    var kit: String?
    func tryKit(_ d: String) {
        tried.append(d)
        if kit == nil, isKit(d) { kit = d }
    }

    // 1. Explicit path-based install (always wins).
    if let k = env["SPLASH_KIT_DIR"], k != "" { tryKit(k) }
    // 2. install.sh layout under SPLASHUI_HOME or the default install root.
    if kit == nil, let r = effRoot, r != "" {
        tryKit(r + "/kit/splash-\(version)-arm64-macos26")
    }
    // 3. Homebrew (1.3.1) — only when no local model is present: a 1.3.1
    //    engine cannot load the 1.3.0 package and would re-download the
    //    model, which is not what the user wants.
    if kit == nil, modelRoot == nil, let b = brewKeg(), b != "" {
        tryKit(b + "/libexec")
    }

    // Engine version gates the launch contract: >= 1.3.1 (the Homebrew keg)
    // loads the model by id; 1.3.0-style loads it positionally. The resolved
    // kit's release.json version is also surfaced in the panel (what's running).
    let kitVer = kit.flatMap { kitVersion($0) }
    let idModel = kitVer.map { versionGE($0, "1.3.1") } ?? false

    if kit == nil {
        if modelRoot != nil {
            let kt = tried.isEmpty ? "" : " — tried: " + tried.joined(separator: ", ")
            errorParts.append("local model found (at: \(modelRoot!)) but no 1.3.0 engine kit\(kt) — "
                + "the 1.3.1 Homebrew engine cannot load it (it would re-download the model instead); "
                + "set SPLASH_KIT_DIR=/path/to/splash-1.3.0-arm64-macos26")
        } else {
            kitError(tried.joined(separator: ", "))
        }
    }

    let executable = kit.flatMap { pythonOf($0) }
    if kit != nil, executable != nil, !idModel, modelRoot == nil {
        let mt = modelCandidates.isEmpty ? "" : " — tried: " + modelCandidates.joined(separator: ", ")
        errorParts.append("model not found" + mt + " — set SPLASH_MODEL_ROOT=/path/to/model, or run `./install.sh`")
    }
    if idModel, let k = kit, modelRoot != nil {
        errorParts.append("local model found (at: \(modelRoot!)) but the engine at \(k) is \(kitVersion(k) ?? "unknown") — "
            + "it cannot load the 1.3.0 model format (it would re-download the model); "
            + "point SPLASH_KIT_DIR at a 1.3.0 kit")
    }

    let port: Int = {
        if let raw = env["SPLASH_PORT"], raw != "" {
            if let p = Int(raw), p > 0, p < 65536 { return p }
            errorParts.append("SPLASH_PORT (\"\(raw)\") is not a valid port; using 8123")
            return 8123
        }
        return 8123
    }()
    let apiKey = env["SPLASH_KEY"] ?? "splash-standalone-1"
    let maxCacheDisk = env["SPLASH_MAX_CACHE_DISK"] ?? "100g"
    let idleRelease = env["SPLASH_IDLE_RELEASE"] ?? "240m"
    let base = "http://127.0.0.1:\(port)"

    var engineArgs: [String] = []
    if executable == nil {
        engineArgs = []
    } else if idModel {
        // 1.3.1+ (Homebrew keg): load the model by id; the key assembles its
        // own copy (one-time download). launcher.py is script-relative, so
        // cwd=kit is enough to find it.
        engineArgs = ["-u", "install/launcher.py", "serve", "--model", idModelId,
                      "--host", "127.0.0.1", "--port", String(port),
                      "--api-key", apiKey, "--persistent-cache",
                      "--max-cache-disk", maxCacheDisk, "--idle-release", idleRelease]
    } else if let m = modelRoot {
        // 1.3.0-style: pass the on-disk model dir positionally (no download).
        // server.py also requires --model OWNER/REPO (validated id), and the
        // --tokenizer path must be the package's tokenizer/ subdir (the Splash
        // package keeps tokenizer.json + config there, not at the model root).
        engineArgs = ["-u", "-m", "server.server", m,
                      "--model", dirModelId,
                      "--tokenizer", m + "/tokenizer", "--binary", "./engine/splash",
                      "--host", "127.0.0.1", "--port", String(port),
                      "--api-key", apiKey, "--persistent-cache",
                      "--max-cache-disk", maxCacheDisk, "--idle-release", idleRelease]
    }

    // GPU/Neural-Engine prefill split: on by default; SPLASH_ANE=off adds
    // --disable-ane.
    if (env["SPLASH_ANE"] ?? "on").lowercased() != "on" {
        engineArgs.append("--disable-ane")
    }
    // The model id actually served — flavor-aware, so the panel shows the real
    // model (the user's local package under the 1.3.0 engine, the MLX id under
    // 1.3.1) rather than a fixed string.
    let modelId: String?
    if executable == nil {
        modelId = nil
    } else if idModel {
        modelId = idModelId
    } else if modelRoot != nil {
        modelId = dirModelId
    } else {
        modelId = nil
    }

    return SplashPaths(workDir: kit, executable: executable, modelRoot: modelRoot,
                       port: port, apiKey: apiKey, maxCacheDisk: maxCacheDisk,
                       idleRelease: idleRelease, base: base, engineArgs: engineArgs,
                       modelId: modelId, version: kitVer,
                       error: errorParts.isEmpty ? nil : errorParts.joined(separator: " | "))
}

// Returns true when version `a` >= version `b` (e.g. "1.3.1" >= "1.3.1").
func versionGE(_ a: String, _ b: String) -> Bool {
    let ac = a.split(separator: ".").compactMap { Int($0) }
    let bc = b.split(separator: ".").compactMap { Int($0) }
    let n = max(ac.count, bc.count)
    for i in 0..<n {
        let x = i < ac.count ? ac[i] : 0
        let y = i < bc.count ? bc[i] : 0
        if x != y { return x > y }
    }
    return true
}
// MARK: - Engine kit resolution (S3: extracted from resolveSplashPaths, D2/D9/D16)

/// The outcome of the engine-kit discovery ladder. `tried` carries every rung
/// checked (in order) so the miss error can name them (today's actionable-error
/// style). The version comes from the resolved kit's release.json (D16 —
/// detected, never user-set); nil when the kit's release.json is unreadable
/// (downstream, `contractFor` falls back).
public struct KitResolve: Equatable {
    public var kit: String?       // the resolved kit dir, or nil
    public var version: String?   // the resolved kit's release.json version
    public var tried: [String]    // every rung checked, in order
    public var error: String?     // actionable error text when kit == nil
}

/// The engine-kit ladder — the Auto discovery of D2, as a pure function.
///
/// AUTO uses the highest installed Homebrew splash version. The early SplashUI
/// kit is never an automatic default; choose it explicitly in MANUAL if desired.
/// MANUAL resolves exactly the supplied kit directory, without fallback.
///
/// A kit is the exact `isKit()` checks of the old code: a dir holding
/// `engine/splash` (executable) and a bundled `python/bin/python{,3}`. The first
/// VALID kit wins; every attempted rung is recorded for the error text.
/// PURE (T1): FS/detection through injected closures; no process env (D9).
public func resolveKit(engine: EngineCfg,
                       home: String,
                       isDir: (String) -> Bool,
                       isExecutable: (String) -> Bool,
                       brewKeg: () -> String? = { nil },
                       kitVersion: (String) -> String? = { _ in nil }) -> KitResolve {
    var tried: [String] = []
    var kit: String?
    func isKit(_ d: String) -> Bool {
        isDir(d) && isExecutable(d + "/engine/splash") &&
        (isExecutable(d + "/python/bin/python") || isExecutable(d + "/python/bin/python3"))
    }
    func tryKit(_ d: String) {
        guard !d.isEmpty else { return }
        tried.append(d)
        if kit == nil, isKit(d) { kit = d }
    }

    if engine.mode == "manual" {
        tryKit(engine.manualPath ?? "")
    }
    else if let keg = brewKeg(), !keg.isEmpty {
        tryKit(keg + "/libexec")
    }

    let version = kit.flatMap(kitVersion)
    var error: String?
    if kit == nil {
        let list = tried.isEmpty ? "(none)" : tried.joined(separator: ", ")
        error = "engine kit not found — no valid kit at: " + list +
            " — a kit needs engine/splash + python/bin/python{,3} — "
            + "point the engine at a kit folder in Settings (engine → manual), "
            + "or install via Homebrew (brew install incoai/tap/splash)"
    }
    return KitResolve(kit: kit, version: version, tried: tried, error: error)
}
// MARK: - Model classification + enumeration (S3: contract C3)

/// What a model directory (or an id-only model) is. C3: package/assembly/hfid/other.
public enum ModelKind: String, Equatable {
    /// A 1.3.0-format Splash package: `manifest.json` at the model root (the draft
    /// is baked in, `tokenizer/` + `draft/` subdirs). Only the module flavor (1.3.0)
    /// loads these; the 1.3.1+ engine refuses them ("Splash no longer loads").
    case package
    /// A Splash assembly: `model.json` + `config.json` at the root; the drafter
    /// lives in `draft/` (1.3.0: `draft/config.json` is required by ModelDescriptor.mm).
    case assembly
    /// A model identified by a Hugging Face id: an id-only selection, or a local
    /// copy of an HF repo (a plain config/weights or GGUF dir under an owner/repo
    /// id). Served BY THAT ID — positionally by the 1.3.0 module flavor (which
    /// then reads the local dir), download/symlink by the 1.3.1+ launcher.
    case hfid
    /// A local dir that is neither package nor assembly and carries no HF id
    /// (owner/repo): no flavor can name or load it.
    case other
}

/// The presence of the files/dirs the classifier and the eligibility table look
/// at (C3): `manifest.json`, `model.json`, `config.json`, `tokenizer/`, `draft/`,
/// `draft/config.json`. All of it is existence, read through the injected
/// closures (a nil dir leaves everything false).
public struct ModelDirFiles: Equatable {
    public var manifest: Bool
    public var modelJson: Bool
    public var config: Bool
    public var tokenizer: Bool
    public var draft: Bool
    public var draftConfig: Bool
    public init(manifest: Bool = false, modelJson: Bool = false, config: Bool = false,
                tokenizer: Bool = false, draft: Bool = false, draftConfig: Bool = false) {
        self.manifest = manifest
        self.modelJson = modelJson
        self.config = config
        self.tokenizer = tokenizer
        self.draft = draft
        self.draftConfig = draftConfig
    }
}

public func modelDirFiles(_ dir: String?,
                          isDir: (String) -> Bool,
                          fileContents: (String) -> String?) -> ModelDirFiles {
    guard let dir, !dir.isEmpty else { return ModelDirFiles() }
    return ModelDirFiles(
        manifest: fileContents(dir + "/manifest.json") != nil,
        modelJson: fileContents(dir + "/model.json") != nil,
        config: fileContents(dir + "/config.json") != nil,
        tokenizer: isDir(dir + "/tokenizer"),
        draft: isDir(dir + "/draft"),
        draftConfig: fileContents(dir + "/draft/config.json") != nil)
}

/// C3 classification: `package` (manifest.json wins) / `assembly` (model.json +
/// config.json) / `hfid` (id-only, or a local dir named by a full HF id — a plain
/// HF repo copy) / `other` (a local dir with no package/assembly marker and no
/// owner/repo id). A 1-component name is NOT an HF id (HF repos are owner/repo).
public func classifyModelDir(dir: String?,
                             id: String?,
                             isDir: (String) -> Bool,
                             fileContents: (String) -> String?) -> ModelKind {
    guard let dir, !dir.isEmpty else { return .hfid }   // an id-only model
    if fileContents(dir + "/manifest.json") != nil { return .package }
    if fileContents(dir + "/model.json") != nil && fileContents(dir + "/config.json") != nil {
        return .assembly
    }
    return id?.contains("/") == true ? .hfid : .other
}

/// One discovered model of a model folder (C3/C4: `cfg.folders[].models[]`).
/// `dir` is the on-disk dir the model loads from (nil: an ollama name — the
/// blobs are not a loadable model dir). `kind` is `classifyModelDir`'s verdict.
public struct ModelEntry: Equatable {
    public var id: String       // owner/repo (two-level roots), the repo name (1-level), or the ollama model name
    public var dir: String?
    public var source: String   // the model folder's id (lmstudio/hfhub/.../u-<n>)
    public var kind: ModelKind
    /// The on-disk size of the model dir (bytes) — the chooser's `source · size`
    /// readout. nil when the dir is nil (ollama) or its size is unreadable.
    public var sizeBytes: Int64?
    public init(id: String, dir: String? = nil, source: String, kind: ModelKind,
                sizeBytes: Int64? = nil) {
        self.id = id
        self.dir = dir
        self.source = source
        self.kind = kind
        self.sizeBytes = sizeBytes
    }
}

/// The per-dir enumeration bound (C3): the FIRST 200 entries in sort order,
/// hidden (dot-prefixed) entries skipped.
private func boundedEntries(_ names: [String]) -> [String] {
    names.sorted().filter { !$0.hasPrefix(".") }.prefix(200).map { $0 }
}

/// Enumerate one model folder's models (C3). PURE (T1): the folder's `path` is
/// the root; every FS access goes through the injected closures. Layout rules:
/// - `hfhub`: `models--<owner>--<repo>` dirs decode to `owner/repo`; the model
///   dir is `snapshots/<newest>` — `refs/main` names the current commit when
///   readable, else the last snapshot in sort order (ONE listing of snapshots/,
///   no recursion); a repo without snapshots is dropped; an empty hub -> [].
/// - `ollama`: the manifest paths under `manifests{,-v2}/registry.ollama.ai/
///   library/` become model names (no dir: the blobs are not loadable); an
///   empty library -> [] (NOT an error).
/// - `splash`: the launcher's selection links (install/models.py: models/
///   <owner>/<repo> symlinks; .selections/* hidden) — the two-level rule below,
///   symlinks followed by the injected closures, the link path is the dir.
/// - the two-level roots (lmstudio/installroot) and manual folders: a root entry
///   that looks like a model dir (a manifest.json/model.json/config.json marker
///   at its root) is a 1-level model (id = its name); a root entry without a
///   marker is an owner-like dir — its subdirs are the models (id = owner/repo;
///   depth <= 2, so anything deeper is not a model).
public func enumerateModels(folder: ModelFolder,
                            isDir: (String) -> Bool,
                            fileContents: (String) -> String?,
                            listDir: (String) -> [String]?,
                            dirSize: (String) -> Int64? = { _ in nil }) -> [ModelEntry] {
    let root = folder.path
    func entries(_ dir: String) -> [String] {
        guard let names = listDir(dir) else { return [] }
        return boundedEntries(names)
    }
    func entry(_ id: String, dir: String?, kind: ModelKind) -> ModelEntry {
        ModelEntry(id: id, dir: dir, source: folder.id, kind: kind,
                   sizeBytes: dir.flatMap(dirSize))
    }
    func kind(of dir: String?, id: String) -> ModelKind {
        classifyModelDir(dir: dir, id: id, isDir: isDir, fileContents: fileContents)
    }

    switch folder.id {
    case "hfhub":
        var out: [ModelEntry] = []
        for name in entries(root) where name.hasPrefix("models--") {
            let repoId = String(name.dropFirst("models--".count)).replacingOccurrences(of: "--", with: "/")
            let snapsDir = root + "/" + name + "/snapshots"
            guard let snaps = listDir(snapsDir) else { continue }
            let snapsB = boundedEntries(snaps)
            guard !snapsB.isEmpty else { continue }
            var snap: String?
            if let ref = fileContents(root + "/" + name + "/refs/main") {
                let trimmed = ref.trimmingCharacters(in: .whitespacesAndNewlines)
                if snapsB.contains(trimmed) { snap = trimmed }
            }
            if snap == nil { snap = snapsB.last }
            guard let s = snap else { continue }
            let snapDir = snapsDir + "/" + s
            out.append(entry(repoId, dir: snapDir, kind: kind(of: snapDir, id: repoId)))
        }
        return out
    case "ollama":
        var names = Set<String>()
        for base in ["manifests", "manifests-v2"] {
            for n in entries(root + "/" + base + "/registry.ollama.ai/library") {
                names.insert(n)
            }
        }
        return names.sorted().map {
            ModelEntry(id: $0, dir: nil, source: folder.id, kind: kind(of: nil, id: $0))
        }
    default:
        // lmstudio / installroot / splash / manual (u-<n>): the two-level rule.
        var out: [ModelEntry] = []
        for name in entries(root) {
            let p = root + "/" + name
            guard isDir(p) else { continue }
            let files = modelDirFiles(p, isDir: isDir, fileContents: fileContents)
            if files.manifest || files.modelJson || files.config {
                // a model dir directly under the root (1-level).
                out.append(entry(name, dir: p, kind: kind(of: p, id: name)))
            } else if let kids = listDir(p) {
                // an owner-like dir: its subdirs are the models (2-level).
                for k in boundedEntries(kids) {
                    let kp = p + "/" + k
                    guard isDir(kp) else { continue }
                    out.append(entry(name + "/" + k, dir: kp,
                                     kind: kind(of: kp, id: name + "/" + k)))
                }
            }
        }
        return out
    }
}

/// S5: the tick state of one model folder — pure (T1): `present` is a cheap
/// isDir on the folder path; `models` is `enumerateModels` (every FS access
/// through injected closures), with S6a picker facts, empty for absent folders.
/// The app scanner stamps `scanning` true while a snapshot is in flight.
public func folderTickState(folder: ModelFolder,
                            isDir: (String) -> Bool,
                            fileContents: (String) -> String?,
                            listDir: (String) -> [String]?,
                            version: String? = nil,
                            dirSize: (String) -> Int64? = { _ in nil }) -> [String: Any] {
    let present = isDir(folder.path)
    let models: [Any] = present
        ? enumerateModels(folder: folder, isDir: isDir, fileContents: fileContents,
                          listDir: listDir, dirSize: dirSize)
            .map {
                var st = modelTickState(model: ProfileModel(source: $0.source, id: $0.id, dir: $0.dir),
                                         version: version, isDir: isDir, fileContents: fileContents,
                                         listDir: listDir)
                st["size_bytes"] = $0.sizeBytes ?? NSNull()
                return st
            }
        : []
    return ["id": folder.id, "path": folder.path, "source": folder.source,
            "models": models, "scanning": false, "present": present,
            "error": NSNull()]
}

// MARK: - Versioned launch registry (contract C2, D3/D9/D16)
//
// The UI->CLI mapping is a HAND-AUTHORED registry keyed by the kit's release.json
// version (D3): one VersionContract per version, every OptionDef verified against
// the real kits' parsers (the 1.3.0 release kit, the 1.3.1 Homebrew keg, and the
// 1.3.2 GitHub tag). The installed kit's server/serve_options.py may be parsed to
// VALIDATE the mapping and pre-populate newly-detected flags (S2b) — it never
// emits argv. The contract/version is detected from release.json (D16), never a
// stored or user-set value.

/// How a kit's server is launched from its directory.
public enum LaunchFlavor: String, Equatable {
    /// 1.3.0 style: `python -u -m server.server <MODEL_DIR> --model <ID> ...` —
    /// the on-disk dir is the positional argument (reused, never re-downloaded).
    case module
    /// 1.3.1+: `python -u install/launcher.py serve --model <HF_ID> ...` — the
    /// launcher downloads the model by id (one-time), then execs the server.
    case launcher
}

/// One option a kit's server/launcher accepts, as the registry speaks it. The
/// registry is the ONLY argv source (D3); the UI renders from these and the
/// serve_options.py assist validates them (S2b).
public struct OptionDef: Equatable {
    public enum Kind: String, Equatable {
        case value   // `--flag VALUE` — one pair per value
        case bool    // `--flag` — bare when the key's value is true (argparse store_true)
        case append  // `--flag V1 --flag V2 ...` — one pair per element
    }
    public let flag: String        // "--max-cache-disk"
    public let key: String         // "max_cache_disk" (config.json options key; the UI field id)
    public let kind: Kind
    public let group: String       // the engine help group (network/memory/cache/api/requests/model)
    public let defValue: String?   // the engine's effective default as CLI text; nil = none ("auto")
    public let choices: [String]?  // allowed values (UI + save validation); nil = free-form
    public let secret: Bool        // reaches the child via env, NEVER on argv
    public let envVar: String?     // the env var name of a secret (SPLASH_API_KEY)
    public let requires: [String]  // keys that must be effectively enabled for this option to
                                   // be valid — the engine's own cross-checks (check_serve_arguments)
    public let appDefault: String? // a value the app injects when unset (host 127.0.0.1)
    public let alwaysEmit: Bool    // structural flags the app always passes (host/port)
    public let builtFromModel: Bool // the model trio: emitted from the launch model, not the values map
    public init(flag: String, key: String, kind: Kind, group: String,
                defValue: String? = nil, choices: [String]? = nil,
                secret: Bool = false, envVar: String? = nil,
                requires: [String] = [], appDefault: String? = nil,
                alwaysEmit: Bool = false, builtFromModel: Bool = false) {
        self.flag = flag
        self.key = key
        self.kind = kind
        self.group = group
        self.defValue = defValue
        self.choices = choices
        self.secret = secret
        self.envVar = envVar
        self.requires = requires
        self.appDefault = appDefault
        self.alwaysEmit = alwaysEmit
        self.builtFromModel = builtFromModel
    }
}

/// One model family's per-family facts, hand-authored from the kit's
/// install/families.py `option_report` (D17: validation data, never argv).
/// `unusable` = the launcher flags the family cannot use; the plan drops them
/// from the argv even when the profile sets them. `contextTokens` /
/// `maxContextTokens` = the family's native window and its max --max-context
/// (the per-family ceiling, which replaces the flat 1010000 when the family
/// is known).
public struct FamilyOptionFacts: Equatable {
    public let unusable: [String]
    public let contextTokens: Int
    public let maxContextTokens: Int
    /// 1.7.4: the family's --activations default from the engine's family
    /// facts (the option_report's `activations` key). 1.7.4 dropped the
    /// flag's static engine default — the engine applies the family's (bf16
    /// for Inkling-2, auto for every other family). nil = the contract
    /// predates the per-family default (1.7.3 and earlier: one static
    /// default, the flag's OptionDef defValue).
    public let defaultActivations: String?
    /// 1.8.0 family facts; nil preserves older contracts' option-wide choices.
    public let kvFormats: [String]?
    public let formerDrafts: [String]
    public init(unusable: [String], contextTokens: Int, maxContextTokens: Int,
                defaultActivations: String? = nil, kvFormats: [String]? = nil,
                formerDrafts: [String] = []) {
        self.unusable = unusable
        self.contextTokens = contextTokens
        self.maxContextTokens = maxContextTokens
        self.defaultActivations = defaultActivations
        self.kvFormats = kvFormats
        self.formerDrafts = formerDrafts
    }
}

/// One hand-authored entry of the versioned launch registry (D3): everything the
/// app knows about driving a kit whose release.json says `version`.
public struct VersionContract: Equatable {
    public let version: String        // the release.json version ("1.3.0")
    public let flavor: LaunchFlavor
    public let options: [OptionDef]
    /// Model family -> the DFlash2 draft repo (1.3.1/1.3.2: the kits' verified
    /// install/families.py; 1.3.0: empty — no registry, the package bakes the draft).
    public let familyRegistry: [String: String]
    /// 1.3.2's suggested drafter models (1.3.0/1.3.1: none).
    public let suggestedModels: [String]
    /// config.json -> family rules (the app's plan-time knowledge of the
    /// engine's config->family registry; 1.3.0: none — packages bake the draft).
    public let familyRules: [FamilyRule]
    /// Per-family facts from the kit's install/families.py option_report
    /// (1.6.1: all five families; older contracts: nil — no per-family gating).
    public let familyOptionFacts: [String: FamilyOptionFacts]?
    public init(version: String, flavor: LaunchFlavor, options: [OptionDef],
                familyRegistry: [String: String] = [:], suggestedModels: [String] = [],
                familyRules: [FamilyRule] = [],
                familyOptionFacts: [String: FamilyOptionFacts]? = nil) {
        self.version = version
        self.flavor = flavor
        self.options = options
        self.familyRegistry = familyRegistry
        self.familyRules = familyRules
        self.suggestedModels = suggestedModels
        self.familyOptionFacts = familyOptionFacts
    }
    public func option(_ key: String) -> OptionDef? { options.first { $0.key == key } }
    public subscript(key: String) -> OptionDef? { option(key) }
}

/// The hand-authored registry (D3): one contract per release.json version.
public struct LaunchRegistry: Equatable {
    public let contracts: [String: VersionContract]
    public init(contracts: [String: VersionContract]) { self.contracts = contracts }
}

// The 23 shared flags exactly as the real kits declare them (the serve_options.py
// SERVE_OPTIONS tuple + the parser's --port). 1.3.0 and 1.3.1 use THE SAME list —
// verified: the installed keg's server/serve_options.py is byte-identical to the
// 1.3.0 kit's. The order reproduces today's resolveSplashPaths argv: host, port,
// key, then the cache axis as the app has always emitted it (persistent-cache,
// max-cache-disk, idle-release), the rest in the engine's help order, ANE last.
private let sharedOptions130_131: [OptionDef] = [
    OptionDef(flag: "--host", key: "host", kind: .value, group: "network",
              defValue: "127.0.0.1", appDefault: "127.0.0.1", alwaysEmit: true),
    OptionDef(flag: "--port", key: "port", kind: .value, group: "network",
              defValue: "8000", alwaysEmit: true),
    OptionDef(flag: "--api-key", key: "api_key", kind: .value, group: "network",
              secret: true, envVar: "SPLASH_API_KEY"),
    OptionDef(flag: "--persistent-cache", key: "persistent_cache", kind: .bool, group: "cache",
              defValue: "false", requires: ["max_cache_disk"]),
    OptionDef(flag: "--max-cache-disk", key: "max_cache_disk", kind: .value, group: "cache",
              defValue: "0"),
    OptionDef(flag: "--idle-release", key: "idle_release", kind: .value, group: "memory",
              defValue: "10m"),
    OptionDef(flag: "--allowed-host", key: "allowed_host", kind: .append, group: "network"),
    OptionDef(flag: "--allowed-origin", key: "allowed_origin", kind: .append, group: "network"),
    OptionDef(flag: "--no-webui", key: "no_webui", kind: .bool, group: "network", defValue: "false"),
    OptionDef(flag: "--max-memory", key: "max_memory", kind: .value, group: "memory", defValue: "auto"),
    OptionDef(flag: "--max-context", key: "max_context", kind: .value, group: "memory", defValue: "auto"),
    OptionDef(flag: "--kv-format", key: "kv_format", kind: .value, group: "memory",
              defValue: "int8", choices: ["int8", "bf16"]),
    OptionDef(flag: "--cache-dir", key: "cache_dir", kind: .value, group: "cache",
              requires: ["persistent_cache"]),
    OptionDef(flag: "--served-model-name", key: "served_model_name", kind: .append, group: "api"),
    OptionDef(flag: "--announce-served-name", key: "announce_served_name", kind: .bool, group: "api",
              defValue: "false", requires: ["served_model_name"]),
    OptionDef(flag: "--default-reasoning-effort", key: "reasoning_effort", kind: .value, group: "api",
              choices: ["none", "minimal", "low", "medium", "high", "xhigh", "max"],
              envVar: "SPLASH_DEFAULT_REASONING_EFFORT"),
    OptionDef(flag: "--max-request-size", key: "max_request_size", kind: .value, group: "requests",
              defValue: "128M"),
    OptionDef(flag: "--max-image-pixels", key: "max_image_pixels", kind: .value, group: "requests",
              defValue: "4194304"),
    OptionDef(flag: "--request-timeout", key: "request_timeout", kind: .value, group: "requests"),
    OptionDef(flag: "--queue-size", key: "queue_size", kind: .value, group: "requests", defValue: "32"),
    OptionDef(flag: "--decode-share", key: "decode_share", kind: .value, group: "requests", defValue: "0.5"),
    OptionDef(flag: "--disable-ane", key: "ane", kind: .bool, group: "requests", defValue: "true"),
    OptionDef(flag: "--allow-idle-sleep", key: "allow_idle_sleep", kind: .bool, group: "requests",
              defValue: "false"),
]

// The 1.3.2 shared set (the real 1.3.2 tag's serve_options.py, diffed against the
// 1.3.1 keg): the same order with the 1.3.2 deltas in place — --max-cache-disk
// default 0 -> auto (<=32G free), + the 4 new flags inserted beside their
// relatives (--state-format after --kv-format, --max-cache-disk-writes after
// --max-cache-disk, the thinking pair after --default-reasoning-effort). The
// engine's cross-checks survive the semantics change: --persistent-cache still
// requires a non-zero --max-cache-disk (the 1.3.2 check is `== 0`, so the
// unset->auto default passes) and --cache-dir still needs --persistent-cache.
private let sharedOptions132: [OptionDef] = [
    OptionDef(flag: "--host", key: "host", kind: .value, group: "network",
              defValue: "127.0.0.1", appDefault: "127.0.0.1", alwaysEmit: true),
    OptionDef(flag: "--port", key: "port", kind: .value, group: "network",
              defValue: "8000", alwaysEmit: true),
    OptionDef(flag: "--api-key", key: "api_key", kind: .value, group: "network",
              secret: true, envVar: "SPLASH_API_KEY"),
    OptionDef(flag: "--persistent-cache", key: "persistent_cache", kind: .bool, group: "cache",
              defValue: "false", requires: ["max_cache_disk"]),
    OptionDef(flag: "--max-cache-disk", key: "max_cache_disk", kind: .value, group: "cache",
              defValue: "auto"),
    OptionDef(flag: "--max-cache-disk-writes", key: "max_cache_disk_writes", kind: .value, group: "cache",
              defValue: "0", requires: ["max_cache_disk"]),
    OptionDef(flag: "--idle-release", key: "idle_release", kind: .value, group: "memory",
              defValue: "10m"),
    OptionDef(flag: "--allowed-host", key: "allowed_host", kind: .append, group: "network"),
    OptionDef(flag: "--allowed-origin", key: "allowed_origin", kind: .append, group: "network"),
    OptionDef(flag: "--no-webui", key: "no_webui", kind: .bool, group: "network", defValue: "false"),
    OptionDef(flag: "--max-memory", key: "max_memory", kind: .value, group: "memory", defValue: "auto"),
    OptionDef(flag: "--max-context", key: "max_context", kind: .value, group: "memory", defValue: "auto"),
    OptionDef(flag: "--kv-format", key: "kv_format", kind: .value, group: "memory",
              defValue: "int8", choices: ["int8", "bf16"]),
    OptionDef(flag: "--state-format", key: "state_format", kind: .value, group: "memory",
              defValue: "fp32", choices: ["fp32", "bf16"]),
    OptionDef(flag: "--cache-dir", key: "cache_dir", kind: .value, group: "cache",
              requires: ["persistent_cache"]),
    OptionDef(flag: "--served-model-name", key: "served_model_name", kind: .append, group: "api"),
    OptionDef(flag: "--announce-served-name", key: "announce_served_name", kind: .bool, group: "api",
              defValue: "false", requires: ["served_model_name"]),
    OptionDef(flag: "--default-reasoning-effort", key: "reasoning_effort", kind: .value, group: "api",
              choices: ["none", "minimal", "low", "medium", "high", "xhigh", "max"],
              envVar: "SPLASH_DEFAULT_REASONING_EFFORT"),
    OptionDef(flag: "--thinking-token-budget", key: "thinking_token_budget", kind: .value, group: "api",
              envVar: "SPLASH_THINKING_TOKEN_BUDGET"),
    OptionDef(flag: "--thinking-end-text", key: "thinking_end_text", kind: .value, group: "api",
              envVar: "SPLASH_THINKING_END_TEXT"),
    OptionDef(flag: "--max-request-size", key: "max_request_size", kind: .value, group: "requests",
              defValue: "128M"),
    OptionDef(flag: "--max-image-pixels", key: "max_image_pixels", kind: .value, group: "requests",
              defValue: "4194304"),
    OptionDef(flag: "--request-timeout", key: "request_timeout", kind: .value, group: "requests"),
    OptionDef(flag: "--queue-size", key: "queue_size", kind: .value, group: "requests", defValue: "32"),
    OptionDef(flag: "--decode-share", key: "decode_share", kind: .value, group: "requests", defValue: "0.5"),
    OptionDef(flag: "--disable-ane", key: "ane", kind: .bool, group: "requests", defValue: "true"),
    OptionDef(flag: "--allow-idle-sleep", key: "allow_idle_sleep", kind: .bool, group: "requests",
              defValue: "false"),
]

// The model trio of each flavor. The model is always identified by its HF id
// regardless of flavor; the on-disk dir is used ONLY by the module flavor (it
// loads the dir positionally, never re-downloading; the launcher downloads).
let moduleModelOptions: [OptionDef] = [
    OptionDef(flag: "--model", key: "model", kind: .value, group: "model",
              alwaysEmit: true, builtFromModel: true),
    OptionDef(flag: "--tokenizer", key: "tokenizer", kind: .value, group: "model",
              alwaysEmit: true, builtFromModel: true),
    OptionDef(flag: "--binary", key: "binary", kind: .value, group: "model",
              alwaysEmit: true, builtFromModel: true),
]

let launcherModelOptions: [OptionDef] = [
    OptionDef(flag: "--model", key: "model", kind: .value, group: "model",
              alwaysEmit: true, builtFromModel: true),
    OptionDef(flag: "--revision", key: "revision", kind: .value, group: "model"),
    OptionDef(flag: "--draft-model", key: "draft_model", kind: .value, group: "model"),
    OptionDef(flag: "--language-only", key: "language_only", kind: .bool, group: "model", defValue: "false"),
    OptionDef(flag: "--offline", key: "offline", kind: .bool, group: "model", defValue: "false"),
]

// The 1.5.0 launcher owns these model-axis flags; neither appears in
// server/serve_options.py. model_dir is derived from the selected local model,
// not an independently editable profile value.
private let launcherModelOptions150 = launcherModelOptions + [
    OptionDef(flag: "--model-dir", key: "model_dir", kind: .value, group: "model", builtFromModel: true),
    OptionDef(flag: "--mmproj", key: "mmproj", kind: .value, group: "model"),
]

/// The 1.3.0 contract: the module flavor. 26 flags = the 23 shared + the model
/// trio. No family registry (1.3.0 predates the DFlash2 registry: a package
/// bakes its draft, an assembly needs draft/config.json).
public let contract130 = VersionContract(
    version: "1.3.0", flavor: .module,
    options: sharedOptions130_131 + moduleModelOptions)

/// The 1.3.1 contract: the launcher flavor. The shared 23 are byte-identical to
/// 1.3.0's; + the launcher model-axis flags, + the 2 verified DFlash2 families
/// (the keg's install/families.py).
public let contract131 = VersionContract(
    version: "1.3.1", flavor: .launcher,
    options: sharedOptions130_131 + launcherModelOptions,
    familyRegistry: [
        "Qwen3.8-27B": "incoai/Qwen3.8-27B-DFlash2",
        "Qwen3.6-35B-A3B": "incoai/Qwen3.6-35B-A3B-DFlash2",
    ],
    familyRules: [
        // verified: the mlx-community/Qwen3.8-27B-4bit config.json on this
        // machine says model_type "qwen3_5", and the engine's registry maps the
        // Qwen3.8-27B family (the repo name alone would mislead).
        FamilyRule(configKey: "model_type", value: "qwen3_5", family: "Qwen3.8-27B"),
    ])

/// The 1.3.2 contract: 1.3.1 + the 4 new flags; --max-cache-disk default
/// auto; --persistent-cache stays a plain store_true on the Python CLI (the
/// "on|off" of the issue matrix is the ENGINE's shape — the server passes it to
/// the binary internally; the app maps UI options to the Python CLI, never to
/// the C++ binary). The 1.3.2 tag's families.py is unchanged from 1.3.1's.
public let contract132 = VersionContract(
    version: "1.3.2", flavor: .launcher,
    options: sharedOptions132 + launcherModelOptions,
    familyRegistry: [
        "Qwen3.8-27B": "incoai/Qwen3.8-27B-DFlash2",
        "Qwen3.6-35B-A3B": "incoai/Qwen3.6-35B-A3B-DFlash2",
    ],
    familyRules: [
        FamilyRule(configKey: "model_type", value: "qwen3_5", family: "Qwen3.8-27B"),
    ])

/// The 1.3.2 shared set as it appears in 1.4.0 (the real 1.4.0 keg's
/// serve_options.py, diffed against the 1.3.2 tag): 1.3.2 + the 4 new flags — the 3 memory budgets
/// (--ple-memory after --max-context, --expert-memory and --sparse-kv-memory
/// beside each other, all default auto) and --verify-rows beside the other
/// request-tuning flags (default auto). Every 1.3.2 flag, group, default and
/// env/secret attribute is unchanged, so the 1.3.2 cross-checks
/// (announce-served-name, persistent-cache, max-cache-disk-writes, cache-dir)
/// still hold verbatim.
private let sharedOptions140: [OptionDef] = sharedOptions132 + [
    OptionDef(flag: "--ple-memory", key: "ple_memory", kind: .value, group: "memory", defValue: "auto"),
    OptionDef(flag: "--expert-memory", key: "expert_memory", kind: .value, group: "memory", defValue: "auto"),
    OptionDef(flag: "--sparse-kv-memory", key: "sparse_kv_memory", kind: .value, group: "memory", defValue: "auto"),
    OptionDef(flag: "--verify-rows", key: "verify_rows", kind: .value, group: "requests",
              defValue: "auto", choices: ["auto", "all"]),
]

/// The 1.4.0 contract: 1.3.2 + the 4 new flags + the Qwen3.8-Flash-Next family.
/// The 1.4.0 tag's families.py adds the Flash-Next family (its DFlash2 draft
/// incoai/Qwen3.8-Flash-Next-DFlash2); the target model's config.json says
/// model_type "qwen4_exp" (verified against Qwen/Qwen3.8-Flash-Next and the
/// mlx-community 4bit quant on the Hub), so the rule maps it — the repo name
/// alone would be ambiguous. The engine detects the family itself at load;
/// the rule only pre-resolves the draft for the offline-cache check.
public let contract140 = VersionContract(
    version: "1.4.0", flavor: .launcher,
    options: sharedOptions140 + launcherModelOptions,
    familyRegistry: [
        "Qwen3.8-27B": "incoai/Qwen3.8-27B-DFlash2",
        "Qwen3.6-35B-A3B": "incoai/Qwen3.6-35B-A3B-DFlash2",
        "Qwen3.8-Flash-Next": "incoai/Qwen3.8-Flash-Next-DFlash2",
    ],
    familyRules: [
        FamilyRule(configKey: "model_type", value: "qwen3_5", family: "Qwen3.8-27B"),
        FamilyRule(configKey: "model_type", value: "qwen4_exp", family: "Qwen3.8-Flash-Next"),
    ])

/// The 1.4.1 contract: 1.4.0's option table verbatim (the real 1.4.1 keg's
/// server/serve_options.py is byte-identical to the 1.4.0 keg's) + two new
/// - `Qwen3.5-122B-A10B` (its fine-tune Ornith-1.5-122B is the family too,
///   the draft released for it the family's): the target's config.json says
///   model_type "qwen3_5_moe" (verified against Qwen/Qwen3.5-122B-A10B on the
///   Hub; the flat "qwen3_5" value stays Qwen3.8-27B — the two families are
///   distinct by MoE, as the engine's layouts are).
/// - `Flint`: the target's config.json says model_type "flint" (verified
///   against RecursiveSI/flint on the Hub). The 1.4.1 families.py marks it
///   vision=False — its models serve text only whatever their repository
///   holds, so the engine's --language-only behavior needs no app-side
///   rule: the family itself is text-only.
/// The engine detects the family from the model config at load (upstream's
/// model-check); the rules only pre-resolve the draft for the offline-cache
/// check.
public let contract141 = VersionContract(
    version: "1.4.1", flavor: .launcher,
    options: sharedOptions140 + launcherModelOptions,
    familyRegistry: [
        "Qwen3.8-27B": "incoai/Qwen3.8-27B-DFlash2",
        "Qwen3.6-35B-A3B": "incoai/Qwen3.6-35B-A3B-DFlash2",
        "Qwen3.5-122B-A10B": "incoai/Ornith-1.5-122B-DFlash2",
        "Qwen3.8-Flash-Next": "incoai/Qwen3.8-Flash-Next-DFlash2",
        "Flint": "incoai/Flint-DFlash2",
    ],
    familyRules: [
        FamilyRule(configKey: "model_type", value: "qwen3_5", family: "Qwen3.8-27B"),
        FamilyRule(configKey: "model_type", value: "qwen3_5_moe", family: "Qwen3.5-122B-A10B"),
        FamilyRule(configKey: "model_type", value: "qwen4_exp", family: "Qwen3.8-Flash-Next"),
        FamilyRule(configKey: "model_type", value: "flint", family: "Flint"),
    ])

/// 1.5.0: serve_options.py and families.py are byte-identical to 1.4.1.
/// The launcher adds --model-dir (local GGUF/MLX preparation without Hub)
/// and --mmproj (an optional GGUF vision projector). In local-dir mode the
/// draft must be a local directory if explicitly set; --revision is invalid.
public let contract150 = VersionContract(
    version: "1.5.0", flavor: .launcher,
    options: sharedOptions140 + launcherModelOptions150,
    familyRegistry: contract141.familyRegistry,
    familyRules: contract141.familyRules)

/// 1.6.1: the shared table adds exactly one launcher flag, --activations
/// (group requests, choices auto|bf16, default auto — the server's
/// engine_argv/EngineArgument mechanism and needs: capability facts are
/// server-side pass-through to the C++ engine, never part of the launcher CLI
/// the app builds argv for). families.py adds per-family option_report facts
/// (hand-authored below from the keg's report; D17: validation data).
public let contract161 = VersionContract(
    version: "1.6.1", flavor: .launcher,
    options: (sharedOptions140 + [
        OptionDef(flag: "--activations", key: "activations", kind: .value, group: "requests",
                  defValue: "auto", choices: ["auto", "bf16"]),
    ]) + launcherModelOptions150,
    familyRegistry: contract150.familyRegistry,
    familyRules: contract150.familyRules,
    familyOptionFacts: [
        // The real 1.6.1 keg's install/families.py option_report (byte-for-byte).
        "Qwen3.8-27B": FamilyOptionFacts(
            unusable: ["--ple-memory", "--expert-memory", "--sparse-kv-memory", "--verify-rows"],
            contextTokens: 262144, maxContextTokens: 1010000),
        "Qwen3.6-35B-A3B": FamilyOptionFacts(
            unusable: ["--ple-memory", "--sparse-kv-memory", "--disable-ane"],
            contextTokens: 262144, maxContextTokens: 1010000),
        "Qwen3.5-122B-A10B": FamilyOptionFacts(
            unusable: ["--ple-memory", "--sparse-kv-memory", "--disable-ane"],
            contextTokens: 262144, maxContextTokens: 1010000),
        "Qwen3.8-Flash-Next": FamilyOptionFacts(
            unusable: ["--disable-ane"],
            contextTokens: 262144, maxContextTokens: 1010000),
        "Flint": FamilyOptionFacts(
            unusable: ["--ple-memory", "--sparse-kv-memory", "--state-format",
                       "--default-reasoning-effort", "--thinking-token-budget",
                       "--thinking-end-text", "--max-image-pixels", "--disable-ane",
                       "--language-only"],
            contextTokens: 262144, maxContextTokens: 262144),
    ])

// The 1.7.0 shared set (the real 1.7.0 keg's serve_options.py, diffed against
// the 1.6.1 baseline): the same 30 flags with 3 new ones — --cached-states
// beside --state-format (choices int8|exact, default int8; both need the
// recurrent_state family fact, which per-family gating encodes, not a
// requires list), --reasoning-effort before --default-reasoning-effort (the
// engine's check_serve_arguments hard-errors when BOTH are set — buildArgv
// enforces the exclusivity by dropping --default-reasoning-effort with a
// warning), and --chat-template-file after --thinking-end-text (unset = the
// model's own template). --host additionally accepts unix:PATH; the app never
// binds a socket (it polls over HTTP), so the flag is unchanged and unix:PATH
// is unsupported by the app (reviewed, not adopted). --verify-rows loses its
// needs=experts (usable by all five families now) — its OptionDef is
// unchanged. families.py is byte-identical to 1.6.1's.
// sharedOptions140 already carries the 1.4.0 deltas (ple/expert/sparse-kv,
// verify-rows) and contract161 adds --activations on top; the 1.7.0 deltas
// are the 3 new flags appended beside their relatives' slot in the table.
private let sharedOptions170 = (sharedOptions140 + [
    OptionDef(flag: "--activations", key: "activations", kind: .value, group: "requests",
              defValue: "auto", choices: ["auto", "bf16"]),
]) + [
    OptionDef(flag: "--cached-states", key: "cached_states", kind: .value, group: "memory",
              defValue: "int8", choices: ["int8", "exact"]),
    OptionDef(flag: "--reasoning-effort", key: "forced_reasoning_effort", kind: .value, group: "api",
              choices: ["none", "minimal", "low", "medium", "high", "xhigh", "max"],
              envVar: "SPLASH_REASONING_EFFORT"),
    OptionDef(flag: "--chat-template-file", key: "chat_template_file", kind: .value, group: "api"),
]

// The 1.7.1 shared set (the real 1.7.1 keg's serve_options.py, diffed against
// the 1.7.0 keg): the same 37 flags with 3 new ones, all per-profile options
// the app adopts —
// - --sampling-default (api, repeatable NAME=VALUE, no default): the value a
//   request gets when it sets none, for the 7 sampling fields (temperature,
//   top_p, top_k, presence_penalty, frequency_penalty, repetition_penalty,
//   min_p). The engine refuses out-of-range values at start (and per request)
//   with the same rule; the app validates the same shapes at save time so a
//   bad value never reaches a launch, and the engine's cross-check is the
//   backstop for a hand-edited config.json.
// - --max-concurrent-requests (requests, 1-8, default 4): the requests the
//   engine runs at once (ExecutionLimits::defaultLanes); more answer more
//   clients together, each a little slower, and take memory for their states
//   and arenas.
// - --recalibrate-ane (requests, store_true): re-run the Neural Engine's long-
//   prompt calibration at this start instead of reusing the one this Mac kept.
//   It is gated per family (needs=dense_ffn) exactly like --disable-ane, and
//   the engine's check_serve_arguments hard-errors it together with
//   --disable-ane; buildArgv enforces that exclusivity (warn, never block).
// families.py is byte-identical to 1.7.0's, and its option_report is the
// 1.7.0 report plus --recalibrate-ane in the unusable list of every family
// whose dense_ffn fact is missing (all except Qwen3.8-27B, executed against
// the 1.7.1 keg).
private let sharedOptions171 = sharedOptions170 + [
    OptionDef(flag: "--sampling-default", key: "sampling_defaults", kind: .append, group: "api"),
    OptionDef(flag: "--max-concurrent-requests", key: "max_concurrent_requests", kind: .value,
              group: "requests", defValue: "4", choices: ["1", "2", "3", "4", "5", "6", "7", "8"]),
    OptionDef(flag: "--recalibrate-ane", key: "recalibrate_ane", kind: .bool, group: "requests",
              defValue: "false"),
]

/// 1.7.0: the shared table adds exactly 3 flags over 1.6.1 --cached-states,
/// --reasoning-effort and --chat-template-file (see sharedOptions170); the
/// family registry and config rules are 1.6.1's (families.py is byte-identical).
/// The per-family facts are the real 1.7.0 keg's install/families.py
/// option_report (byte-for-byte, executed against the keg): --verify-rows
/// left Qwen3.8-27B's unusable list (its needs=experts was removed, so it is
/// usable by all five families now) and --cached-states (needs
/// recurrent_state) joined Flint's list — Flint is the only family without
/// recurrent state, as its --state-format entry already showed in 1.6.1.
public let contract170 = VersionContract(
    version: "1.7.0", flavor: .launcher,
    options: sharedOptions170 + launcherModelOptions150,
    familyRegistry: contract161.familyRegistry,
    familyRules: contract161.familyRules,
    familyOptionFacts: [
        // The real 1.7.0 keg's install/families.py option_report (byte-for-byte).
        "Qwen3.8-27B": FamilyOptionFacts(
            unusable: ["--ple-memory", "--expert-memory", "--sparse-kv-memory"],
            contextTokens: 262144, maxContextTokens: 1010000),
        "Qwen3.6-35B-A3B": FamilyOptionFacts(
            unusable: ["--ple-memory", "--sparse-kv-memory", "--disable-ane"],
            contextTokens: 262144, maxContextTokens: 1010000),
        "Qwen3.5-122B-A10B": FamilyOptionFacts(
            unusable: ["--ple-memory", "--sparse-kv-memory", "--disable-ane"],
            contextTokens: 262144, maxContextTokens: 1010000),
        "Qwen3.8-Flash-Next": FamilyOptionFacts(
            unusable: ["--disable-ane"],
            contextTokens: 262144, maxContextTokens: 1010000),
        "Flint": FamilyOptionFacts(
            unusable: ["--ple-memory", "--sparse-kv-memory", "--state-format",
                       "--cached-states", "--reasoning-effort", "--default-reasoning-effort",
                       "--thinking-token-budget", "--thinking-end-text", "--max-image-pixels",
                       "--disable-ane", "--language-only"],
            contextTokens: 262144, maxContextTokens: 262144),
    ])
/// 1.7.1: the shared table adds exactly 3 flags over 1.7.0 --sampling-default
/// (repeatable NAME=VALUE), --max-concurrent-requests (1-8, default 4) and
/// --recalibrate-ane (store_true; see sharedOptions171). The family registry
/// and config rules are 1.7.0's (families.py is byte-identical). The
/// per-family facts are the real 1.7.1 keg's install/families.py
/// option_report, executed against the keg: over the 1.7.0 lists,
/// --recalibrate-ane joined the unusable list of every family WITHOUT the
/// dense_ffn fact — Qwen3.6-35B-A3B, Qwen3.5-122B-A10B, Qwen3.8-Flash-Next
/// and Flint — while Qwen3.8-27B (the only dense-FFN family) keeps using it.
public let contract171 = VersionContract(
    version: "1.7.1", flavor: .launcher,
    options: sharedOptions171 + launcherModelOptions150,
    familyRegistry: contract170.familyRegistry,
    familyRules: contract170.familyRules,
    familyOptionFacts: [
        // The real 1.7.1 keg's install/families.py option_report (executed).
        "Qwen3.8-27B": FamilyOptionFacts(
            unusable: ["--ple-memory", "--expert-memory", "--sparse-kv-memory"],
            contextTokens: 262144, maxContextTokens: 1010000),
        "Qwen3.6-35B-A3B": FamilyOptionFacts(
            unusable: ["--ple-memory", "--sparse-kv-memory", "--disable-ane", "--recalibrate-ane"],
            contextTokens: 262144, maxContextTokens: 1010000),
        "Qwen3.5-122B-A10B": FamilyOptionFacts(
            unusable: ["--ple-memory", "--sparse-kv-memory", "--disable-ane", "--recalibrate-ane"],
            contextTokens: 262144, maxContextTokens: 1010000),
        "Qwen3.8-Flash-Next": FamilyOptionFacts(
            unusable: ["--disable-ane", "--recalibrate-ane"],
            contextTokens: 262144, maxContextTokens: 1010000),
        "Flint": FamilyOptionFacts(
            unusable: ["--ple-memory", "--sparse-kv-memory", "--state-format",
                       "--cached-states", "--reasoning-effort", "--default-reasoning-effort",
                       "--thinking-token-budget", "--thinking-end-text", "--max-image-pixels",
                       "--disable-ane", "--recalibrate-ane", "--language-only"],
            contextTokens: 262144, maxContextTokens: 262144),
    ])

// The 1.7.2 shared set: the real 1.7.2 keg's serve_options.py, diffed against
// the 1.7.1 keg — the same 40 flags in the same order, NO new flags, and no
// cross-check change (check_serve_arguments is unchanged). The file's deltas
// are two needs= renames and help text only: --thinking-token-budget and
// --thinking-end-text now need the prompt_switches_reasoning family fact (the
// request's effort TURNING the model's reasoning on and off) instead of
// reasoning_switch (reaching the model). Qwen's format satisfies both facts
// and Flint's satisfies neither, so the five 1.7.1 families' unusable lists
// are unchanged; the rename matters only for the new family, whose format
// tells the model the effort but still opens its own reasoning. --activations'
// help gains the Q8_0 round note (no OptionDef change: auto|bf16).
private let sharedOptions172 = sharedOptions171

/// 1.7.2: the shared table is 1.7.1's (no new launcher flags — see
/// sharedOptions172); the family registry and config rules gain the new
/// Inkling-2-Mini family (install/families.py: ModelFamily "Inkling-2-Mini",
/// the incoai/Inkling-2-Mini-DFlash2 draft, the INKLING2 chat format;
/// config.json model_type "inkling2_loop", verified against the real
/// thinkingmachines/Inkling-2-Mini config.json on the Hub). The per-family
/// facts are the real 1.7.2 keg's install/families.py option_report,
/// executed: the five 1.7.1 lists unchanged, plus Inkling-2-Mini — in 1.7.2
/// its vision tower is not served yet, it has no recurrent state, and its
/// prompt tells the effort without switching the reasoning, so
/// --thinking-token-budget, --thinking-end-text, --max-image-pixels and
/// --language-only are unusable for it; its native window is 1010000, no YaRN
/// past it. (1.7.3 later serves the tower — contract173 carries that fact.)
public let contract172 = VersionContract(
    version: "1.7.2", flavor: .launcher,
    options: sharedOptions172 + launcherModelOptions150,
    familyRegistry: contract171.familyRegistry
        .merging(["Inkling-2-Mini": "incoai/Inkling-2-Mini-DFlash2"], uniquingKeysWith: { $1 }),
    familyRules: contract171.familyRules + [
        FamilyRule(configKey: "model_type", value: "inkling2_loop", family: "Inkling-2-Mini"),
    ],
    familyOptionFacts: [
        // The real 1.7.2 keg's install/families.py option_report (executed).
        "Qwen3.8-27B": FamilyOptionFacts(
            unusable: ["--ple-memory", "--expert-memory", "--sparse-kv-memory"],
            contextTokens: 262144, maxContextTokens: 1010000),
        "Qwen3.6-35B-A3B": FamilyOptionFacts(
            unusable: ["--ple-memory", "--sparse-kv-memory", "--disable-ane", "--recalibrate-ane"],
            contextTokens: 262144, maxContextTokens: 1010000),
        "Qwen3.5-122B-A10B": FamilyOptionFacts(
            unusable: ["--ple-memory", "--sparse-kv-memory", "--disable-ane", "--recalibrate-ane"],
            contextTokens: 262144, maxContextTokens: 1010000),
        "Qwen3.8-Flash-Next": FamilyOptionFacts(
            unusable: ["--disable-ane", "--recalibrate-ane"],
            contextTokens: 262144, maxContextTokens: 1010000),
        "Flint": FamilyOptionFacts(
            unusable: ["--ple-memory", "--sparse-kv-memory", "--state-format",
                       "--cached-states", "--reasoning-effort", "--default-reasoning-effort",
                       "--thinking-token-budget", "--thinking-end-text", "--max-image-pixels",
                       "--disable-ane", "--recalibrate-ane", "--language-only"],
            contextTokens: 262144, maxContextTokens: 262144),
        "Inkling-2-Mini": FamilyOptionFacts(
            unusable: ["--ple-memory", "--sparse-kv-memory", "--state-format",
                       "--cached-states", "--thinking-token-budget", "--thinking-end-text",
                       "--max-image-pixels", "--disable-ane", "--recalibrate-ane", "--language-only"],
            contextTokens: 1010000, maxContextTokens: 1010000),
    ])

// 1.7.3: no new launcher flags — the shared table is 1.7.2's. The real keg's
// serve_options.py differs by the --max-image-pixels help string only (a
// mention of the Inkling-2-Mini patch), which the s2b parser does not read;
// the s2b fixture of the real 1.7.3 file pins the parsed table.
private let sharedOptions173 = sharedOptions172

// The 1.7.4 shared set (the real 1.7.4 keg's serve_options.py, diffed against
// the 1.7.3 tag): the 37 shared flags plus two new ones, appended as every
// set since 1.4.0 appends its additions — --weights (memory, choices
// original|auto, default original: the model's files load as stored; auto
// loads the BF16/F16 projections, experts and output head in the engine-picked
// form, about half the memory — how 1.7.3 loaded a checkpoint) and
// --shutdown-timeout (requests, a duration of at most 15s or 0/off, default
// 5s: on a stop the running requests get to finish while new and waiting ones
// get 503; the app's own stop waits 30s, so the engine's 15s cap fits inside
// it). In the engine's file they sit beside their relatives (--weights
// between --sparse-kv-memory and --kv-format, --shutdown-timeout between
// --request-timeout and --queue-size — pinned by the fixture). The
// --activations dict drops its `default="auto"`: the engine default is now
// PER-FAMILY (its family facts — Inkling-2 bf16, every other model auto),
// which the contract carries in FamilyOptionFacts.defaultActivations; the
// OptionDef keeps defValue "auto" (the engine's own words for the other
// families, and the fallback for an unknown family). Help-only changes
// elsewhere (--max-cache-disk-writes, --sampling-default docstring) are
// outside the s2b parser's scope.
private let sharedOptions174 = sharedOptions173 + [
    OptionDef(flag: "--weights", key: "weights", kind: .value, group: "memory",
              defValue: "original", choices: ["original", "auto"]),
    OptionDef(flag: "--shutdown-timeout", key: "shutdown_timeout", kind: .value,
              group: "requests", defValue: "5"),
]

/// 1.7.3: the shared table is 1.7.2's (no new launcher flags — see
/// sharedOptions173); the family registry and config rules are 1.7.2's. The
/// per-family facts are the real 1.7.3 keg's install/families.py option_report,
/// executed: every family unchanged except Inkling-2-Mini, which now serves its
/// vision tower (projectors beside the GGUF/MLX checkpoints, a text-only
/// fallback for conversions without one), so --max-image-pixels and
/// --language-only leave its unusable list; its window stays 1010000.
public let contract173 = VersionContract(
    version: "1.7.3", flavor: .launcher,
    options: sharedOptions173 + launcherModelOptions150,
    familyRegistry: contract172.familyRegistry,
    familyRules: contract172.familyRules,
    familyOptionFacts: [
        // The real 1.7.3 keg's install/families.py option_report (executed).
        "Qwen3.8-27B": FamilyOptionFacts(
            unusable: ["--ple-memory", "--expert-memory", "--sparse-kv-memory"],
            contextTokens: 262144, maxContextTokens: 1010000),
        "Qwen3.6-35B-A3B": FamilyOptionFacts(
            unusable: ["--ple-memory", "--sparse-kv-memory", "--disable-ane", "--recalibrate-ane"],
            contextTokens: 262144, maxContextTokens: 1010000),
        "Qwen3.5-122B-A10B": FamilyOptionFacts(
            unusable: ["--ple-memory", "--sparse-kv-memory", "--disable-ane", "--recalibrate-ane"],
            contextTokens: 262144, maxContextTokens: 1010000),
        "Qwen3.8-Flash-Next": FamilyOptionFacts(
            unusable: ["--disable-ane", "--recalibrate-ane"],
            contextTokens: 262144, maxContextTokens: 1010000),
        "Flint": FamilyOptionFacts(
            unusable: ["--ple-memory", "--sparse-kv-memory", "--state-format",
                       "--cached-states", "--reasoning-effort", "--default-reasoning-effort",
                       "--thinking-token-budget", "--thinking-end-text", "--max-image-pixels",
                       "--disable-ane", "--recalibrate-ane", "--language-only"],
            contextTokens: 262144, maxContextTokens: 262144),
        "Inkling-2-Mini": FamilyOptionFacts(
            unusable: ["--ple-memory", "--sparse-kv-memory", "--state-format",
                       "--cached-states", "--thinking-token-budget", "--thinking-end-text",
                       "--disable-ane", "--recalibrate-ane"],
            contextTokens: 1010000, maxContextTokens: 1010000),
    ])


// 1.7.4: the shared table adds exactly 2 flags over 1.7.3 — --weights and
// --shutdown-timeout (see sharedOptions174). The family registry and config
// rules are 1.7.3's (install/families.py adds no family: the 1.7.4 diff is
// the per-family sampling/activations report keys and a comment only). The
// per-family facts are the real 1.7.4 keg's install/families.py
// option_report, executed against the keg: every 1.7.3 unusable list and
// context window unchanged (no new needs= facts, no needs= renames), plus the
// report's new `activations` key — the family's --activations default:
// Inkling-2-Mini bf16, every other family auto.
public let contract174 = VersionContract(
    version: "1.7.4", flavor: .launcher,
    options: sharedOptions174 + launcherModelOptions150,
    familyRegistry: contract173.familyRegistry,
    familyRules: contract173.familyRules,
    familyOptionFacts: [
        // The real 1.7.4 keg's install/families.py option_report (executed).
        "Qwen3.8-27B": FamilyOptionFacts(
            unusable: ["--ple-memory", "--expert-memory", "--sparse-kv-memory"],
            contextTokens: 262144, maxContextTokens: 1010000, defaultActivations: "auto"),
        "Qwen3.6-35B-A3B": FamilyOptionFacts(
            unusable: ["--ple-memory", "--sparse-kv-memory", "--disable-ane", "--recalibrate-ane"],
            contextTokens: 262144, maxContextTokens: 1010000, defaultActivations: "auto"),
        "Qwen3.5-122B-A10B": FamilyOptionFacts(
            unusable: ["--ple-memory", "--sparse-kv-memory", "--disable-ane", "--recalibrate-ane"],
            contextTokens: 262144, maxContextTokens: 1010000, defaultActivations: "auto"),
        "Qwen3.8-Flash-Next": FamilyOptionFacts(
            unusable: ["--disable-ane", "--recalibrate-ane"],
            contextTokens: 262144, maxContextTokens: 1010000, defaultActivations: "auto"),
        "Flint": FamilyOptionFacts(
            unusable: ["--ple-memory", "--sparse-kv-memory", "--state-format",
                       "--cached-states", "--reasoning-effort", "--default-reasoning-effort",
                       "--thinking-token-budget", "--thinking-end-text", "--max-image-pixels",
                       "--disable-ane", "--recalibrate-ane", "--language-only"],
            contextTokens: 262144, maxContextTokens: 262144, defaultActivations: "auto"),
        "Inkling-2-Mini": FamilyOptionFacts(
            unusable: ["--ple-memory", "--sparse-kv-memory", "--state-format",
                       "--cached-states", "--thinking-token-budget", "--thinking-end-text",
                       "--disable-ane", "--recalibrate-ane"],
            contextTokens: 1010000, maxContextTokens: 1010000, defaultActivations: "bf16"),
    ])

// The 1.7.5 shared set (the real 1.7.5 keg's serve_options.py, diffed against
// the 1.7.4 keg): the same 39 flags plus one new one, appended as every set
// since 1.4.0 appends its additions — --cache-history-spacing (cache, a token
// count from 4096 up with a K/M suffix, default 8192): how far apart the SSD
// cache writes the points of a conversation's earlier turns once it goes on —
// a turn regenerated or edited there recomputes from the nearest point
// written, so a smaller spacing recomputes less and writes more. In the
// engine's file it sits beside its relatives (between --max-cache-disk-writes
// and --persistent-cache — pinned by the fixture). The engine's
// check_serve_arguments hard-errors a NON-DEFAULT spacing with the SSD cache
// off (--max-cache-disk 0), which the requires list encodes: at its default
// the flag is omitted from argv anyway, and an explicit "0" is the disabled
// state. The 1.7.5 file also refactors the --max-context parser into a shared
// _token_count helper (behavior identical) — no OptionDef change.
private let sharedOptions175 = sharedOptions174 + [
    OptionDef(flag: "--cache-history-spacing", key: "cache_history_spacing", kind: .value,
              group: "cache", defValue: "8192", requires: ["max_cache_disk"]),
]

// The 1.7.6 shared set: the real 1.7.6 keg's serve_options.py, diffed against
// the 1.7.5 keg — the SAME 40 flags, no new ones. The file's deltas are a
// ceiling rename and help text only: MAX_YARN_CONTEXT_TOKENS (1010000) becomes
// MAX_CONTEXT_TOKENS (1048576) — --max-context and --cache-history-spacing now
// take up to 1,048,576 tokens (Qwen4-35B-A3B's native window, the most any
// family serves); --ple-memory's and --sparse-kv-memory's help name both
// block-sparse families (Qwen3.8-Flash-Next, Qwen4-35B-A3B). No OptionDef
// change: the per-family ceilings carry the new maximum (Qwen4-35B-A3B's
// facts say 1048576; the 1.7.5-era families keep 1010000, as the engine
// reports them).
private let sharedOptions176 = sharedOptions175

// The 1.7.7 shared set (the real 1.7.7 keg's serve_options.py, diffed against
// the 1.7.6 keg): the same 40 flags plus one new one, appended as every set
// since 1.4.0 appends its additions — --loop-adapter (requests, a folder
// holding loop_adapter_mlx.json and .safetensors, as Looped-Qwen4-35B-A3B
// ships them, default none): runs the loop it names over a Qwen4-35B-A3B
// target, its middle layers two or three times a token with the KV and state
// of each pass. The engine's own parser (parse_loop_adapter) validates the
// folder at start — a folder without the manifest, or an adapter on a
// non-Qwen4 target ("a loop adapter runs on a Qwen4 target alone"), fails
// the start recoverably (the error modal), so the app carries no hand-built
// validation (and a GGUF target has no config.json, so the family is
// unknown at plan time anyway). In the engine's file it sits beside its
// relatives (between --activations and --verify-rows — pinned by the
// fixture). The file's other deltas are the reasoning-effort parser
// normalizing "off" to "none" (named_effort — the Qwen4 template's name for
// it) and their help text: the OptionDefs' choices (the canonical 7
// efforts) are unchanged, and the app never emits "off".
private let sharedOptions177 = sharedOptions176 + [
    OptionDef(flag: "--loop-adapter", key: "loop_adapter", kind: .value, group: "requests"),
]

// The 1.7.8 shared set (the real 1.7.8 keg's serve_options.py, diffed against
// the 1.7.7 keg): the same 41 flags plus one new one, appended as every set
// since 1.4.0 appends its additions — --strict-thinking (api, store_true,
// default False, env SPLASH_STRICT_THINKING): while a request's thinking is
// open, never end its output on a stop token — some reasoning models end a
// turn inside their thinking, which leaves an answer of reasoning alone (the
// release's "finish thinking"). The engine gates it on the
// prompt_switches_reasoning family fact (needs=), so Flint and Inkling-2-Mini
// report it unusable and the plan drops it there; the other five families use
// it. In the engine's file it sits beside its relatives (between
// --thinking-token-budget and --thinking-end-text — pinned by the fixture).
// The file's other delta is --loop-adapter: it now takes a Hub repository
// folder as OWNER/REPO:FOLDER (the launcher downloads it into the Hub cache
// and starts the server with it as a local folder) beside the local-folder
// form, and gains needs="loops" — only Qwen4-35B-A3B runs looped passes, so
// every other family's report lists it unusable (the contract carries that in
// its facts; the OptionDef is unchanged — a free-form value either way, the
// engine's start-time parse is the validator).
private let sharedOptions178 = sharedOptions177 + [
    OptionDef(flag: "--strict-thinking", key: "strict_thinking", kind: .bool, group: "api",
              defValue: "false", envVar: "SPLASH_STRICT_THINKING"),
]

// 1.7.5: the shared table adds exactly 1 flag over 1.7.4 —
// --cache-history-spacing (see sharedOptions175). The family registry and
// config rules are 1.7.4's (install/families.py is byte-identical — the
// 1.7.5 diff is the SSD-cache spacing flag, the prefix-cache release fix,
// scheduling and engine internals: the new Ternary Bonsai 2.5 27B model
// serves as its Qwen3.8-27B-family cousin, so it needs no new family). The
// per-family facts are the real 1.7.5 keg's install/families.py
// option_report, executed: byte-for-byte 1.7.4's (no new needs= fact, no
// window/activations change).
public let contract175 = VersionContract(
    version: "1.7.5", flavor: .launcher,
    options: sharedOptions175 + launcherModelOptions150,
    familyRegistry: contract174.familyRegistry,
    familyRules: contract174.familyRules,
    familyOptionFacts: contract174.familyOptionFacts)

// 1.7.6: the shared table is 1.7.5's (no new flags — see sharedOptions176).
// The family registry and config rules gain the Qwen4-35B-A3B family
// (install/families.py: ModelFamily "Qwen4-35B-A3B", RadixArk's causal
// DFlash2 draft, the QWEN chat format, Qwen's sampling): the model's
// config.json says model_type "qwen4_moe" (verified against
// Qwen/Qwen4-35B-A3B, mlx-community/Qwen4-35B-A3B-4bit and
// unsloth/Qwen4-35B-A3B-MLX-4bit on the Hub — all three say qwen4_moe, their
// text/vision sub-configs qwen4_moe_text / qwen4_moe_vision). The flat
// "qwen4_exp" value stays Qwen3.8-Flash-Next's — the two families are
// distinct (that config predates the Qwen4 release). GGUF repos carry no
// config.json (unsloth's and ggml-org's do not), so a GGUF target is
// `unknown` at plan time and the engine decides, as for every other GGUF
// model. The per-family facts are the real 1.7.6 keg's install/families.py
// option_report, executed: the six 1.7.5 lists unchanged, plus
// Qwen4-35B-A3B — a block-sparse family (it keeps --ple-memory and
// --sparse-kv-memory), no ANE pair, a native 1,048,576-token window with no
// YaRN past it, and its engine-default --activations is bf16 (as Inkling-2's
// — the int8-activation paths move its next tokens most, so the engine keeps
// them in bf16 unless --activations says auto). Its Qwen4 chat template
// takes xhigh|high|low|off alone; the engine renders the other efforts onto
// that set server-side (medium -> high, max -> xhigh, ...), so the app's
// fixed 7-way effort choices ride through unchanged.
public let contract176 = VersionContract(
    version: "1.7.6", flavor: .launcher,
    options: sharedOptions176 + launcherModelOptions150,
    familyRegistry: contract175.familyRegistry
        .merging(["Qwen4-35B-A3B": "RadixArk/Qwen4-35B-A3B-Dflash2"], uniquingKeysWith: { $1 }),
    familyRules: contract175.familyRules + [
        FamilyRule(configKey: "model_type", value: "qwen4_moe", family: "Qwen4-35B-A3B"),
    ],
    familyOptionFacts: (contract175.familyOptionFacts ?? [:]).merging(
        ["Qwen4-35B-A3B": FamilyOptionFacts(
            unusable: ["--disable-ane", "--recalibrate-ane"],
            contextTokens: 1048576, maxContextTokens: 1048576, defaultActivations: "bf16")],
        uniquingKeysWith: { $1 }))

// 1.7.7: the shared table adds exactly 1 flag over 1.7.6 — --loop-adapter
// (see sharedOptions177). The family registry and config rules are 1.7.6's
// (install/families.py is byte-identical — the 1.7.7 diff is the
// loop-adapter flag, the reasoning-effort "off" alias, reply-state caching,
// community-GGUF loading, and the download/serving reliability fixes: no
// new family). The per-family facts are the real 1.7.7 keg's
// install/families.py option_report, executed: 1.7.6's byte-for-byte — no
// needs= fact names --loop-adapter, so it lands in no family's unusable
// list, and no window/activations change.
public let contract177 = VersionContract(
    version: "1.7.7", flavor: .launcher,
    options: sharedOptions177 + launcherModelOptions150,
    familyRegistry: contract176.familyRegistry,
    familyRules: contract176.familyRules,
    familyOptionFacts: contract176.familyOptionFacts)

// 1.7.8: the shared table adds exactly 1 flag over 1.7.7 — --strict-thinking
// (see sharedOptions178). The family registry and config rules are 1.7.7's
// (install/families.py adds no family — its diff is the new `loops` family
// fact, True for Qwen4-35B-A3B alone, which the executed report encodes).
// The per-family facts are the real 1.7.8 keg's install/families.py
// option_report, executed against the keg (the engine facts from its
// `families` command): over 1.7.6's lists, --loop-adapter (needs=loops)
// joined every family's unusable list EXCEPT Qwen4-35B-A3B — the one family
// whose models run a looped adapter's passes — and --strict-thinking (needs
// prompt_switches_reasoning) joined Flint's and Inkling-2-Mini's (their chat
// formats tell the model the effort without switching the reasoning).
public let contract178 = VersionContract(
    version: "1.7.8", flavor: .launcher,
    options: sharedOptions178 + launcherModelOptions150,
    familyRegistry: contract177.familyRegistry,
    familyRules: contract177.familyRules,
    familyOptionFacts: [
        // The real 1.7.8 keg's install/families.py option_report (executed).
        "Qwen3.8-27B": FamilyOptionFacts(
            unusable: ["--ple-memory", "--expert-memory", "--sparse-kv-memory", "--loop-adapter"],
            contextTokens: 262144, maxContextTokens: 1010000, defaultActivations: "auto"),
        "Qwen3.6-35B-A3B": FamilyOptionFacts(
            unusable: ["--ple-memory", "--sparse-kv-memory", "--disable-ane", "--recalibrate-ane", "--loop-adapter"],
            contextTokens: 262144, maxContextTokens: 1010000, defaultActivations: "auto"),
        "Qwen3.5-122B-A10B": FamilyOptionFacts(
            unusable: ["--ple-memory", "--sparse-kv-memory", "--disable-ane", "--recalibrate-ane", "--loop-adapter"],
            contextTokens: 262144, maxContextTokens: 1010000, defaultActivations: "auto"),
        "Qwen3.8-Flash-Next": FamilyOptionFacts(
            unusable: ["--disable-ane", "--recalibrate-ane", "--loop-adapter"],
            contextTokens: 262144, maxContextTokens: 1010000, defaultActivations: "auto"),
        "Qwen4-35B-A3B": FamilyOptionFacts(
            unusable: ["--disable-ane", "--recalibrate-ane"],
            contextTokens: 1048576, maxContextTokens: 1048576, defaultActivations: "bf16"),
        "Flint": FamilyOptionFacts(
            unusable: ["--ple-memory", "--sparse-kv-memory", "--state-format",
                       "--cached-states", "--reasoning-effort", "--default-reasoning-effort",
                       "--thinking-token-budget", "--strict-thinking", "--thinking-end-text",
                       "--max-image-pixels", "--disable-ane", "--recalibrate-ane",
                       "--loop-adapter", "--language-only"],
            contextTokens: 262144, maxContextTokens: 262144, defaultActivations: "auto"),
        "Inkling-2-Mini": FamilyOptionFacts(
            unusable: ["--ple-memory", "--sparse-kv-memory", "--state-format",
                       "--cached-states", "--thinking-token-budget", "--strict-thinking",
                       "--thinking-end-text", "--disable-ane", "--recalibrate-ane", "--loop-adapter"],
            contextTokens: 1010000, maxContextTokens: 1010000, defaultActivations: "bf16"),
    ])

/// 1.8.0: verified against the extracted bottle's serve_options.py and executed
/// option_report. PLE file caching is opt-in; NVFP4 KV is Qwen4-only. Both
/// Flint and Inkling can cap their self-opened thinking, but not strict-thinking.
public let contract180 = VersionContract(
    version: "1.8.0", flavor: .launcher,
    options: sharedOptions178.map { option in
        option.key == "kv_format"
            ? OptionDef(flag: "--kv-format", key: "kv_format", kind: .value, group: "memory",
                        defValue: "int8", choices: ["int8", "bf16", "nvfp4"])
            : option
    } + [
        OptionDef(flag: "--ple-file-cache", key: "ple_file_cache", kind: .value, group: "memory",
                  defValue: "off", choices: ["on", "off"]),
    ] + launcherModelOptions150,
    familyRegistry: contract178.familyRegistry.merging(
        ["Qwen4-35B-A3B": "incoai/Qwen4-35B-A3B-DFlash2"], uniquingKeysWith: { $1 }),
    familyRules: contract178.familyRules,
    familyOptionFacts: [
        "Qwen3.8-27B": FamilyOptionFacts(
            unusable: ["--ple-memory", "--ple-file-cache", "--expert-memory", "--sparse-kv-memory", "--loop-adapter"],
            contextTokens: 262144, maxContextTokens: 1010000, defaultActivations: "auto",
            kvFormats: ["int8", "bf16"]),
        "Qwen3.6-35B-A3B": FamilyOptionFacts(
            unusable: ["--ple-memory", "--ple-file-cache", "--sparse-kv-memory", "--disable-ane", "--recalibrate-ane", "--loop-adapter"],
            contextTokens: 262144, maxContextTokens: 1010000, defaultActivations: "auto",
            kvFormats: ["int8", "bf16"]),
        "Qwen3.5-122B-A10B": FamilyOptionFacts(
            unusable: ["--ple-memory", "--ple-file-cache", "--sparse-kv-memory", "--disable-ane", "--recalibrate-ane", "--loop-adapter"],
            contextTokens: 262144, maxContextTokens: 1010000, defaultActivations: "auto",
            kvFormats: ["int8", "bf16"]),
        "Qwen3.8-Flash-Next": FamilyOptionFacts(
            unusable: ["--disable-ane", "--recalibrate-ane", "--loop-adapter"],
            contextTokens: 262144, maxContextTokens: 1010000, defaultActivations: "auto",
            kvFormats: ["int8", "bf16"]),
        "Qwen4-35B-A3B": FamilyOptionFacts(
            unusable: ["--disable-ane", "--recalibrate-ane"],
            contextTokens: 1048576, maxContextTokens: 1048576, defaultActivations: "bf16",
            kvFormats: ["int8", "bf16", "nvfp4"], formerDrafts: ["RadixArk/Qwen4-35B-A3B-Dflash2"]),
        "Flint": FamilyOptionFacts(
            unusable: ["--ple-memory", "--ple-file-cache", "--sparse-kv-memory", "--state-format",
                       "--cached-states", "--reasoning-effort", "--default-reasoning-effort",
                       "--strict-thinking", "--max-image-pixels", "--disable-ane", "--recalibrate-ane",
                       "--loop-adapter", "--language-only"],
            contextTokens: 262144, maxContextTokens: 262144, defaultActivations: "auto",
            kvFormats: ["int8", "bf16"]),
        "Inkling-2-Mini": FamilyOptionFacts(
            unusable: ["--ple-memory", "--ple-file-cache", "--sparse-kv-memory", "--state-format",
                       "--cached-states", "--strict-thinking", "--disable-ane", "--recalibrate-ane", "--loop-adapter"],
            contextTokens: 1010000, maxContextTokens: 1010000, defaultActivations: "bf16",
            kvFormats: ["int8", "bf16"]),
    ])

/// 1.8.2: verified against the extracted bottle's serve_options.py and the
/// executed option_report — the family facts are byte-for-byte 1.8.0's, and
/// the families.py diff is the Qwen4 tokenizer_release (an install-side
/// borrowed tokenizer for MLX targets), no argv surface. Three surface
/// deltas: --strict-thinking becomes a mode value (auto/on/off; a bare flag
/// means on; default off), --ple-file-cache gains "auto" and defaults to it,
/// and the new --gpu-share (whole percent 50–100, default 100) throttles the
/// GPU's duty cycle.
public let contract182 = VersionContract(
    version: "1.8.2", flavor: .launcher,
    options: sharedOptions178.map { option -> OptionDef in
        switch option.key {
        case "kv_format":
            return OptionDef(flag: "--kv-format", key: "kv_format", kind: .value, group: "memory",
                             defValue: "int8", choices: ["int8", "bf16", "nvfp4"])
        case "strict_thinking":
            return OptionDef(flag: "--strict-thinking", key: "strict_thinking", kind: .value, group: "api",
                             defValue: "off", choices: ["auto", "on", "off"],
                             envVar: "SPLASH_STRICT_THINKING")
        default:
            return option
        }
    }.flatMap { option -> [OptionDef] in
        // The engine places --gpu-share between --decode-share and --disable-ane.
        option.key == "decode_share"
            ? [option, OptionDef(flag: "--gpu-share", key: "gpu_share", kind: .value,
                                 group: "requests", defValue: "100")]
            : [option]
    } + [
        OptionDef(flag: "--ple-file-cache", key: "ple_file_cache", kind: .value, group: "memory",
                  defValue: "auto", choices: ["on", "off", "auto"]),
    ] + launcherModelOptions150,
    familyRegistry: contract180.familyRegistry,
    familyRules: contract180.familyRules,
    familyOptionFacts: contract180.familyOptionFacts)

/// 1.9.0: verified against the extracted bottle's serve_options.py and the
/// executed option_report (engine facts from the bottle's engine binary). The
/// shared table adds exactly 1 flag over 1.8.2 — --decode-gap (requests; whole
/// milliseconds 1 to the engine's loop-stall budget, default 500) — which the
/// engine places between --decode-share and --gpu-share. Two surface deltas
/// ride with it: --queue-size now defaults auto (twice
/// --max-concurrent-requests, at least 32) instead of 32, and
/// --max-concurrent-requests rises 8 -> 64. The family registry gains the new
/// Muse-Glimmer-1.5-30B family (draft meta-models/Muse-Glimmer-1.5-30B-
/// assistant; its model_type rule, muse_glimmer, verified against the real Hub
/// config.json of meta-models/Muse-Glimmer-1.5-30B); its facts are the
/// executed 1.9.0 option_report's — the other seven families are byte-for-byte
/// 1.8.0's.
public let contract190 = VersionContract(
    version: "1.9.0", flavor: .launcher,
    options: sharedOptions178.map { option -> OptionDef in
        switch option.key {
        case "kv_format":
            return OptionDef(flag: "--kv-format", key: "kv_format", kind: .value, group: "memory",
                             defValue: "int8", choices: ["int8", "bf16", "nvfp4"])
        case "strict_thinking":
            return OptionDef(flag: "--strict-thinking", key: "strict_thinking", kind: .value, group: "api",
                             defValue: "off", choices: ["auto", "on", "off"],
                             envVar: "SPLASH_STRICT_THINKING")
        case "queue_size":
            return OptionDef(flag: "--queue-size", key: "queue_size", kind: .value, group: "requests",
                             defValue: "auto")
        case "max_concurrent_requests":
            return OptionDef(flag: "--max-concurrent-requests", key: "max_concurrent_requests",
                             kind: .value, group: "requests", defValue: "4",
                             choices: (1...64).map(String.init))
        default:
            return option
        }
    }.flatMap { option -> [OptionDef] in
        // The engine places --decode-gap between --decode-share and --gpu-share.
        option.key == "decode_share"
            ? [option,
               OptionDef(flag: "--decode-gap", key: "decode_gap", kind: .value,
                         group: "requests", defValue: "500"),
               OptionDef(flag: "--gpu-share", key: "gpu_share", kind: .value,
                         group: "requests", defValue: "100")]
            : [option]
    } + [
        OptionDef(flag: "--ple-file-cache", key: "ple_file_cache", kind: .value, group: "memory",
                  defValue: "auto", choices: ["on", "off", "auto"]),
    ] + launcherModelOptions150,
    familyRegistry: contract180.familyRegistry.merging(
        ["Muse-Glimmer-1.5-30B": "meta-models/Muse-Glimmer-1.5-30B-assistant"],
        uniquingKeysWith: { $1 }),
    familyRules: contract180.familyRules + [
        FamilyRule(configKey: "model_type", value: "muse_glimmer", family: "Muse-Glimmer-1.5-30B"),
    ],
    familyOptionFacts: (contract180.familyOptionFacts ?? [:]).merging(
        ["Muse-Glimmer-1.5-30B": FamilyOptionFacts(
            unusable: ["--ple-memory", "--ple-file-cache", "--expert-memory", "--sparse-kv-memory",
                       "--state-format", "--cached-states", "--strict-thinking", "--loop-adapter"],
            contextTokens: 1048576, maxContextTokens: 1048576, defaultActivations: "bf16",
            kvFormats: ["int8", "bf16"])],
        uniquingKeysWith: { $1 }))

/// 1.9.1: verified against the extracted bottle's serve_options.py (whose
/// diff over 1.9.0 is two surface deltas) and the executed option_report;
/// families.py is byte-identical to 1.9.0's, so the family registry, model_type
/// rules and the other six families' facts carry over verbatim. The deltas:
/// the new --expert-file-cache (memory; off/on, default off, needs=experts —
/// the engine places it between --expert-memory and --sparse-kv-memory) and
/// --kv-format gains q4_gs32_zpf16, for Muse Glimmer alone. The executed
/// report adds --expert-file-cache to Qwen3.8-27B's and Muse's unusable lists
/// and q4_gs32_zpf16 to Muse's kv_formats.
public let contract191 = VersionContract(
    version: "1.9.1", flavor: .launcher,
    options: sharedOptions178.map { option -> OptionDef in
        switch option.key {
        case "kv_format":
            return OptionDef(flag: "--kv-format", key: "kv_format", kind: .value, group: "memory",
                             defValue: "int8", choices: ["int8", "bf16", "nvfp4", "q4_gs32_zpf16"])
        case "strict_thinking":
            return OptionDef(flag: "--strict-thinking", key: "strict_thinking", kind: .value, group: "api",
                             defValue: "off", choices: ["auto", "on", "off"],
                             envVar: "SPLASH_STRICT_THINKING")
        case "queue_size":
            return OptionDef(flag: "--queue-size", key: "queue_size", kind: .value, group: "requests",
                             defValue: "auto")
        case "max_concurrent_requests":
            return OptionDef(flag: "--max-concurrent-requests", key: "max_concurrent_requests",
                             kind: .value, group: "requests", defValue: "4",
                             choices: (1...64).map(String.init))
        default:
            return option
        }
    }.flatMap { option -> [OptionDef] in
        // The engine places --decode-gap between --decode-share and --gpu-share,
        // and --expert-file-cache between --expert-memory and --sparse-kv-memory.
        switch option.key {
        case "decode_share":
            return [option,
                    OptionDef(flag: "--decode-gap", key: "decode_gap", kind: .value,
                              group: "requests", defValue: "500"),
                    OptionDef(flag: "--gpu-share", key: "gpu_share", kind: .value,
                              group: "requests", defValue: "100")]
        case "expert_memory":
            return [option,
                    OptionDef(flag: "--expert-file-cache", key: "expert_file_cache", kind: .value,
                              group: "memory", defValue: "off", choices: ["off", "on"])]
        default:
            return [option]
        }
    } + [
        OptionDef(flag: "--ple-file-cache", key: "ple_file_cache", kind: .value, group: "memory",
                  defValue: "auto", choices: ["on", "off", "auto"]),
    ] + launcherModelOptions150,
    familyRegistry: contract190.familyRegistry,
    familyRules: contract190.familyRules,
    familyOptionFacts: {
        var facts = contract190.familyOptionFacts ?? [:]
        facts["Qwen3.8-27B"] = FamilyOptionFacts(
            unusable: ["--ple-memory", "--ple-file-cache", "--expert-memory", "--expert-file-cache",
                       "--sparse-kv-memory", "--loop-adapter"],
            contextTokens: 262144, maxContextTokens: 1010000, defaultActivations: "auto",
            kvFormats: ["int8", "bf16"])
        facts["Muse-Glimmer-1.5-30B"] = FamilyOptionFacts(
            unusable: ["--ple-memory", "--ple-file-cache", "--expert-memory", "--expert-file-cache",
                       "--sparse-kv-memory", "--state-format", "--cached-states", "--strict-thinking",
                       "--loop-adapter"],
            contextTokens: 1048576, maxContextTokens: 1048576, defaultActivations: "bf16",
            kvFormats: ["int8", "bf16", "q4_gs32_zpf16"])
        return facts
    }())

/// 1.9.2: verified against the extracted bottle's serve_options.py (46 flags,
/// the same shape as 1.9.1's — the diff is help text only: --activations and
/// --verify-rows reworded, and --thinking-end-text/--thinking-token-budget drop
/// needs=thinking_budget, which never appeared in any family's unusable list,
/// so the app-side gating is unchanged) and the executed option_report. The
/// report's deltas: a new per-family `tower_sources` fact (the app consumes
/// nothing from it yet) and two families' activations default flipping
/// bf16 -> auto — Muse-Glimmer-1.5-30B and Qwen4-35B-A3B (Inkling-2-Mini stays
/// bf16). The option table, family registry and model_type rules carry over
/// verbatim from 1.9.1.
public let contract192 = VersionContract(
    version: "1.9.2", flavor: .launcher,
    options: contract191.options,
    familyRegistry: contract191.familyRegistry,
    familyRules: contract191.familyRules,
    familyOptionFacts: {
        var facts = contract191.familyOptionFacts ?? [:]
        facts["Muse-Glimmer-1.5-30B"] = FamilyOptionFacts(
            unusable: ["--ple-memory", "--ple-file-cache", "--expert-memory", "--expert-file-cache",
                       "--sparse-kv-memory", "--state-format", "--cached-states", "--strict-thinking",
                       "--loop-adapter"],
            contextTokens: 1048576, maxContextTokens: 1048576, defaultActivations: "auto",
            kvFormats: ["int8", "bf16", "q4_gs32_zpf16"])
        if let q4 = facts["Qwen4-35B-A3B"] {
            facts["Qwen4-35B-A3B"] = FamilyOptionFacts(
                unusable: q4.unusable, contextTokens: q4.contextTokens,
                maxContextTokens: q4.maxContextTokens, defaultActivations: "auto",
                kvFormats: q4.kvFormats, formerDrafts: q4.formerDrafts)
        }
        return facts
    }())

/// 1.9.3: verified against the extracted bottle's serve_options.py (46 flags,
/// the same shape as 1.9.2's — the diff is help text only, plus the
/// needs= rename ple_table -> streamed_table on --ple-file-cache/--ple-memory,
/// which never appeared in any family's unusable list, so the app-side gating
/// is unchanged) and the executed option_report. The report's deltas: the new
/// Mistral 5 Nano family NemoChonk-Nano-95B-A7B (draft tlwu/
/// NemoChonk-Nano-95B-A7B-DFlash2; its model_type rule, mistral_large5,
/// verified against the real Hub config.json of the mlx-community conversion)
/// and a `min_p` key added to every family's published sampling (the engine
/// applies it; the contract carries no sampling). The option table, the eight
/// existing families' facts and the registry/rules carry over verbatim.
public let contract193 = VersionContract(
    version: "1.9.3", flavor: .launcher,
    options: contract192.options,
    familyRegistry: contract192.familyRegistry.merging(
        ["NemoChonk-Nano-95B-A7B": "tlwu/NemoChonk-Nano-95B-A7B-DFlash2"],
        uniquingKeysWith: { $1 }),
    familyRules: contract192.familyRules + [
        FamilyRule(configKey: "model_type", value: "mistral_large5", family: "NemoChonk-Nano-95B-A7B"),
    ],
    familyOptionFacts: (contract192.familyOptionFacts ?? [:]).merging(
        ["NemoChonk-Nano-95B-A7B": FamilyOptionFacts(
            unusable: ["--sparse-kv-memory", "--strict-thinking", "--disable-ane",
                       "--recalibrate-ane", "--loop-adapter"],
            contextTokens: 1048576, maxContextTokens: 1048576, defaultActivations: "auto",
            kvFormats: ["int8", "bf16"])],
        uniquingKeysWith: { $1 }))

/// The default registry: every authored version.
public let launchRegistry = LaunchRegistry(contracts: [
    "1.3.0": contract130,
    "1.3.1": contract131,
    "1.3.2": contract132,
    "1.4.0": contract140,
    "1.4.1": contract141,
    "1.5.0": contract150,
    "1.6.1": contract161,
    "1.7.0": contract170,
    "1.7.1": contract171,
    "1.7.2": contract172,
    "1.7.3": contract173,
    "1.7.4": contract174,
    "1.7.5": contract175,
    "1.7.6": contract176,
    "1.7.7": contract177,
    "1.7.8": contract178,
    "1.8.0": contract180,
    "1.8.2": contract182,
    "1.9.0": contract190,
    "1.9.1": contract191,
    "1.9.2": contract192,
    "1.9.3": contract193,
])

/// D16: the contract for a kit's release.json version. An exact hit when the
/// version is authored; otherwise the LATEST authored contract with
/// `fallback` = true (D3: launch proceeds on it; S7 shows the visible
/// "FALLBACK MAPPING" indicator). A nil version (release.json unreadable) also
/// falls back.
public func contractFor(_ version: String?, registry: LaunchRegistry) -> (contract: VersionContract, fallback: Bool) {
    if let version, let exact = registry.contracts[version] {
        return (exact, false)
    }
    var latest: VersionContract?
    for contract in registry.contracts.values {
        if latest == nil || !versionGE(latest!.version, contract.version) {
            latest = contract
        }
    }
    precondition(latest != nil, "a launch registry must carry at least one contract")
    return (latest!, true)
}

// MARK: - serve_options.py assist (D3, S2b)

/// One `ServeOption` of a kit's server/serve_options.py, as written in the
/// file. The assist is READ-ONLY (D3: the registry stays the source of truth):
/// this type and `ServeOptionsReport` carry no argv and never emit one, and
/// nothing here mutates a `VersionContract`.
public struct ServeOptionEntry: Equatable {
    public let flag: String        // "--api-key"
    public let group: String?      // the help group key ("network")
    public let env: String?        // the `environment=` kwarg (SPLASH_API_KEY)
    public let secret: Bool        // the `secret=` kwarg
    public let action: String?     // "append" | "store_true" | nil (takes a value)
    public let choices: [String]?  // the dict's choices, as written (strings)
    /// The dict's `default` as written: a string literal unwrapped, a symbolic
    /// expression (DEFAULT_QUEUE_SIZE, images.MAX_PIXELS) verbatim, nil = None
    /// / absent. No interpreter — the diff compares env/secret, not defaults.
    public let defaultText: String?
    public init(flag: String, group: String? = nil, env: String? = nil,
                secret: Bool = false, action: String? = nil,
                choices: [String]? = nil, defaultText: String? = nil) {
        self.flag = flag
        self.group = group
        self.env = env
        self.secret = secret
        self.action = action
        self.choices = choices
        self.defaultText = defaultText
    }
}

/// The parsed SERVE_OPTIONS table of one serve_options.py (file order).
/// `unrecognized` = the text of a `ServeOption(` block that does not parse
/// (a mangled first argument): reported, never fatal — the fallback rule of
/// the design degrades to a read-only raw flag list, unaffected.
public struct ServeOptionsReport: Equatable {
    public let options: [ServeOptionEntry]
    public let unrecognized: [String]
    public init(options: [ServeOptionEntry], unrecognized: [String] = []) {
        self.options = options
        self.unrecognized = unrecognized
    }
}

/// The read-only diff of a kit's SERVE_OPTIONS table against the registry's
/// shared-scope flags for its contract (D3 validation):
/// - `missingInContract`: flags the file declares that the contract has no
///   mapping for — the amber "new flag detected" (NEVER auto-emitted to argv;
///   a human authors the next contract, S7 shows the report).
/// - `missingInKit`: flags the contract maps that the file lacks — the red
///   validation warning (the kit drifts from what the app would pass).
/// - `envSecretMismatches`: per-flag env/secret divergence — a SILENT
///   correction: the registry stays the source of truth and the launch
///   proceeds on its env/secret mapping.
/// - `unrecognized`: the parse report's mangled blocks, carried through.
public struct RegistryReport: Equatable {
    public let version: String?
    public let missingInContract: [String]
    public let missingInKit: [String]
    public let envSecretMismatches: [String]
    public let unrecognized: [String]
    public init(version: String? = nil, missingInContract: [String] = [],
                missingInKit: [String] = [], envSecretMismatches: [String] = [],
                unrecognized: [String] = []) {
        self.version = version
        self.missingInContract = missingInContract
        self.missingInKit = missingInKit
        self.envSecretMismatches = envSecretMismatches
        self.unrecognized = unrecognized
    }
    public var inSync: Bool {
        missingInContract.isEmpty && missingInKit.isEmpty
            && envSecretMismatches.isEmpty && unrecognized.isEmpty
    }
}

// MARK: - the small Python lexer (strings, comments, brackets)

/// The index just past the string literal opening at `s[i]` (a quote).
/// Skips triple-quoted variants and backslash escapes; an unterminated
/// single-quoted line string stops at the newline (Python itself rejects it).
private func skipString(_ s: [Character], from i: Int) -> Int {
    let q = s[i]
    if i + 2 < s.count, s[i+1] == q, s[i+2] == q {
        var j = i + 3
        while j < s.count {
            if s[j] == "\\" { j += 2; continue }
            if s[j] == q, j + 2 < s.count, s[j+1] == q, s[j+2] == q { return j + 3 }
            j += 1
        }
        return s.count
    }
    var j = i + 1
    while j < s.count {
        if s[j] == "\\" { j += 2; continue }
        if s[j] == q { return j + 1 }
        if s[j] == "\n" { return j }
        j += 1
    }
    return s.count
}

/// The index of the bracket closing the one opening at `s[open]` (a `(`),
/// skipping string literals and `#` line comments; nil when unbalanced.
/// O(n) — fine for a ~20KB file read once per resolution.
private func matchBracket(_ s: [Character], open: Int) -> Int? {
    let openC = s[open]
    let closeC: Character = openC == "(" ? ")" : (openC == "[" ? "]" : "}")
    var depth = 0
    var i = open
    while i < s.count {
        let c = s[i]
        if c == "\"" || c == "'" { i = skipString(s, from: i); continue }
        if c == "#" { while i < s.count && s[i] != "\n" { i += 1 }; continue }
        if c == "(" || c == "[" || c == "{" { depth += 1 }
        else if c == ")" || c == "]" || c == "}" {
            depth -= 1
            if depth == 0 { return c == closeC ? i : nil }
            if depth < 0 { return nil }
        }
        i += 1
    }
    return nil
}

/// The top-level comma-separated parts of `s` (strings/brackets/comments
/// respected), trimmed; trailing-comma empty parts are dropped.
private func topLevelParts(_ s: [Character]) -> [String] {
    var parts: [String] = []
    var depth = 0
    var start = 0
    var i = 0
    while i < s.count {
        let c = s[i]
        if c == "\"" || c == "'" { i = skipString(s, from: i); continue }
        if c == "#" { while i < s.count && s[i] != "\n" { i += 1 }; continue }
        if c == "(" || c == "[" || c == "{" { depth += 1 }
        else if c == ")" || c == "]" || c == "}" { depth -= 1 }
        else if c == "," && depth == 0 {
            parts.append(String(s[start..<i]).trimmingCharacters(in: .whitespacesAndNewlines))
            start = i + 1
        }
        i += 1
    }
    let tail = String(s[start...]).trimmingCharacters(in: .whitespacesAndNewlines)
    if !tail.isEmpty { parts.append(tail) }
    return parts
}

/// A single- or double-quoted Python string literal, unwrapped (basic
/// backslash escapes resolved); nil when the text is not a string literal.
private func pyStringLiteral(_ text: String) -> String? {
    guard let first = text.first, first == "\"" || first == "'",
          text.count >= 2 else { return nil }
    let q = first
    let body = Array(text)
    var j = 1
    while j < body.count {
        if body[j] == "\\" { j += 2; continue }
        if body[j] == q { break }
        if body[j] == "\n" { return nil }
        j += 1
    }
    guard j < body.count, body[j] == q else { return nil }
    var out = ""
    var k = 1
    while k < j {
        if body[k] == "\\" && k + 1 < j {
            let esc = body[k+1]
            switch esc {
            case "n": out.append("\n")
            case "t": out.append("\t")
            case "\\": out.append("\\")
            case "\"": out.append("\"")
            case "'": out.append("'")
            default: out.append(esc)
            }
            k += 2
        } else {
            out.append(body[k])
            k += 1
        }
    }
    return out
}

/// A tuple/list of string literals, unwrapped; nil when it is not such a
/// literal (e.g. a symbolic expression — left as no choices).
private func pyStringTuple(_ text: String) -> [String]? {
    guard text.first == "(" || text.first == "[" else { return nil }
    let parts = topLevelParts(Array(text.dropFirst().dropLast()))
    var values: [String] = []
    for p in parts {
        guard let v = pyStringLiteral(p) else { return nil }
        values.append(v)
    }
    return values
}

/// The top-level `key=value` pairs of a Python `dict(...)` call: the inner
/// paren pair is bracketed, and each part splits on its first top-level '='
/// (values may hold ':' inside strings). Empty pairs are skipped.
private func pyDictPairs(_ text: String) -> [(key: String, value: String)] {
    var pairs: [(key: String, value: String)] = []
    guard text.hasPrefix("dict(") else { return pairs }
    let s = Array(text)
    guard let close = matchBracket(s, open: 4) else { return pairs }
    for part in topLevelParts(Array(s[5..<close])) {
        let p = Array(part)
        var depth = 0
        var cut = -1
        var i = 0
        while i < p.count {
            let c = p[i]
            if c == "\"" || c == "'" { i = skipString(p, from: i); continue }
            if c == "(" || c == "[" || c == "{" { depth += 1 }
            else if c == ")" || c == "]" || c == "}" { depth -= 1 }
            else if c == "=" && depth == 0 { cut = i; break }
            i += 1
        }
        guard cut > 0 else { continue }
        let key = String(p[0..<cut]).trimmingCharacters(in: .whitespacesAndNewlines)
        let value = String(p[(cut+1)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty { pairs.append((key, value)) }
    }
    return pairs
}

/// The dict's `default` as written: a string literal unwrapped, `None`/empty
/// as nil, anything else (DEFAULT_QUEUE_SIZE, images.MAX_PIXELS, 0) verbatim.
private func pyDefaultText(_ value: String) -> String? {
    let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if v.isEmpty || v == "None" || v == "[]" || v == "()" { return nil }
    if v == "True" { return "true" }
    if v == "False" { return "false" }
    if let s = pyStringLiteral(v) { return s }
    return v
}

/// One `ServeOption(...)` argument list (between the parens): the flag string
/// first, the group string second, the `dict(...)` fields, and the top-level
/// `environment=` / `secret=` kwargs. nil when the first argument is not a
/// string literal (a mangled block — the caller reports it).
private func parseServeOptionBlock(_ args: String) -> ServeOptionEntry? {
    let parts = topLevelParts(Array(args))
    guard !parts.isEmpty, let flag = pyStringLiteral(parts[0]) else { return nil }
    var group: String?
    var env: String?
    var secret = false
    var action: String?
    var choices: [String]?
    var defaultText: String?
    for (idx, part) in parts.enumerated() {
        if idx == 1 { group = pyStringLiteral(part); continue }
        if part.hasPrefix("dict(") {
            for (key, value) in pyDictPairs(part) {
                switch key {
                case "default": defaultText = pyDefaultText(value)
                case "choices": choices = pyStringTuple(value)
                case "action": action = pyStringLiteral(value)
                default: break   // type/metavar/help: not needed by the diff
                }
            }
        } else if part.hasPrefix("environment=") {
            env = pyStringLiteral(String(part.dropFirst("environment=".count)))
        } else if part.hasPrefix("secret=") {
            secret = String(part.dropFirst("secret=".count)) == "True"
        }
    }
    return ServeOptionEntry(flag: flag, group: group, env: env, secret: secret,
                            action: action, choices: choices, defaultText: defaultText)
}

/// The index of `needle` in `s[from..<until]` (a plain manual scan — O(n·m),
/// fine for a ~20KB file read once per resolution); nil when absent.
private func indexOfNeedle(_ s: [Character], _ needle: [Character],
                           from: Int, until: Int) -> Int? {
    guard needle.count <= until else { return nil }
    var i = from
    while i + needle.count <= until {
        var ok = true
        var k = 0
        while k < needle.count {
            if s[i + k] != needle[k] { ok = false; break }
            k += 1
        }
        if ok { return i }
        i += 1
    }
    return nil
}

/// Parse a kit's server/serve_options.py for its shared SERVE_OPTIONS table.
/// Finds the `"SERVE_OPTIONS = ("` marker (manual scan — O(n·m) is fine for
/// one ~20KB read per resolution), brackets its tuple, and reads each
/// `ServeOption(` block. No marker / empty / non-table text -> an empty
/// report, never an error (the assist must not take the panel down).
public func parseServeOptions(_ text: String) -> ServeOptionsReport {
    let s = Array(text)
    let marker = Array("SERVE_OPTIONS = (")
    guard let m = indexOfNeedle(s, marker, from: 0, until: s.count) else {
        return ServeOptionsReport(options: [])
    }
    let open = m + marker.count - 1            // the "("
    guard let close = matchBracket(s, open: open), close > open else {
        return ServeOptionsReport(options: [])
    }
    var options: [ServeOptionEntry] = []
    var unrecognized: [String] = []
    let blockName = Array("ServeOption(")
    var i = open + 1
    while i < close {
        guard let found = indexOfNeedle(s, blockName, from: i, until: close) else { break }
        let paren = found + blockName.count - 1   // the block's "("
        guard let blockClose = matchBracket(s, open: paren), blockClose > paren,
              blockClose <= close else { break }
        let inner = String(s[(paren + 1)..<blockClose])
        if let entry = parseServeOptionBlock(inner) {
            options.append(entry)
        } else {
            // The mangled block's first top-level argument (its bad token),
            // so the report names WHAT was not understood.
            let firstArg = topLevelParts(Array(s[(paren + 1)..<blockClose])).first ?? "ServeOption"
            unrecognized.append(firstArg)
        }
        i = blockClose + 1
    }
    return ServeOptionsReport(options: options, unrecognized: unrecognized)
}

/// The D3 shared-scope diff: the file's table against the contract's shared
/// flags — ALL `OptionDef`s EXCEPT group "model" (declared by the
/// launcher/module parsers, not the shared table) EXCEPT `--port` (each
/// command's own parser). The model-axis and `--port` flags are intentionally
/// outside the diff's scope; a real table (22 entries) vs a real contract
/// (23 shared) is therefore `inSync`, and a 1.3.2 table vs the 1.3.1 contract
/// is exactly the 4 new flags in `missingInContract`. Read-only; the result
/// carries no argv and never mutates the contract.
public func registryDiff(_ report: ServeOptionsReport,
                         contract: VersionContract,
                         version: String?) -> RegistryReport {
    let shared = contract.options.filter { $0.group != "model" && $0.flag != "--port" }
    var inFile: [String: ServeOptionEntry] = [:]
    for e in report.options { if inFile[e.flag] == nil { inFile[e.flag] = e } }
    let sharedFlags = Set(shared.map(\.flag))
    let missingInContract = Set(inFile.keys).subtracting(sharedFlags).sorted()
    let missingInKit = sharedFlags.subtracting(Set(inFile.keys)).sorted()
    var mismatches: [String] = []
    for opt in shared.sorted(by: { $0.flag < $1.flag }) {
        guard let entry = inFile[opt.flag] else { continue }
        if entry.env != opt.envVar {
            mismatches.append("\(opt.flag): env \(entry.env ?? "none") expected \(opt.envVar ?? "none")")
        }
        if entry.secret != opt.secret {
            mismatches.append("\(opt.flag): secret \(entry.secret ? "true" : "false") expected \(opt.secret ? "true" : "false")")
        }
    }
    return RegistryReport(version: version, missingInContract: missingInContract,
                          missingInKit: missingInKit, envSecretMismatches: mismatches,
                          unrecognized: report.unrecognized)
}


/// A buildArgv diagnostic. `.warning` = an option was dropped for a `requires`
/// violation (D4: warn, never block — the launch proceeds; the engine would
/// have hard-errored). `.error` = no argv can be built at all (the plan layer
/// refuses pre-flight with the message).
public struct ArgvIssue: Equatable {
    public enum Severity: String, Equatable { case warning, error }
    public let severity: Severity
    public let message: String
    public init(severity: Severity = .warning, message: String) {
        self.severity = severity
        self.message = message
    }
}

/// A JSON value as engine CLI text: strings pass through, numbers in their
/// shortest form, bools as true/false; nil for null/compound (malformed for a
/// value option).
private func jsonText(_ v: JSONValue) -> String? {
    switch v {
    case .string(let s): return s
    case .number(let n): return n.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(n)) : String(n)
    case .bool(let b): return b ? "true" : "false"
    case .null, .array, .object: return nil
    }
}

/// The profile's value for `opt` as engine CLI text (nil when unset).
private func profileText(_ opt: OptionDef, _ values: [String: JSONValue]) -> String? {
    jsonText(values[opt.key] ?? .null)
}

/// The engine-effective value of `ref` as CLI text: the profile value, else the
/// contract's app default, else the engine default — what the engine would see
/// (the `requires` check evaluates THIS, so a default that satisfies the
/// engine's cross-check — 1.3.2's auto cache — satisfies it too). An append
/// option is "set" iff its list is non-empty (its first element's text).
private func effectiveText(_ ref: OptionDef, _ values: [String: JSONValue]) -> String? {
    if ref.kind == .append {
        return values[ref.key]?.array?.first.flatMap(jsonText)
    }
    return profileText(ref, values) ?? ref.appDefault ?? ref.defValue
}

/// A `requires` violation for `opt`, as a warning message (D4: warn, never
/// block). The engine would refuse to start (check_serve_arguments); the app
/// drops the offending flag instead and tells the user why.
private func requiresViolation(_ opt: OptionDef, contract: VersionContract, _ values: [String: JSONValue]) -> String? {
    for key in opt.requires {
        guard let ref = contract.option(key) else {
            return "\(opt.flag) requires \(key), which this kit's contract does not define"
        }
        guard let text = effectiveText(ref, values) else {
            return "\(opt.flag) needs \(ref.flag) (not set — the engine would refuse to start)"
        }
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        // "0"/"false" are the disabled states for a value/bool option (the
        // engine's 0 = no SSD cache, store_true false = off). For an append
        // option a "name" is never a disabled state — any non-empty list is set.
        if ref.kind != .append && (trimmed == "0" || trimmed == "false") {
            return "\(opt.flag) needs \(ref.flag) enabled (it is '\(text)' — the disabled state)"
        }
    }
    return nil
}

/// Build the engine argv + child env for one launch. PURE (T1): the registry
/// contract, the profile's option values, the model, and the globals in — no
/// environment reads (D9: config.json is the single source of truth).
///
/// Emission rules (the registry is the only argv source, D3):
/// - a SECRET (the api key) goes into the child env (SPLASH_API_KEY), NEVER on
///   argv — uniform across both flavors (open item 5: the 1.3.0 server reads
///   SPLASH_API_KEY from its environment, verified in its serve_options.py);
/// - an effective value equal to the engine's default (defValue) is OMITTED —
///   the engine reads it itself (1.3.2's thinking/state flags: emit only when
///   set, their defValue is nil);
/// - structural flags (alwaysEmit: host/port) are always emitted, even at their
///   engine default — today's resolveSplashPaths passes `--host 127.0.0.1
///   --port <port>` unconditionally, and the D9(b) anchor requires it;
/// - a `requires`-unmet option is DROPPED with an ArgvIssue.warning (D4: warn,
///   never block);
/// - builtFromModel flags (model/tokenizer/binary/model-dir) are emitted from
///   the launch model in the structural prefix, never from the values map.
///
/// The argv excludes the python executable itself: the caller runs
/// `<kit>/python/bin/python <args>` from the kit dir (today's engineArgs shape).
public func buildArgv(_ contract: VersionContract,
                      profileValues: [String: JSONValue],
                      model: ProfileModel,
                      globals: GlobalCfg,
                      localModelDir: String? = nil,
                      family: String? = nil) -> (args: [String], env: [String: String], issues: [ArgvIssue]) {
    // D6: the service-level network options (host, port, api-key, allowed-host,
    // allowed-origin, web-ui) are globals, never per-profile options — there is
    // no per-profile occurrence in the schema (normalizeConfig strips any a
    // hand-edit introduced), and the globals win here at the argv boundary
    // regardless. Emission: an empty append list and a bool equal to its
    // defValue emit nothing, so "web UI on" + no allowed lists = bare defaults.
    var values = profileValues
    values["host"] = .string(globals.host)
    values["port"] = .string(String(globals.port))
    if !globals.apiKey.isEmpty { values["api_key"] = .string(globals.apiKey) }
    values["no_webui"] = .bool(!globals.webUI)
    values["allowed_host"] = .array(globals.allowedHosts.map(JSONValue.string))
    values["allowed_origin"] = .array(globals.allowedOrigins.map(JSONValue.string))

    var env: [String: String] = [:]
    var args: [String] = []
    var issues: [ArgvIssue] = []

    // The structural prefix — today's resolveSplashPaths shape, verbatim.
    switch contract.flavor {
    case .launcher:
        guard let id = model.id else {
            return (args: [], env: env, issues: [
                ArgvIssue(severity: .error, message: "the launcher form needs a model id (a HF repo id such as owner/repo)")
            ])
        }
        args = ["-u", "install/launcher.py", "serve", "--model", id]
        if let localModelDir, contract.option("model_dir") != nil {
            args += ["--model-dir", localModelDir]
        }
    case .module:
        guard let dir = model.dir else {
            return (args: [], env: env, issues: [
                ArgvIssue(severity: .error, message: "the module form needs the model's on-disk directory (it loads the dir positionally, never re-downloading)")
            ])
        }
        guard let id = model.id else {
            return (args: [], env: env, issues: [
                ArgvIssue(severity: .error, message: "the module form needs the model's id (server.py requires --model OWNER/REPO)")
            ])
        }
        args = ["-u", "-m", "server.server", dir,
                "--model", id,
                "--tokenizer", dir + "/tokenizer",
                "--binary", "./engine/splash"]
    }
    // 1.6.1 per-family facts (the kit's install/families.py option_report):
    // when the model's family is known, its `unusable` launcher flags are
    // excluded from the argv even if the profile sets them, and --max-context
    // is bounded by the family's own ceiling instead of the flat 1010000.
    // nil (older contracts, or an undetermined family) = today's behavior.
    let facts = family.flatMap { contract.familyOptionFacts?[$0] }
    func gated(_ opt: OptionDef) -> Bool { facts?.unusable.contains(opt.flag) == true }
    // The --max-context text as a token count: "auto" -> nil (the engine
    // decides); a plain/ K / M count -> its value; anything else -> nil.
    func maxContextTokens(_ text: String) -> Int? {
        let t = text.trimmingCharacters(in: .whitespaces).uppercased()
        if t.isEmpty || t == "AUTO" { return nil }
        if let suffix = t.last, "KM".contains(suffix) {
            let mult = suffix == "K" ? 1024 : 1000000
            guard let n = Int(t.dropLast()) else { return nil }
            return n * mult
        }
        return Int(t)
    }


    for opt in contract.options where !opt.builtFromModel {
        if opt.kind == .append {
            guard let list = values[opt.key]?.array, !list.isEmpty else { continue }
            if let violation = requiresViolation(opt, contract: contract, values) {
                issues.append(ArgvIssue(severity: .warning, message: violation))
                continue
            }
            for item in list {
                if let text = jsonText(item) {
                    args.append(opt.flag)
                    args.append(text)
                }
            }
            continue
        }
        let profile = profileText(opt, values)
        let effective = profile ?? (opt.alwaysEmit ? opt.appDefault : nil)
        // A secret: env only, never argv (open item 5: both flavors).
        if opt.secret {
            if let text = effective, !text.isEmpty, let name = opt.envVar {
                env[name] = text
            }
            continue
        }
        guard let text = effective else { continue }
        // Omission: equal to the engine default — the engine reads it itself.
        // alwaysEmit bypasses (host/port are always passed, today's behavior).
        // 1.7.4: --activations has no static engine default — it is
        // per-family (the engine's family facts), so omit only against THIS
        // family's default: an explicit auto on a bf16-default family must
        // still reach the engine (omitting it would silently run bf16).
        let engineDefault = opt.key == "activations"
            ? (facts?.defaultActivations ?? opt.defValue)
            : opt.defValue
        if !opt.alwaysEmit && text == engineDefault { continue }
        // Per-family gate: the family's engine cannot take this flag (the
        // kit's families.py report). Drop it — the plan warns, the argv is clean.
        if gated(opt) {
            issues.append(ArgvIssue(severity: .warning,
                message: "\(opt.flag) is not usable with the \(family ?? "this family") family — dropped"))
            continue
        }
        if opt.key == "kv_format", let supported = facts?.kvFormats ?? opt.choices,
           !supported.contains(text) {
            issues.append(ArgvIssue(severity: .error,
                message: "--kv-format \(text) is not supported by \(family ?? "engine v" + contract.version); choose \(supported.joined(separator: " or "))"))
            continue
        }
        // 1.7.0 cross-check (the engine's check_serve_arguments hard-errors
        // when both are set): --reasoning-effort forces EVERY request's
        // effort; --default-reasoning-effort names only the effort of the
        // requests that set none. The app never emits both: when the profile
        // sets the forced one, the per-request default is dropped with a
        // warning (warn, never block — same style as the gate/requires drops).
        if opt.key == "reasoning_effort",
           let forcedOpt = contract.option("forced_reasoning_effort"),
           let forced = profileText(forcedOpt, values), !forced.isEmpty {
            issues.append(ArgvIssue(severity: .warning,
                message: "--default-reasoning-effort is dropped when --reasoning-effort is set (the engine hard-errors both; every request takes the forced effort)"))
            continue
        }
        // 1.7.1 cross-check (the engine's check_serve_arguments hard-errors
        // --recalibrate-ane when --disable-ane is set): the profile's `ane`
        // key is inverted (ANE on is the default; "false" emits
        // --disable-ane). With ANE explicitly off there is nothing to
        // recalibrate: the convenience flag is dropped with a warning
        // (warn, never block — the explicit ANE choice wins).
        if opt.key == "recalibrate_ane",
           let aneOpt = contract.option("ane"),
           let ane = profileText(aneOpt, values), ane == "false" {
            issues.append(ArgvIssue(severity: .warning,
                message: "--recalibrate-ane is dropped while ANE is disabled (the engine hard-errors both; recalibration only matters with ANE on)"))
            continue
        }
        // Per-family --max-context ceiling: over the family's max -> an error
        // that refuses the plan; exactly at the ceiling is allowed.
        if opt.key == "max_context", let facts,
           let tokens = maxContextTokens(text), tokens > facts.maxContextTokens {
            issues.append(ArgvIssue(severity: .error,
                message: "--max-context \(text) exceeds the \(family ?? "this family") family's ceiling of \(facts.maxContextTokens) tokens"))
            continue
        }
        if let violation = requiresViolation(opt, contract: contract, values) {
            issues.append(ArgvIssue(severity: .warning, message: violation))
            continue
        }
        if opt.kind == .bool {
            args.append(opt.flag)   // a store_true flag is bare
        } else {
            args.append(opt.flag)
            args.append(text)
        }
    }
    return (args: args, env: env, issues: issues)
}
// MARK: - S3: family rules, eligibility, and the launch planner (C3, D4, D9, D16)

/// One config.json -> family rule: the app's plan-time knowledge of the engine's
/// config->family registry (1.3.1/1.3.2). The engine's family comes from the model
/// CONFIG, not the repo name, so a repo named ...Qwen... can still be a different
/// family. The one verified pair: model_type "qwen3_5" -> Qwen3.8-27B (checked
/// against the mlx-community repo's config.json on this machine AND the registry).
public struct FamilyRule: Equatable {
    public let configKey: String   // e.g. "model_type"
    public let value: String       // e.g. "qwen3_5"
    public let family: String      // e.g. "Qwen3.8-27B"
    public init(configKey: String, value: String, family: String) {
        self.configKey = configKey
        self.value = value
        self.family = family
    }
}

/// The plan-time family of a model, from its config.json. D4: undecidable (no
/// readable config, or no rule matches) -> nil, which becomes the `unknown`
/// verdict upstream — the engine is the final arbiter. NEVER a guess.
public func deriveFamily(config: String?, contract: VersionContract) -> String? {
    guard let config, let data = config.data(using: .utf8),
          let any = try? JSONSerialization.jsonObject(with: data, options: []),
          let obj = any as? [String: Any],
          let dict = JSONValue(any: obj).object else { return nil }
    for rule in contract.familyRules {
        if case .string(let v) = dict[rule.configKey] ?? .null, v == rule.value {
            return rule.family
        }
    }
    return nil
}

/// A plan-time eligibility verdict for (model kind x engine contract). D4: static
/// + conservative — never a false-runnable, never a false-block:
/// - `runnable`   the plan launches;
/// - `unrunnable` saveable (D4) but the start is refused pre-flight with the fix;
/// - `blocked`    a hard gate: the engine categorically refuses the combo (the
///                1.3.0 package under 1.3.1+), launch is never attempted;
/// - `unknown`    the app cannot decide (the family comes from the model config at
///                load) — the launch proceeds; the engine decides, its own error
///                surfaces in the existing LAUNCH FAIL state.
public struct Eligibility: Equatable {
    public enum Verdict: String, Equatable {
        case runnable, unrunnable, blocked, unknown
    }
    public var verdict: Verdict
    public var reason: String?
    public init(verdict: Verdict, reason: String? = nil) {
        self.verdict = verdict
        self.reason = reason
    }
}

/// Local preparation requires the model files at the directory root. A Hub GGUF
/// variant kept in a named subfolder must use the launcher's ID/variant route.
/// Local preparation in 1.5.0 also refuses nested shard filenames in a
/// safetensors index; such models use the Hub/flat-cache route.
private func canPrepareLocalDir(_ dir: String?, isDir: (String) -> Bool,
                                fileContents: (String) -> String?,
                                listDir: (String) -> [String]?) -> Bool {
    guard let dir, isDir(dir), let entries = listDir(dir),
          entries.contains(where: {
              ($0.hasSuffix(".gguf") && !$0.lowercased().contains("mmproj")) ||
              $0.hasSuffix(".safetensors")
          }) else { return false }
    if let text = fileContents(dir + "/model.safetensors.index.json"),
       let data = text.data(using: .utf8),
       let index = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
       let weights = index["weight_map"] as? [String: String],
       weights.values.contains(where: { $0.contains("/") }) { return false }
    return true
}

private let launcherModelIDPattern = try! NSRegularExpression(pattern:
    #"^[A-Za-z0-9_](?:[A-Za-z0-9._-]*[A-Za-z0-9_])?/[A-Za-z0-9_](?:[A-Za-z0-9._-]{0,94}[A-Za-z0-9_])?(?::[A-Za-z0-9][A-Za-z0-9._-]{0,63})?$"#)

/// Local one-level folder names need an API model ID even though no Hub repo is
/// consulted. The launcher still parses --model as OWNER/REPO.
private func localServeId(_ id: String) -> String {
    let repo = id.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? id
    if !repo.contains("--") && !repo.contains("..") && !repo.hasSuffix(".git") &&
       launcherModelIDPattern.firstMatch(in: id, range: NSRange(id.startIndex..<id.endIndex, in: id)) != nil {
        return id
    }
    let label = String(id.split(separator: "/", omittingEmptySubsequences: false).last ?? Substring(id))
    var name = ""
    for c in label.unicodeScalars {
        let n = c.value
        if (65...90).contains(n) || (97...122).contains(n) || (48...57).contains(n) || n == 95 {
            name.unicodeScalars.append(c)
        } else if !name.isEmpty && !name.hasSuffix("-") { name.append("-") }
        if name.count == 95 { break }
    }
    while name.hasSuffix("-") { name.removeLast() }
    return "local/" + (name.isEmpty ? "model" : name)
}

/// A local GGUF prepare does not auto-select the projector as by-ID serving
/// does. Preserve vision when one named projector is unambiguous.
private func localProjectors(_ dir: String?, listDir: (String) -> [String]?) -> [String] {
    guard let dir, let names = listDir(dir),
          !names.contains(where: { !$0.contains("/") && $0.hasSuffix(".safetensors") }) else { return [] }
    return names.filter {
        !$0.contains("/") && $0.lowercased().contains("mmproj") && $0.lowercased().hasSuffix(".gguf")
    }
}

private func localLaunchOptions(_ values: [String: JSONValue], dir: String?,
                                usingLocalDir: Bool, projectors: [String]) -> [String: JSONValue] {
    guard usingLocalDir, let dir, projectors.count == 1,
          values["language_only"]?.bool != true,
          values["mmproj"]?.string?.isEmpty != false else { return values }
    var options = values
    options["mmproj"] = .string(dir + "/" + projectors[0])
    return options
}

private func localDirOptionError(_ options: [String: JSONValue], usingLocalDir: Bool,
                                 isDir: (String) -> Bool, projectorCount: Int = 0) -> String? {
    if usingLocalDir {
        if let revision = options["revision"]?.string, !revision.isEmpty {
            return "--revision cannot be used with --model-dir; clear the revision for this local model"
        }
        if let draft = options["draft_model"]?.string, !draft.isEmpty && !isDir(draft) {
            return "--draft-model must be a local DFlash2 draft directory with --model-dir; select a directory or clear the override"
        }
        if options["language_only"]?.bool == true,
           let mmproj = options["mmproj"]?.string, !mmproj.isEmpty {
            return "--mmproj cannot be used with --language-only; disable one of them"
        }
        if projectorCount > 1 && options["language_only"]?.bool != true &&
           options["mmproj"]?.string?.isEmpty != false {
            return "Several local mmproj projectors exist; choose one in MODEL settings or enable --language-only"
        }
    } else if let mmproj = options["mmproj"]?.string, !mmproj.isEmpty {
        return "--mmproj requires a local GGUF model served with --model-dir"
    }
    return nil
}

/// The plan-time table (C3), row by model kind, column by engine flavor.
public func eligibility(kind: ModelKind,
                        contract: VersionContract,
                        modelId: String?,
                        modelDir: String?,
                        draftModel: String?,
                        family: String?,
                        files: ModelDirFiles,
                        usingLocalDir: Bool = false) -> Eligibility {
    let v = contract.version
    switch kind {
    case .package:
        if contract.flavor == .launcher {
            return Eligibility(verdict: .blocked, reason:
                "engine v\(v) refuses 1.3.0 packages ('Splash no longer loads') — "
                + "run a 1.3.0 kit (engine → manual path), or switch the model to its HF repo id")
        }
        var missing = [String]()
        if !files.tokenizer { missing.append("tokenizer/") }
        if !files.draft { missing.append("draft/") }
        guard !missing.isEmpty else { return Eligibility(verdict: .runnable) }
        return Eligibility(verdict: .unrunnable, reason:
            "the 1.3.0 package \(modelId ?? "") is missing \(missing.joined(separator: " + ")) — "
            + "a package needs both subdirs (the 1.3.0 engine bakes no draft in at load)")
    case .assembly:
        if contract.flavor == .launcher {
            return Eligibility(verdict: .blocked, reason:
                "engine v\(v) serves models by HF id — it cannot load a local assembly "
                + "directory (model.json) — pick the model's HF repo id, or run a 1.3.0 kit")
        }
        var missing = [String]()
        if !files.config { missing.append("config.json") }
        if !files.draftConfig { missing.append("draft/config.json") }
        guard !missing.isEmpty else { return Eligibility(verdict: .runnable) }
        return Eligibility(verdict: .unrunnable, reason:
            "the assembly \(modelId ?? "") is missing \(missing.joined(separator: " + ")) — "
            + "an assembly needs both (the drafter requires a draft in both engine versions)")
    case .hfid:
        if contract.flavor == .module {
            if modelId == nil || !modelId!.contains("/") {
                return Eligibility(verdict: .unrunnable, reason:
                    "the 1.3.0 engine requires --model in OWNER/REPO form — this model has no "
                    + "Hugging Face id — rename it, or use a 1.3.1+ engine")
            }
            if modelDir == nil {
                return Eligibility(verdict: .unrunnable, reason:
                    "the 1.3.0 engine loads the model directory positionally (it never downloads) — "
                    + "no local directory for \(modelId!) was found — download the model into a model "
                    + "folder, or use a 1.3.1+ engine (it downloads by id)")
            }
            if files.config { return Eligibility(verdict: .runnable) }
            return Eligibility(verdict: .unrunnable, reason:
                "the 1.3.0 engine needs a config.json in the model dir to load it positionally — "
                + "\(modelId!) has none")
        }
        if usingLocalDir && modelDir != nil {
            if !(draftModel ?? "").isEmpty { return Eligibility(verdict: .runnable) }
            return family == nil ? Eligibility(verdict: .unknown, reason: "engine inspects the local model and draft at preparation")
                : Eligibility(verdict: .runnable)
        }
        // The launcher (1.3.1+): serves by HF id, one-time download.
        if modelId == nil || !modelId!.contains("/") {
            let shown = (modelId?.isEmpty == false) ? modelId! : "the model"
            return Eligibility(verdict: .unrunnable, reason:
                "\(shown) is not an HF id (owner/repo) — the v\(v) engine serves models by HF id")
        }
        if !(draftModel ?? "").isEmpty {
            return Eligibility(verdict: .runnable, reason: "an explicit --draft-model is set")
        }
        if let family {
            if let draft = contract.familyRegistry[family] {
                return Eligibility(verdict: .runnable,
                                   reason: "family \(family) is in the v\(v) registry (draft \(draft))")
            }
            return Eligibility(verdict: .unrunnable, reason:
                "no DFlash2 draft is known for the \(family) family (the engine refuses at start) — "
                + "set --draft-model to a local dir or HF repo, or run a 1.3.0 kit")
        }
        return Eligibility(verdict: .unknown, reason:
            "engine decides at load — the model's family comes from its config (not its repo name); "
            + "the v\(v) registry decides then")
    case .other:
        if contract.flavor == .module {
            return Eligibility(verdict: .unrunnable, reason:
                "the 1.3.0 engine loads a Splash package (manifest.json) or an assembly (model.json) — "
                + "this model is neither — point the profile at a model it can load, or use a 1.3.1+ engine")
        }
        if usingLocalDir && modelDir != nil {
            return Eligibility(verdict: .unknown, reason: "engine inspects the local model directory at preparation")
        }
        return Eligibility(verdict: .unrunnable, reason:
            "the v\(v) engine serves models by Hugging Face id — this local directory has no repo id to serve by")
    }
}

/// Shared scan/profile/validation presentation of S3's conservative verdict.
/// No repo-name family guesses and no second eligibility table in JavaScript.
public func modelTickState(model: ProfileModel, version: String?, draftModel: String? = nil,
                           isDir: (String) -> Bool,
                           fileContents: (String) -> String?,
                           listDir: (String) -> [String]? = { _ in nil }) -> [String: Any] {
    let contract = contractFor(version, registry: launchRegistry).contract
    let kind = classifyModelDir(dir: model.dir, id: model.id, isDir: isDir, fileContents: fileContents)
    let files = modelDirFiles(model.dir, isDir: isDir, fileContents: fileContents)
    let family = deriveFamily(config: model.dir.flatMap { fileContents($0 + "/config.json") }, contract: contract)
    let verdict = model.source == "none"
        ? Eligibility(verdict: .unrunnable, reason: "select a model from a registered model folder")
        : eligibility(kind: kind, contract: contract, modelId: model.id, modelDir: model.dir,
                      draftModel: draftModel, family: family, files: files,
                      usingLocalDir: version.map { versionGE($0, "1.5.0") } == true && contract.option("model_dir") != nil && canPrepareLocalDir(model.dir, isDir: isDir, fileContents: fileContents, listDir: listDir) && kind != .package && kind != .assembly)
    let drafter: String
    if model.source == "none" { drafter = "UNSET — select a model" }
    else if kind == .package { drafter = files.draft ? "PACKAGE — baked in draft/" : "MISSING — draft/ required" }
    else if contract.flavor == .module {
        drafter = files.draftConfig ? "LOCAL — draft/config.json" : "MISSING — draft/config.json required"
    } else if let draftModel, !draftModel.isEmpty { drafter = "OVERRIDE — --draft-model " + draftModel }
    else if let family, let draft = contract.familyRegistry[family] { drafter = "DFlash2 — " + draft }
    else { drafter = verdict.reason ?? "UNKNOWN — engine decides at load" }
    // 1.6.1 per-family facts: the family's unusable launcher flags (the UI
    // hides those option controls; an older contract or unknown family -> []).
    let unusable = family.flatMap { contract.familyOptionFacts?[$0]?.unusable } ?? []
    // 1.7.4: the family's --activations default (the UI shows it as the
    // unset display, where it differs from the flag's static defValue — the
    // engine applies the family's: bf16 for Inkling-2, auto for the rest).
    // An older contract (no per-family default) or unknown family -> null,
    // and the UI falls back to the defValue.
    let defaultActivations: Any = family.flatMap { contract.familyOptionFacts?[$0]?.defaultActivations } ?? NSNull()
    // Unknown GGUF families stay unknown; the engine validates its own KV layout.
    let kvFormats: Any = family.flatMap { contract.familyOptionFacts?[$0]?.kvFormats } ?? NSNull()
    return ["id": model.id ?? NSNull(), "dir": model.dir ?? NSNull(), "source": model.source,
            "kind": kind.rawValue, "eligibility": verdict.verdict.rawValue,
            "eligibility_reason": verdict.reason ?? NSNull(), "drafter": drafter,
            "unusable_flags": unusable, "default_activations": defaultActivations,
            "kv_formats": kvFormats]
}

/// The launch result (C3): everything `ServerProc.launch` consumes, + the plan
/// signature (D13) and the actionable error text (when the plan cannot launch).
public struct LaunchConfig: Equatable {
    public var workDir: String?       // the kit dir (the engine's cwd)
    public var executable: String?    // the kit's bundled python
    public var base: String?          // the kit root (= workDir)
    public var engineArgs: [String]   // the full argv after the executable
    public var engineEnv: [String: String]   // SPLASH_API_KEY — env only, never argv
    public var port: Int?
    public var host: String?        // the bind address (the NETWORK panel's HOST)
    public var modelId: String?       // the model actually served
    public var modelDir: String?      // the on-disk dir (the module form's positional arg)
    public var version: String?       // the kit's release.json version
    public var tried: [String]        // S5: every kit rung checked, in order (the
                                      // actionable miss names them; a healthy plan
                                      // carries its winning rung). Display-only —
                                      // it never feeds the plan signature.
    public var mappingFallback: Bool  // D3: the visible FALLBACK indicator's source
    public var error: String?         // actionable text; nil = the plan launches
    public var profileId: String?
    public var profileName: String?
    public var restartRequired: Bool  // D13: COMPUTED by S4 from the signature; a
                                       // fresh plan never requires a restart
    public var restartReason: String?
    public var signature: String      // D13: hash-free plan signature (see planLaunch)
    public var issues: [String]       // warning-level (dropped options) for S7
    public init(workDir: String? = nil, executable: String? = nil, base: String? = nil,
                engineArgs: [String] = [], engineEnv: [String: String] = [:],
                port: Int? = nil, host: String? = nil,
                modelId: String? = nil, modelDir: String? = nil,
                version: String? = nil, tried: [String] = [], mappingFallback: Bool = false,
                error: String? = nil, profileId: String? = nil, profileName: String? = nil,
                restartRequired: Bool = false, restartReason: String? = nil,
                signature: String = "", issues: [String] = []) {
        self.workDir = workDir
        self.executable = executable
        self.base = base
        self.engineArgs = engineArgs
        self.engineEnv = engineEnv
        self.port = port
        self.host = host
        self.modelId = modelId
        self.modelDir = modelDir
        self.version = version
        self.tried = tried
        self.mappingFallback = mappingFallback
        self.error = error
        self.profileId = profileId
        self.profileName = profileName
        self.restartRequired = restartRequired
        self.restartReason = restartReason
        self.signature = signature
        self.issues = issues
    }
}

private func isGGUFModelFile(_ name: String) -> Bool {
    !name.contains("/") && name.hasSuffix(".gguf") && !name.lowercased().contains("mmproj")
}

private func ggufTargetName(_ file: String) -> String {
    var stem = String(file.dropLast(".gguf".count))
    if let split = stem.range(of: #"-\d{5}-of-\d{5}$"#, options: .regularExpression) {
        stem = String(stem[..<split.lowerBound])
    }
    return stem
}

private func modelVariant(_ modelId: String?) -> String? {
    guard let modelId else { return nil }
    let parts = modelId.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 2 else { return nil }
    let repositoryAndVariant = String(parts[1]).split(separator: ":", maxSplits: 1,
                                                       omittingEmptySubsequences: false)
    guard repositoryAndVariant.count == 2, !repositoryAndVariant[1].isEmpty else { return nil }
    return String(repositoryAndVariant[1])
}

/// Whether a snapshot has the GGUF target the launcher's `--model` variant
/// selects, either at its root or in the variant-named folder.
private func cachedGGUFTargetPresent(_ dir: String, variant: String?,
                                     listDir: (String) -> [String]?) -> Bool {
    guard let entries = listDir(dir) else { return false }
    let rootTargets = entries.filter(isGGUFModelFile)
    if let variant {
        let wanted = variant.lowercased()
        if let folder = entries.first(where: { $0.lowercased() == wanted }),
           listDir(dir + "/" + folder)?.contains(where: isGGUFModelFile) == true {
            return true
        }
        return rootTargets.contains { file in
            let name = ggufTargetName(file).lowercased()
            return name == wanted || name.hasSuffix("-" + wanted) || name.hasSuffix("." + wanted)
        }
    }
    return Set(rootTargets.map(ggufTargetName)).count == 1
}

private func hasGGUFTargets(_ dir: String, isDir: (String) -> Bool,
                            listDir: (String) -> [String]?) -> Bool {
    guard let entries = listDir(dir) else { return false }
    if entries.contains(where: isGGUFModelFile) { return true }
    return entries.contains { name in
        let child = dir + "/" + name
        return isDir(child) && listDir(child)?.contains(where: isGGUFModelFile) == true
    }
}

/// Resolve the current complete Hub snapshot by repo id, regardless of the
/// profile's original library source. No Hub requests or model-file reads.
public func cachedHubSnapshot(modelId: String, roots: [String],
                              isDir: (String) -> Bool,
                              fileContents: (String) -> String?,
                              listDir: (String) -> [String]?, allowNestedShards: Bool = true,
                              requiresTokenizer: Bool = true, allowGGUF: Bool = false) -> String? {
    let parts = modelId.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 2, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
    let repositoryAndVariant = String(parts[1]).split(separator: ":", maxSplits: 1,
                                                       omittingEmptySubsequences: false)
    guard !repositoryAndVariant[0].isEmpty, repositoryAndVariant[0] != ".",
          repositoryAndVariant[0] != "..",
          repositoryAndVariant.count == 1 || !repositoryAndVariant[1].isEmpty else { return nil }
    let variant = repositoryAndVariant.count == 2 ? String(repositoryAndVariant[1]) : nil
    for root in roots {
        let repo = root + "/models--" + String(parts[0]) + "--" + String(repositoryAndVariant[0])
        guard let ref = fileContents(repo + "/refs/main")?.trimmingCharacters(in: .whitespacesAndNewlines),
              !ref.isEmpty, !ref.contains("/"), ref != ".", ref != ".." else { continue }
        let snapshot = repo + "/snapshots/" + ref
        guard isDir(snapshot), let entries = listDir(snapshot) else { continue }
        let files = Set(entries)
        if allowGGUF && cachedGGUFTargetPresent(snapshot, variant: variant, listDir: listDir) {
            return snapshot
        }
        guard files.contains("config.json"), fileContents(snapshot + "/config.json") != nil,
              !requiresTokenizer || files.isSuperset(of: ["tokenizer.json", "tokenizer_config.json"]) else { continue }
        if files.contains("model.safetensors") { return snapshot }
        guard let index = fileContents(snapshot + "/model.safetensors.index.json")?.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: index)) as? [String: Any],
              let weights = object["weight_map"] as? [String: String], !weights.isEmpty else { continue }
        let shards = Set(weights.values)
        guard shards.allSatisfy({ shard in
            let parts = shard.split(separator: "/", omittingEmptySubsequences: false)
            guard shard.hasSuffix(".safetensors"), !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
                  let name = parts.last else { return false }
            if parts.count == 1 { return files.contains(String(name)) }
            guard allowNestedShards else { return false }
            let parent = snapshot + "/" + parts.dropLast().joined(separator: "/")
            return listDir(parent)?.contains(String(name)) == true
        }) else { continue }
        return snapshot
    }
    return nil
}

/// Preserve every tensor key, changing only unsupported nested shard filenames.
public func flattenedHubIndex(_ data: Data) throws -> (data: Data, links: [String: String]) {
    guard var index = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          var weights = index["weight_map"] as? [String: String], !weights.isEmpty else {
        throw NSError(domain: "SplashUI.FlatCache", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid safetensors weight index"])
    }
    var used = Set(weights.values)
    var links: [String: String] = [:]
    for source in Set(weights.values).filter({ $0.contains("/") }).sorted() {
        let parts = source.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }), source.hasSuffix(".safetensors") else {
            throw NSError(domain: "SplashUI.FlatCache", code: 2, userInfo: [NSLocalizedDescriptionKey: "Unsafe shard path: \(source)"])
        }
        let name = source == "optiq/optiq_vision.safetensors" ? "vision-optiq.safetensors" : "flat-" + parts.joined(separator: "--")
        guard used.insert(name).inserted else {
            throw NSError(domain: "SplashUI.FlatCache", code: 3, userInfo: [NSLocalizedDescriptionKey: "Flat shard filename collision: \(name)"])
        }
        links[name] = source
        for tensor in weights.keys where weights[tensor] == source { weights[tensor] = name }
    }
    index["weight_map"] = weights
    return (try JSONSerialization.data(withJSONObject: index, options: [.sortedKeys]), links)
}

/// Write only an app-owned index and refs. Model/vision data and metadata are
/// symlinks to the source cache; neither that cache nor the engine is modified.
@discardableResult
public func prepareFlatHubCache(_ doc: ConfigDoc, home: String) throws -> String? {
    guard let profile = doc.profiles.first(where: { $0.id == doc.activeProfile }), let id = profile.model.id else { return nil }
    let fm = FileManager.default
    let roots = [home + "/.cache/huggingface/hub"] + doc.globals.modelFolders.filter { ["hfhub", "hf"].contains($0.id) || ["hfhub", "hf"].contains($0.source) }.map { $0.path }
    guard let source = cachedHubSnapshot(modelId: id, roots: roots,
        isDir: { var d: ObjCBool = false; return fm.fileExists(atPath: $0, isDirectory: &d) && d.boolValue },
        fileContents: { try? String(contentsOfFile: $0, encoding: .utf8) },
        listDir: { try? fm.contentsOfDirectory(atPath: $0) }),
        let original = fm.contents(atPath: source + "/model.safetensors.index.json") else { return nil }
    let flat = try flattenedHubIndex(original)
    guard !flat.links.isEmpty else { return nil }
    let root = home + "/Library/Application Support/SplashUI/hf-flat"
    let repo = root + "/models--" + id.replacingOccurrences(of: "/", with: "--")
    let revision = URL(fileURLWithPath: source).lastPathComponent
    let snapshot = repo + "/snapshots/" + revision
    try fm.createDirectory(atPath: snapshot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    func link(_ name: String, _ sourcePath: String) throws {
        let destination = snapshot + "/" + name
        let target = URL(fileURLWithPath: sourcePath).resolvingSymlinksInPath().path
        if let existing = try? fm.destinationOfSymbolicLink(atPath: destination) {
            if existing == target { return }
            try fm.removeItem(atPath: destination)
        }
        try fm.createSymbolicLink(atPath: destination, withDestinationPath: target)
    }
    for name in try fm.contentsOfDirectory(atPath: source) where name != "model.safetensors.index.json" {
        try link(name, source + "/" + name)
    }
    for (name, path) in flat.links { try link(name, source + "/" + path) }
    let indexPath = snapshot + "/model.safetensors.index.json"
    if fm.contents(atPath: indexPath) != flat.data { try flat.data.write(to: URL(fileURLWithPath: indexPath), options: .atomic) }
    try fm.createDirectory(atPath: repo + "/refs", withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let ref = repo + "/refs/main"
    if (try? String(contentsOfFile: ref, encoding: .utf8)) != revision {
        try revision.write(toFile: ref, atomically: true, encoding: .utf8)
    }
    // HF_HUB_CACHE applies to the whole launcher, including its DFlash2 draft.
    let contract = contractFor(nil, registry: launchRegistry).contract
    let family = deriveFamily(config: try? String(contentsOfFile: source + "/config.json", encoding: .utf8), contract: contract)
    let draftIds: [String]
    if let explicit = profile.options["draft_model"]?.string {
        draftIds = [explicit]
    } else if let family, let draft = contract.familyRegistry[family] {
        draftIds = [draft] + (contract.familyOptionFacts?[family]?.formerDrafts ?? [])
    } else {
        draftIds = []
    }
    // Keep each cached repository under its own name. The engine selects a
    // complete former draft only when its new default is unavailable offline.
    for draftId in draftIds {
        guard let draftSnapshot = cachedHubSnapshot(modelId: draftId, roots: roots,
        isDir: { var d: ObjCBool = false; return fm.fileExists(atPath: $0, isDirectory: &d) && d.boolValue },
        fileContents: { try? String(contentsOfFile: $0, encoding: .utf8) },
        listDir: { try? fm.contentsOfDirectory(atPath: $0) }, requiresTokenizer: false) else { continue }
        let draftRepo = URL(fileURLWithPath: draftSnapshot).deletingLastPathComponent().deletingLastPathComponent().path
        let destination = root + "/models--" + draftId.replacingOccurrences(of: "/", with: "--")
        if let existing = try? fm.destinationOfSymbolicLink(atPath: destination), existing != draftRepo {
            try fm.removeItem(atPath: destination)
        }
        if (try? fm.destinationOfSymbolicLink(atPath: destination)) == nil {
            try fm.createSymbolicLink(atPath: destination, withDestinationPath: draftRepo)
        }
    }
    return root
}


/// The pure launch planner (C3): config.json text + injected FS -> LaunchConfig.
/// Pipeline: parse -> active profile -> `resolveKit` (the kit ladder; D9: NO env)
/// -> `contractFor` (D16: the kit's release.json) -> `enumerateModels` +
/// `classifyModelDir` + `eligibility` (D4) -> `buildArgv` (S2a) -> the plan
/// signature (D13). Every dependency is an injected closure — PURE, testable,
/// no process env reads anywhere (D9: the config is the single source of truth).
/// `now` is reserved for S4 (metadata timestamps); the plan itself is timeless.
public func planLaunch(_ data: Data,
                       home: String,
                       isDir: (String) -> Bool,
                       isExecutable: (String) -> Bool,
                       brewKeg: () -> String? = { nil },
                       kitVersion: (String) -> String? = { _ in nil },
                       fileContents: (String) -> String? = { _ in nil },
                       listDir: (String) -> [String]? = { _ in nil },
                       now: Date = Date()) -> LaunchConfig {
    // 1. the config (the store validated it at save; a plan is a dry-run of it).
    guard let doc = parseConfig(data).doc else {
        return LaunchConfig(error: "config.json is corrupt — the last good config remains in effect")
    }
    // 2. the active profile (S1b guarantees exactly one at startup).
    guard let pid = doc.activeProfile,
          let profile = doc.profiles.first(where: { $0.id == pid }) else {
        return LaunchConfig(error: "no profile is selected — pick one in Settings (06)")
    }
    let g = doc.globals
    let flatRoot = home + "/Library/Application Support/SplashUI/hf-flat"
    let cacheRoots = [home + "/.cache/huggingface/hub"] + g.modelFolders.filter { ["hfhub", "hf"].contains($0.id) || ["hfhub", "hf"].contains($0.source) }.map { $0.path } + [flatRoot]
    let hubSnapshot = profile.model.id.flatMap {
        cachedHubSnapshot(modelId: $0, roots: cacheRoots, isDir: isDir, fileContents: fileContents, listDir: listDir, allowNestedShards: false, allowGGUF: true)
    }
    let source = g.modelFolders.first(where: { $0.id == profile.model.source && $0.source != "auto" })?.source ?? profile.model.source
    let parts = (profile.model.id ?? "").split(separator: "/", omittingEmptySubsequences: false)
    let localModel = hubSnapshot == nil && (!["hfid", "hfhub", "hf"].contains(source) || parts.count != 2 || parts.contains(where: { $0.isEmpty }))
    // Resolve the model before choosing a kit: a 1.5.0 launcher can prepare
    // plain local GGUF/MLX directories, but not legacy Splash packages.
    let model = profile.model
    var selectedDir = model.dir
    var dir = selectedDir ?? hubSnapshot
    var kind: ModelKind? = hubSnapshot == nil ? nil : .hfid
    if let id = model.id {
        for folder in g.modelFolders where hubSnapshot == nil {
            let entries = enumerateModels(folder: folder, isDir: isDir,
                                          fileContents: fileContents, listDir: listDir)
            if let e = entries.first(where: { $0.id == id }) {
                if folder.id == "splash" && e.kind == .assembly && parts.count == 2 {
                    continue
                }
                kind = e.kind
                if let d = e.dir { selectedDir = d; dir = d }
                break
            }
        }
        if kind == nil {
            kind = dir == nil ? .hfid
                : classifyModelDir(dir: dir, id: id, isDir: isDir, fileContents: fileContents)
        }
    }
    let selectedKind = hubSnapshot == nil ? kind : classifyModelDir(dir: selectedDir, id: model.id,
        isDir: isDir, fileContents: fileContents)
    let projectors = localProjectors(selectedDir, listDir: listDir)
    let ambiguousProjector = projectors.count > 1 && profile.options["language_only"]?.bool != true &&
        profile.options["mmproj"]?.string?.isEmpty != false && hubSnapshot != nil
    let selectedDirPreparable = canPrepareLocalDir(selectedDir, isDir: isDir, fileContents: fileContents, listDir: listDir) &&
        selectedKind != .package && selectedKind != .assembly && !ambiguousProjector
    if !selectedDirPreparable, let hubSnapshot { dir = hubSnapshot }
    // Offline is a launch option. Unset means offline only for a model specified from a
    // local folder; a Hugging Face id downloads (one-time) unless the profile sets offline.
    let offlineLaunch = offlineEffective(profile, folders: g.modelFolders)
    var engine = g.engine
    var kr = resolveKit(engine: engine, home: home, isDir: isDir,
                        isExecutable: isExecutable, brewKeg: brewKeg, kitVersion: kitVersion)
    let initialContract = contractFor(kr.version, registry: launchRegistry).contract
    let canPrepareLocal = kr.kit != nil && initialContract.flavor == .launcher &&
        kr.version.map { versionGE($0, "1.5.0") } == true &&
        initialContract.option("model_dir") != nil && selectedDirPreparable
    if localModel && !canPrepareLocal && engine.mode == "auto" {
        var candidates: [String] = []
        for prefix in ["/opt/homebrew", "/usr/local"] {
            let root = prefix + "/Cellar/splash"
            candidates += (listDir(root) ?? []).map { root + "/" + $0 + "/libexec" }
        }
        for root in [home + "/SplashUI/kit", home + "/Documents/code/splash-standalone"] {
            candidates += (listDir(root) ?? []).map { root + "/" + $0 }
        }
        if let path = engine.manualPath { candidates.append(path) }
        let compatible = candidates.filter { path in
            guard let version = kitVersion(path) else { return false }
            return contractFor(version, registry: launchRegistry).contract.flavor == .module && isDir(path) &&
                isExecutable(path + "/engine/splash") &&
                (isExecutable(path + "/python/bin/python") || isExecutable(path + "/python/bin/python3"))
        }.sorted { (kitVersion($0) ?? "").compare(kitVersion($1) ?? "", options: .numeric) == .orderedDescending }
        if let path = compatible.first { engine.mode = "manual"; engine.manualPath = path }
    }
    if engine.mode != g.engine.mode || engine.manualPath != g.engine.manualPath {
        kr = resolveKit(engine: engine, home: home, isDir: isDir,
                        isExecutable: isExecutable, brewKeg: brewKeg, kitVersion: kitVersion)
    }
    guard let kit = kr.kit else {
        return LaunchConfig(version: kr.version, tried: kr.tried, error: kr.error,
                            profileId: profile.id, profileName: profile.name)
    }
    // 4. the contract for THAT kit (D16: exact, else the latest fallback).
    let (contract, fallback) = contractFor(kr.version, registry: launchRegistry)
    let supportsGGUF = contract.flavor == .launcher &&
        fileContents(kit + "/install/upstream.py")?.contains("def _gguf_target(") == true
    guard model.source != "none", let mid = model.id, !mid.isEmpty else {
        return LaunchConfig(version: kr.version, tried: kr.tried,
                            error: "no model selected — pick one in Settings (06)",
                            profileId: profile.id, profileName: profile.name)
    }
    let usingLocalDir = contract.flavor == .launcher &&
        kr.version.map { versionGE($0, "1.5.0") } == true &&
        contract.option("model_dir") != nil && selectedDirPreparable
    if contract.flavor == .launcher && localModel && !usingLocalDir && kind != .package && kind != .assembly {
        let reason = engine.mode == "manual"
            ? "Selected engine v\(kr.version ?? contract.version) cannot load \(mid) from this local directory. Choose a 1.5.0+ launcher for GGUF/MLX, or select a module-form kit for legacy packages."
            : "No installed local-folder-capable engine can load \(mid). Select a local GGUF/MLX directory with a 1.5.0+ engine, or install a module-form engine for legacy packages."
        return LaunchConfig(modelId: mid, modelDir: dir, version: kr.version, tried: kr.tried,
                            error: reason, profileId: profile.id, profileName: profile.name)
    }
    if let issue = localDirOptionError(profile.options, usingLocalDir: usingLocalDir, isDir: isDir,
                                       projectorCount: projectors.count) {
        return LaunchConfig(modelId: mid, modelDir: dir, version: kr.version, tried: kr.tried,
                            error: issue, profileId: profile.id, profileName: profile.name)
    }
    if contract.flavor == .launcher {
        let hasGGUF = dir.map { hasGGUFTargets($0, isDir: isDir, listDir: listDir) } ?? false
        let hasCachedGGUF = dir.map {
            cachedGGUFTargetPresent($0, variant: modelVariant(mid), listDir: listDir)
        } ?? false
        if hasGGUF && !supportsGGUF && !usingLocalDir {
            return LaunchConfig(modelId: mid, modelDir: dir, version: kr.version, tried: kr.tried,
                error: "Engine \(kr.version ?? contract.version) does not support GGUF targets. Choose an installed engine whose upstream adapter supports GGUF (1.3.2 or later).",
                profileId: profile.id, profileName: profile.name)
        }
        if offlineLaunch && !usingLocalDir && kind != .package && kind != .assembly {
            guard let dir, isDir(dir), fileContents(dir + "/config.json") != nil ||
                    (supportsGGUF && hasCachedGGUF) else {
                return LaunchConfig(modelId: mid, version: kr.version, tried: kr.tried,
                    error: "Installed model files for \(mid) are missing a compatible MLX or GGUF snapshot. Offline is on, so nothing downloads them: download this model explicitly or turn off the profile's offline option.",
                    profileId: profile.id, profileName: profile.name)
            }
        }
    }
    let files = modelDirFiles(dir, isDir: isDir, fileContents: fileContents)
    let draftModel = profile.options["draft_model"]?.string
    let family: String? = {
        guard let dir else { return nil }
        return deriveFamily(config: fileContents(dir + "/config.json"), contract: contract)
    }()
    // 6. the eligibility gate (D4): blocked/unrunnable -> a clean error with the
    //    fix; unknown is NOT a gate (the engine decides at load).
    let elig = eligibility(kind: kind!, contract: contract, modelId: mid, modelDir: dir,
                           draftModel: draftModel, family: family, files: files,
                           usingLocalDir: usingLocalDir)
    if elig.verdict == .blocked || elig.verdict == .unrunnable {
        return LaunchConfig(modelId: mid, modelDir: dir, version: kr.version, tried: kr.tried,
                            mappingFallback: fallback, error: elig.reason,
                            profileId: profile.id, profileName: profile.name)
    }
    // 7. the argv (the registry is the ONLY source; D9: the key via env). The
    //    on-disk dir is the resolved one (the module form's positional argument).
    var launchModel = model
    launchModel.dir = dir
    if usingLocalDir { launchModel.id = localServeId(mid) }
    var options = localLaunchOptions(profile.options, dir: selectedDir,
                                     usingLocalDir: usingLocalDir, projectors: projectors)
    if contract.flavor == .launcher { options["offline"] = .bool(offlineLaunch) }
    var built = buildArgv(contract, profileValues: options, model: launchModel, globals: g,
                          localModelDir: usingLocalDir ? dir : nil, family: family)
    if contract.flavor == .launcher, offlineLaunch { built.env["HF_HUB_OFFLINE"] = "1" }
    if contract.flavor == .launcher, !usingLocalDir, let hubSnapshot, hubSnapshot.hasPrefix(flatRoot + "/") {
        built.env["HF_HUB_CACHE"] = flatRoot
    }
    if contract.flavor == .module, let dir, !isDir(dir + "/tokenizer"),
       fileContents(dir + "/tokenizer_config.json") != nil,
       let index = built.args.firstIndex(of: "--tokenizer") {
        built.args[index + 1] = dir
    }
    // A hard error (the per-family --max-context ceiling) refuses the plan even
    // when the rest of the argv built — the engine would reject the flag too.
    if let fatal = built.issues.first(where: { $0.severity == .error }) {
        return LaunchConfig(modelId: mid, modelDir: dir, version: kr.version, tried: kr.tried,
                            mappingFallback: fallback, error: fatal.message,
                            profileId: profile.id, profileName: profile.name)
    }
    if built.args.isEmpty {
        let msg = built.issues.first(where: { $0.severity == .error })?.message
            ?? "cannot build the launch argv"
        return LaunchConfig(modelId: mid, modelDir: dir, version: kr.version, tried: kr.tried,
                            mappingFallback: fallback, error: msg,
                            profileId: profile.id, profileName: profile.name)
    }
    // 8. assemble. The executable: the kit's bundled python (python, then python3).
    let executable: String? =
        isExecutable(kit + "/python/bin/python") ? kit + "/python/bin/python"
        : isExecutable(kit + "/python/bin/python3") ? kit + "/python/bin/python3"
        : nil
    guard let executable else {
        return LaunchConfig(workDir: kit, base: kit, modelId: mid, modelDir: dir,
                            version: kr.version, tried: kr.tried, mappingFallback: fallback,
                            error: "the kit at \(kit) has no usable python (python/bin/python{,3})",
                            profileId: profile.id, profileName: profile.name)
    }
    // The plan signature (D13): everything that reaches the engine — the workdir,
    // the version (the binary itself), the full argv, the key env. A profile
    // rename changes none of these; a port/key/ANE/model/kit/fallback change does.
    var sigParts = [kit, kr.version ?? ""]
    sigParts += built.args
    if let key = built.env["SPLASH_API_KEY"] { sigParts.append(key) }
    return LaunchConfig(workDir: kit, executable: executable, base: kit,
                        engineArgs: built.args, engineEnv: built.env,
                        port: g.port, host: g.host, modelId: launchModel.id, modelDir: dir,
                        version: kr.version, tried: kr.tried, mappingFallback: fallback,
                        profileId: profile.id, profileName: profile.name,
                        signature: sigParts.joined(separator: "\u{1F}"),
                        issues: built.issues.filter { $0.severity == .warning }.map { $0.message })
}

// MARK: - S7: settings-screen display facts (pure)

/// The engine kit the panel was BUILT against (D4): a non-pinned resolved
/// engine must be impossible to miss in the settings UI.
public let builtEngineVersion = "1.3.0"

/// The kit dir's arch + OS from its name — `install.sh` names the kit
/// `<name>-<version>-<arch>-<os>` (e.g. `splash-1.3.0-arm64-macos26`). The
/// display form matches the ENGINE panel's `1.3.0 · ARM64 · MACOS 26` line;
/// a dir that does not follow the pattern yields nils (the line stays quiet).
public func kitArchOS(_ kit: String?) -> (arch: String?, os: String?) {
    guard let kit else { return (nil, nil) }
    let parts = (kit as NSString).lastPathComponent.split(separator: "-").map(String.init)
    guard parts.count >= 3, parts[0] == "splash" else { return (nil, nil) }
    let arch = parts[2].uppercased()
    var os: String? = nil
    if parts.count >= 4 {
        let raw = parts[3]
        // `macos26` -> `MACOS 26` (the display form).
        if raw.lowercased().hasPrefix("macos"), let n = raw.dropFirst(5).first, n.isNumber {
            os = "MACOS " + raw.dropFirst(5)
        } else {
            os = raw.uppercased()
        }
    }
    return (arch, os)
}

/// The ENGINE panel's verdict cap: `valid` (green: the resolved kit's
/// version maps fully onto an authored contract — any engine version is
/// supported), `fallback` (peach: the running version has no authored
/// mapping — running on the latest authored contract, the registry report
/// is the tip), `unrunnable` (red: no kit / the plan cannot launch).
/// A valid version has no build-version annotation. An unrunnable plan's
/// actionable error takes precedence over a mapping fallback.
public func engineVerdict(resolved: Bool, version: String?, error: String?,
                          mappingFallback: Bool) -> (verdict: String, reason: String?) {
    if !resolved {
        return ("unrunnable", error ?? "no engine kit resolved — install it or set a path")
    }
    if let error { return ("unrunnable", error) }
    if mappingFallback {
        return ("fallback", "engine v\(version ?? "?") has no authored mapping — "
            + "using the latest authored startup mapping (FALLBACK MAPPING)")
    }
    return ("valid", nil)
}

/// The panel's target size for a view: the status screen stays at the historic
/// 520pt width; the settings screen widens to 820pt (the three-column layout
/// needs the room, and the extra width goes to the detail column). The height
/// is the JS-reported content height with the app's usual clamps — a 370pt
/// floor (the minimum window height), never taller than the screen minus the menu bar and dock.
public func panelTargetSize(view: String, contentHeight: Int, screenHeight: CGFloat)
    -> (width: CGFloat, height: CGFloat) {
    let width: CGFloat = view == "settings" ? 820 : 520
    let height = min(max(370, CGFloat(contentHeight) + 16), screenHeight - 120)
    return (width, height)
}

/// The GENERAL tab's LAUNCH PREVIEW: the engine argv the profile WOULD launch
/// with, computed without starting anything (the model resolves against the
/// folders exactly as planLaunch does — one code path, one truth). PURE (T1):
/// every FS access is an injected closure. `restart` compares the preview's
/// plan signature (D13: kit + version + argv + key) against the successful
/// session baseline — nil baseline (nothing running/adopted) means the running
/// session matches, so `false`. A blocked/unrunnable model or a missing kit
/// yields an empty argv + the actionable reason (the box shows the fix, red).
public func profilePreview(_ profile: Profile,
                           kit: String?,
                           version: String?,
                           folders: [ModelFolder],
                           isDir: (String) -> Bool,
                           fileContents: (String) -> String?,
                           listDir: (String) -> [String]?,
                           globals: GlobalCfg,
                           baselineSignature: String?,
                           home: String? = nil) -> [String: Any] {
    func done(args: [String], error: String?, restart: Bool) -> [String: Any] {
        ["args": args as [Any], "error": error ?? NSNull(),
         "restart": restart, "version": version ?? NSNull()]
    }
    guard let kit else {
        return done(args: [], error: "no engine kit resolved — install it or set a path", restart: false)
    }
    let contract = contractFor(version, registry: launchRegistry).contract
    let model = profile.model
    guard model.source != "none", let mid = model.id, !mid.isEmpty else {
        return done(args: [], error: "no model selected — pick one in the MODEL pill", restart: false)
    }
    // The same resolution as planLaunch: the fresh enumeration beats a stale
    // stored dir; a vanished model classifies from its stored dir (or hfid).
    let roots = home.map { [$0 + "/.cache/huggingface/hub"] + folders.filter { ["hfhub", "hf"].contains($0.id) || ["hfhub", "hf"].contains($0.source) }.map(\.path) + [$0 + "/Library/Application Support/SplashUI/hf-flat"] } ?? []
    let hubSnapshot = roots.isEmpty ? nil : cachedHubSnapshot(modelId: mid, roots: roots, isDir: isDir,
        fileContents: fileContents, listDir: listDir, allowNestedShards: false, allowGGUF: true)
    var selectedDir = model.dir
    var dir = selectedDir ?? hubSnapshot
    var kind: ModelKind? = hubSnapshot == nil ? nil : .hfid
    for folder in folders where hubSnapshot == nil {
        let entries = enumerateModels(folder: folder, isDir: isDir,
                                      fileContents: fileContents, listDir: listDir)
        if let e = entries.first(where: { $0.id == mid }) {
            kind = e.kind
            if let d = e.dir { selectedDir = d; dir = d }
            break
        }
    }
    if kind == nil {
        kind = dir == nil ? .hfid
            : classifyModelDir(dir: dir, id: mid, isDir: isDir, fileContents: fileContents)
    }
    let selectedKind = hubSnapshot == nil ? kind : classifyModelDir(dir: selectedDir, id: mid,
        isDir: isDir, fileContents: fileContents)
    let projectors = localProjectors(selectedDir, listDir: listDir)
    let ambiguousProjector = projectors.count > 1 && profile.options["language_only"]?.bool != true &&
        profile.options["mmproj"]?.string?.isEmpty != false && hubSnapshot != nil
    let selectedDirPreparable = canPrepareLocalDir(selectedDir, isDir: isDir, fileContents: fileContents, listDir: listDir) &&
        selectedKind != .package && selectedKind != .assembly && !ambiguousProjector
    if !selectedDirPreparable, let hubSnapshot { dir = hubSnapshot }
    let usingLocalDir = contract.flavor == .launcher &&
        version.map { versionGE($0, "1.5.0") } == true &&
        contract.option("model_dir") != nil && selectedDirPreparable
    if let issue = localDirOptionError(profile.options, usingLocalDir: usingLocalDir, isDir: isDir,
                                       projectorCount: projectors.count) {
        return done(args: [], error: issue, restart: false)
    }
    let files = modelDirFiles(dir, isDir: isDir, fileContents: fileContents)
    let draftModel = profile.options["draft_model"]?.string
    let family: String? = {
        guard let dir else { return nil }
        return deriveFamily(config: fileContents(dir + "/config.json"), contract: contract)
    }()
    let elig = eligibility(kind: kind!, contract: contract, modelId: mid, modelDir: dir,
                           draftModel: draftModel, family: family, files: files,
                           usingLocalDir: usingLocalDir)
    if elig.verdict == .blocked || elig.verdict == .unrunnable {
        return done(args: [], error: elig.reason, restart: false)
    }
    var launchModel = model
    launchModel.dir = dir
    if usingLocalDir { launchModel.id = localServeId(mid) }
    var options = localLaunchOptions(profile.options, dir: selectedDir,
                                     usingLocalDir: usingLocalDir, projectors: projectors)
    if contract.flavor == .launcher { options["offline"] = .bool(offlineEffective(profile, folders: folders)) }
    let built = buildArgv(contract, profileValues: options, model: launchModel, globals: globals,
                          localModelDir: usingLocalDir ? dir : nil, family: family)
    if let fatal = built.issues.first(where: { $0.severity == .error }) {
        return done(args: [], error: fatal.message, restart: false)
    }
    if built.args.isEmpty {
        let msg = built.issues.first(where: { $0.severity == .error })?.message
            ?? "cannot build the launch argv"
        return done(args: [], error: msg, restart: false)
    }
    var sigParts = [kit, version ?? ""]
    sigParts += built.args
    if let key = built.env["SPLASH_API_KEY"] { sigParts.append(key) }
    let sig = sigParts.joined(separator: "\u{1F}")
    let restart = baselineSignature.map { sig != $0 } ?? false
    return done(args: built.args, error: nil, restart: restart)
}

/// A failed startup must remain recoverable in Settings, even after a past session.
public func autoQuitDecision(procGone: Bool, everUp: Bool, downFor: TimeInterval,
                             userStopped: Bool, launchFailed: Bool) -> Bool {
    procGone && everUp && !userStopped && !launchFailed && downFor > 10
}

/// Preserve the engine's actual stdout/stderr alongside the process exit status.
public func engineStartupFailure(exitStatus: Int32, output: String) -> String {
    let detail = output.trimmingCharacters(in: .whitespacesAndNewlines)
    let summary = "Engine exited before it became ready (exit status \(exitStatus))."
    return detail.isEmpty ? summary : summary + "\n\n" + detail
}


public func requestRowId(current: Int, lineHasId: Int?) -> (id: Int, next: Int) {
    let id = lineHasId ?? current
    return (id, max(current, id == Int.max ? Int.max : id + 1))
}

public func inFlight(prefilling: Int, decoding: Int, frontendActive: Int) -> Bool {
    prefilling > 0 || decoding > 0 || frontendActive > 0
}

public func prefillProgress(prefilledTotal: Double, prefillBase: Double?) -> Double? {
    guard let base = prefillBase, base.isFinite, prefilledTotal.isFinite else { return nil }
    return max(0, prefilledTotal - base)
}

// Prefill completion percentage: done_fresh ÷ estFresh, clamped to 0...100 (or
// 0...cap). `done` is the request's fresh (uncached) prefill-token counter delta
// since it started; `estFresh` is an estimate of the same fresh-tail quantity it
// will total (numerator and denominator are commensurate). nil when estFresh is
// nil or <= 0 (no honest estimate); a stale/under-sized estimate that the counter
// runs past clamps to the ceiling — never > the ceiling, never NaN.
// `cap` holds the readout below 100 while the engine still reports an in-flight
// prefill (the scheduler is the only trustworthy prefill→decode signal; the
// extrapolated pct can otherwise flash 100% seconds before the first token).
public func prefillPct(done: Double, estFresh: Double?, cap: Double? = nil) -> Double? {
    guard let est = estFresh, est.isFinite, est > 0 else { return nil }
    let ceiling = cap.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 100
    return min(ceiling, max(0, 100 * done / est))
}

// Session fallback for a synthesized in-flight row whose prompt size the Request
// log has not logged yet: the mean fresh (uncached) tail over recent completions
// as (input, cached) pairs. nil when the window is empty or nothing fresh was
// ever observed.
public func meanFreshTail(fresh: [(Int, Int)]) -> Double? {
    let vals = fresh.map { p in max(0, p.0 - p.1) }
    guard !vals.isEmpty, vals.contains(where: { $0 > 0 }) else { return nil }
    return Double(vals.reduce(0) { $0 + $1 }) / Double(vals.count)
}

// Completion ETA from autoregression on the live prefill rate: the remaining
// fresh tail ÷ the measured prefill rate, recomputed every tick so it naturally
// shrinks as the rate updates. nil when the rate is nil or <= 0, or estFresh is
// nil/<= 0 (no estimate); negative remaining clamps to 0.
public func prefillEta(done: Double, estFresh: Double?, rate: Double?) -> Double? {
    guard let est = estFresh, est.isFinite, est > 0,
          let r = rate, r > 0, r.isFinite else { return nil }
    return max(0, est - done) / r
}

// Rate extrapolation for a chunk-stepped prefill counter. The engine commits
// splash_prefill_input_tokens_total in ~2048-token ANE-FFN steps (~8 s apart), so
// the raw counter sits flat for most of a chunk. Rather than projecting the
// fraction of the current chunk (which reads 0% until the first commit), we
// autoregress the live prefill rate over the time since the counter last moved,
// so the readout climbs from the start.
//   proj = workDone + (age − ageAtLastCommit) × rate
// clamped to [workDone, estFresh]: never below the counter (it is the truth) and
// never above estFresh (→ 100%, never >100). ageAtLastCommit is the row's age when
// the counter last moved (0 if it never moved). A nil rate returns the stepped
// counter (honest fallback — unchanged behavior). Monotone in age for fixed
// inputs; equals workDone at age == ageAtLastCommit.
public func prefillProjectedDone(workDone: Double, ageAtLastCommit: Double,
                                 age: Double, rate: Double?, estFresh: Double?) -> Double {
    guard workDone.isFinite, age.isFinite, ageAtLastCommit.isFinite,
          let r = rate, r > 0, r.isFinite else { return max(0, workDone) }
    let elapsed = max(0, age - ageAtLastCommit)
    var proj = max(0, workDone) + elapsed * r
    if let est = estFresh, est.isFinite, est > 0 { proj = min(proj, est) }
    return proj
}

// Three-rung rate for prefill extrapolation and ETA: the live per-prefill sample,
// then the 15 s latch, then the engine's session-wide prefill rate. The displayed
// tok/s readout is the live sample only (never this) — this only feeds the
// projected done-value and the ETA, so a cold request on a warm idle engine
// still climbs from the start.
public func prefillProjRate(live: Double?, latch: Double?, engine: Double?) -> Double? {
    func ok(_ v: Double?) -> Double? { v.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } }
    return ok(live) ?? ok(latch) ?? ok(engine)
}

// The prefill counter commits in ~2048-token steps, so a 1 s-delta rate sample that
// straddles a commit edge reads the whole chunk over the poll interval (~2000 tok/s
// against a ~128 tok/s sustained rate). The request-cumulative rate (tokens actually
// committed ÷ real elapsed time) self-averages over the request's life and is the one
// rate free of that edge spike — until the first commit lands, it under-reads (age
// includes pre-commit queue/wait time), so it is only trusted once it has seen at
// least one full chunk (minCommitted, ~2048 tokens).
public func prefillCumulativeRate(workDone: Double, age: Double, minCommitted: Double = 2048) -> Double? {
    guard workDone.isFinite, workDone >= minCommitted, age.isFinite, age > 0.5 else { return nil }
    let r = workDone / age
    return r.isFinite && r > 0 ? r : nil
}

// Extrapolation-rate guard against the chunk-edge spike. `raw` is the three-rung
// instantaneous rate; `cumulative` is the request-cumulative rate (nil until the
// first full chunk commits). A live spike over-runs the cumulative (raw > cumulative)
// → clamp to the cumulative; a legitimate low instantaneous sample (raw < cumulative,
// a mid-chunk flat window) is kept. Never raises the rate, never lowers it below a
// genuine measurement.
public func calibratePrefillRate(raw: Double?, cumulative: Double?) -> Double? {
    guard let r = raw, r.isFinite, r > 0 else { return nil }
    if let c = cumulative, c.isFinite, c > 0, r > c { return c }
    return r
}

// Diagnostic: the age (s) at which a time-series of (age, pct) samples first
// crosses `pct` (100, or a cap like 99), linearly interpolated between samples.
// nil when the series never reached that level (e.g. it was capped and the
// scheduler never flipped).
public func ageAtPctCross(samples: [(age: Double, pct: Double)], pct: Double) -> Double? {
    guard let first = samples.first, first.pct >= pct else {
        for i in samples.indices.dropFirst() {
            let a = samples[i - 1], b = samples[i]
            guard b.pct >= pct else { continue }
            let span = b.pct - a.pct
            let f = span > 0 ? (pct - a.pct) / span : 1
            return a.age + f * (b.age - a.age)
        }
        return nil
    }
    return first.age
}

// "12 s" under a minute, "1m 23 s" at/above (seconds ceil'd). nil when no ETA.
public func prefillEtaText(sec: Double?) -> String? {
    guard let s = sec, s.isFinite, s >= 0 else { return nil }
    let i = Int(ceil(s))
    return i >= 60 ? "\(i / 60)m \(i % 60) s" : "\(i) s"
}

public func prefillBaseline(prefilling: Bool, wasPrefilling: Bool, current: Double?, prefilledTotal: Double?) -> Double? {
    guard prefilling else { return current }
    let validTotal = prefilledTotal.flatMap { $0.isFinite ? $0 : nil }
    return !wasPrefilling || current == nil ? validTotal : current
}

public func telemetryInt(_ value: Double?) -> Int {
    guard let value = value, value.isFinite else { return 0 }
    return Int(exactly: value.rounded(.towardZero)) ?? 0
}

public func rssBytesFromPsOutput(_ text: String) -> Int64? {
    guard let kib = Int64(text.trimmingCharacters(in: .whitespacesAndNewlines)),
          kib >= 0, kib <= Int64.max / 1024 else { return nil }
    return kib * 1024
}
// MARK: - config.json (S1a): JSON value language, serialization, schema, store

/// A generic JSON value — the file's value language. `options` is a flat map of
/// these (grouping is display-only, T10); unknown top-level keys are preserved as
/// these verbatim (forward-compat). Deliberately not Codable: both file formats
/// (pretty, canonical) come from the deterministic serializer below, which avoids
/// JSONEncoder's `240.0`-style double rendering.
public enum JSONValue: Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    /// Bridge Foundation/JSON values (NSDictionary/NSArray/NSNumber/NSNull, …) in.
    /// NSNumber is checked BEFORE Bool: in Swift an NSNumber from JSONSerialization
    /// bridges to Bool for ANY number, so JSON `1` would otherwise become `true`.
    /// JSON true/false and a Swift Bool both arrive as CFBoolean — the precise
    /// discriminator (a plain JSON number is __NSCFNumber, not a CFBoolean).
    public init(any: Any) {
        if any is NSNull { self = .null; return }
        if any is NSNumber {
            let n = any as! NSNumber
            if CFGetTypeID(n as CFTypeRef) == CFBooleanGetTypeID() { self = .bool(n.boolValue) }
            else { self = .number(n.doubleValue) }
            return
        }
        if let b = any as? Bool { self = .bool(b); return }
        if let s = any as? String { self = .string(s); return }
        if let a = any as? [Any] { self = .array(a.map { JSONValue(any: $0) }); return }
        if let o = any as? [String: Any] { self = .object(o.mapValues { JSONValue(any: $0) }); return }
        self = .null
    }

    /// Bridge back out to Foundation JSON types (NSNull/Bool/Double/String/[Any]/[String: Any]).
    public var any: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return b
        case .number(let n): return n
        case .string(let s): return s
        case .array(let a): return a.map { $0.any }
        case .object(let o): return o.mapValues { $0.any }
        }
    }

    public var number: Double? { if case .number(let n) = self { return n }; return nil }
    public var string: String? { if case .string(let s) = self { return s }; return nil }
    public var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    public var array: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
    public var object: [String: JSONValue]? { if case .object(let o) = self { return o }; return nil }
    public subscript(key: String) -> JSONValue? { object?[key] }
}

func jsonString(_ value: JSONValue, indent: Int) -> String {
    func esc(_ s: String) -> String {
        var out = "\""
        for scalar in s.unicodeScalars {
            let v = scalar.value
            if v == 0x22 { out += "\\\"" }
            else if v == 0x5C { out += "\\\\" }
            else if v == 0x0A { out += "\\n" }
            else if v == 0x0D { out += "\\r" }
            else if v == 0x09 { out += "\\t" }
            else if v == 0x08 { out += "\\b" }
            else if v == 0x0C { out += "\\f" }
            else if v < 0x20 { out += String(format: "\\u%04x", v) }
            else { out.unicodeScalars.append(scalar) }
        }
        return out + "\""
    }
    func num(_ n: Double) -> String {
        // Whole numbers render without a fractional part (240, not 240.0) — keeps
        // hand-inspectable files and the canonical gate stable.
        if n.isFinite, n == n.rounded(), abs(n) < 9_007_199_254_740_992 {
            return String(Int64(n))
        }
        return String(n)
    }
    var s = ""
    func render(_ v: JSONValue, depth: Int) {
        let pretty = indent >= 0
        let pad = pretty ? String(repeating: " ", count: depth * indent) : ""
        let padIn = pretty ? String(repeating: " ", count: (depth + 1) * indent) : ""
        let sep = pretty ? "\n" : ""
        let kv = pretty ? ": " : ":"
        switch v {
        case .null: s += "null"
        case .bool(let b): s += b ? "true" : "false"
        case .number(let n): s += num(n)
        case .string(let str): s += esc(str)
        case .array(let a):
            if a.isEmpty { s += "[]" }
            else {
                s += "[" + sep
                for (i, x) in a.enumerated() {
                    if i > 0 { s += "," + sep }
                    s += padIn
                    render(x, depth: depth + 1)
                }
                s += sep + pad + "]"
            }
        case .object(let o):
            let keys = o.keys.sorted()
            if keys.isEmpty { s += "{}" }
            else {
                s += "{" + sep
                for (i, k) in keys.enumerated() {
                    if i > 0 { s += "," + sep }
                    s += padIn + esc(k) + kv
                    render(o[k]!, depth: depth + 1)
                }
                s += sep + pad + "}"
            }
        }
    }
    render(value, depth: 0)
    return s
}

/// Compact deterministic form (sorted keys, no whitespace): the tick change-gate
/// compares these strings, so an unchanged config never re-sends `cfg`.
public func canonicalJSONString(_ value: JSONValue) -> String {
    jsonString(value, indent: -1)
}

/// The on-disk form: 2-space pretty, sorted keys, trailing newline.
public func prettyJSONString(_ value: JSONValue) -> String {
    jsonString(value, indent: 2) + "\n"
}

// MARK: - Config schema (contract C1, schema_version 1)

/// The app's config format version — NOT the engine version (that is detected per
/// kit from release.json, D16). v1 is the first version.
public let configSchemaVersion = 1

public struct ModelFolder: Equatable {
    public var id: String        // "lmstudio" | "ollama" | "hfhub" | "splash" | "installroot" | "u-<n>"
    public var path: String
    public var source: String    // "auto" | "manual"
    public init(id: String, path: String, source: String) {
        self.id = id; self.path = path; self.source = source
    }
}

public struct EngineCfg: Equatable {
    public var mode: String          // "auto" | "manual"
    public var manualPath: String?   // required when mode == "manual" (warned, never blocks)
    public var brew: Bool            // Homebrew rung of the discovery ladder (auto mode)
    public init(mode: String = "auto", manualPath: String? = nil, brew: Bool = true) {
        self.mode = mode; self.manualPath = manualPath; self.brew = brew
    }
}

public struct GlobalCfg: Equatable {
    public var engine: EngineCfg
    public var modelFolders: [ModelFolder]
    /// HTTP bind address (engine `--host`, always emitted). Local-only default.
    public var host: String
    public var port: Int
    public var apiKey: String
    /// Extra HTTP Host names the engine accepts (`--allowed-host`, repeatable).
    public var allowedHosts: [String]
    /// Origins whose pages may call the API (`--allowed-origin`, repeatable).
    public var allowedOrigins: [String]
    /// The engine's chat page (`--no-webui` is the inverse; ON = the engine default).
    public var webUI: Bool
    public init(engine: EngineCfg = EngineCfg(), modelFolders: [ModelFolder] = [],
                host: String = "127.0.0.1", port: Int = 8123, apiKey: String = "splash-standalone-1",
                allowedHosts: [String] = [], allowedOrigins: [String] = [], webUI: Bool = true) {
        self.engine = engine; self.modelFolders = modelFolders
        self.host = host; self.port = port; self.apiKey = apiKey
        self.allowedHosts = allowedHosts; self.allowedOrigins = allowedOrigins
        self.webUI = webUI
    }
}

public struct ProfileModel: Equatable {
    public var source: String   // a model_folders id, or "hfid" (id-only), or "none"
    public var id: String?      // owner/repo[:variant]; null for "none"
    public var dir: String?     // resolved on-disk dir (scan/save time); null for "hfid"
    public init(source: String, id: String? = nil, dir: String? = nil) {
        self.source = source; self.id = id; self.dir = dir
    }
}

public struct ProfileFailure: Equatable {
    public var at: String
    public var message: String
    public init(at: String, message: String) { self.at = at; self.message = message }
}

public struct ProfileMeta: Equatable {
    public var createdAt: String?
    public var lastUsedAt: String?
    public var lastSuccessfulLaunch: String?
    public var lastFailure: ProfileFailure?
    public init(createdAt: String? = nil, lastUsedAt: String? = nil,
                lastSuccessfulLaunch: String? = nil, lastFailure: ProfileFailure? = nil) {
        self.createdAt = createdAt; self.lastUsedAt = lastUsedAt
        self.lastSuccessfulLaunch = lastSuccessfulLaunch; self.lastFailure = lastFailure
    }
}

public struct Profile: Equatable {
    public var id: String
    public var name: String
    public var model: ProfileModel
    /// Flat OptionDef-keyed value map (T10 — grouping is display-only). Unknown keys
    /// are KEPT on load (a value saved under a newer mapping must survive a downgrade);
    /// S7 renders them stale (shown-disabled), never an error.
    public var options: [String: JSONValue]
    public var meta: ProfileMeta
    public init(id: String, name: String, model: ProfileModel,
                options: [String: JSONValue] = [:], meta: ProfileMeta = ProfileMeta()) {
        self.id = id; self.name = name; self.model = model
        self.options = options; self.meta = meta
    }
}

public struct ConfigDoc: Equatable {
    public var globals: GlobalCfg
    public var profiles: [Profile]
    public var activeProfile: String?
    /// Unknown top-level keys, preserved verbatim on save (forward-compat).
    public var reserved: [String: JSONValue]
    /// S5/D10: the first-run modal was shown once and dismissed.
    public var firstRunShown: Bool = false
    public init(globals: GlobalCfg = GlobalCfg(), profiles: [Profile] = [],
                activeProfile: String? = nil, reserved: [String: JSONValue] = [:],
                firstRunShown: Bool = false) {
        self.globals = globals; self.profiles = profiles
        self.activeProfile = activeProfile; self.reserved = reserved
        self.firstRunShown = firstRunShown
    }
}

/// The {ok, errors, warnings} shape that config.save / config.validate reply with
/// (one tick of `cfg.result`, then nulled).
public struct ConfigSaveResult: Equatable {
    public var ok: Bool
    public var errors: [String]
    public var warnings: [String]
    public init(ok: Bool, errors: [String] = [], warnings: [String] = []) {
        self.ok = ok; self.errors = errors; self.warnings = warnings
    }
}

/// Why a config file could not be used.
public enum ConfigLoadError: Equatable {
    /// Corrupt: unparseable JSON, or a known field with a wrong type / rule violation.
    /// The file is left untouched; the caller keeps last-good or the defaults.
    case invalidFormat(String)
    /// The file is a newer schema version: load read-only, never write (forward data).
    case versionTooNew(fileVersion: Int, appVersion: Int)
}
// MARK: - Parse / migrate / serialize

/// Strict (same-version) and lenient (forward-version) readers for known fields.
/// Missing or null -> the field's default. Present but wrong-typed -> corrupt in
/// strict mode, degraded to the default in lenient mode (forward data is never
/// destroyed; the file just isn't understood by this app).
private struct ConfigParser {
    /// Unknown keys encountered inside known containers (dropped on save; reported
    /// for a one-shot console log — the file's data is never silently lost in place).
    var dropped: [String] = []
    var lenient = false

    enum DecodeError: Error, Equatable {
        case badType(String)
        case badValue(String)
    }

    private func str(_ v: JSONValue?, _ path: String, def: String? = nil) throws -> String? {
        guard let v = v, v != .null else { return def }
        if let s = v.string { return s }
        if !lenient { throw DecodeError.badType("\(path) must be a string") }
        return def
    }
    private func int(_ v: JSONValue?, _ path: String, def: Int? = nil) throws -> Int? {
        guard let v = v, v != .null else { return def }
        if let n = v.number, n.isFinite, n == n.rounded(), abs(n) < 9_007_199_254_740_992 {
            return Int(n)
        }
        if !lenient { throw DecodeError.badType("\(path) must be an integer") }
        return def
    }
    private func bool(_ v: JSONValue?, _ path: String, def: Bool? = nil) throws -> Bool? {
        guard let v = v, v != .null else { return def }
        if let b = v.bool { return b }
        if !lenient { throw DecodeError.badType("\(path) must be a boolean") }
        return def
    }
    private func obj(_ v: JSONValue?, _ path: String) throws -> [String: JSONValue]? {
        guard let v = v, v != .null else { return nil }
        if let o = v.object { return o }
        if !lenient { throw DecodeError.badType("\(path) must be an object") }
        return nil
    }
    private func arr(_ v: JSONValue?, _ path: String) throws -> [JSONValue]? {
        guard let v = v, v != .null else { return nil }
        if let a = v.array { return a }
        if !lenient { throw DecodeError.badType("\(path) must be an array") }
        return nil
    }
    private mutating func collectDropped(_ o: [String: JSONValue], known: [String], under: String) {
        let knownSet = Set(known)
        for k in o.keys where !knownSet.contains(k) {
            dropped.append(under.isEmpty ? k : under + "." + k)
        }
    }

    private mutating func decodeEngine(_ v: JSONValue?) throws -> EngineCfg {
        guard let e = try obj(v, "globals.engine") else { return EngineCfg() }
        var mode = "auto"
        if let m = try str(e["mode"], "globals.engine.mode", def: "auto") { mode = m }
        if mode != "auto" && mode != "manual" {
            if !lenient { throw DecodeError.badValue("globals.engine.mode must be \"auto\" or \"manual\"") }
        }
        let manualPath = try str(e["manual_path"], "globals.engine.manual_path")
        let brew = (try bool(e["brew"], "globals.engine.brew", def: true)) ?? true
        collectDropped(e, known: ["mode", "manual_path", "brew"], under: "globals.engine")
        return EngineCfg(mode: mode, manualPath: manualPath, brew: brew)
    }

    private mutating func decodeGlobals(_ v: JSONValue?) throws -> GlobalCfg {
        var engine = EngineCfg()
        var folders = [ModelFolder]()
        var host = "127.0.0.1"
        var port = 8123
        var apiKey = "splash-standalone-1"
        var allowedHosts = [String]()
        var allowedOrigins = [String]()
        var webUI = true
        guard let g = try obj(v, "globals") else {
            return GlobalCfg(engine: engine, modelFolders: folders, host: host, port: port,
                              apiKey: apiKey, allowedHosts: allowedHosts,
                              allowedOrigins: allowedOrigins, webUI: webUI)
        }
        engine = try decodeEngine(g["engine"])
        if let f = try arr(g["model_folders"], "globals.model_folders") {
            var idx = 0
            for entry in f {
                guard let o = entry.object else {
                    if lenient { idx += 1; continue }
                    throw DecodeError.badType("globals.model_folders[\(idx)] must be an object")
                }
                let id = try str(o["id"], "globals.model_folders[\(idx)].id")
                let path = try str(o["path"], "globals.model_folders[\(idx)].path")
                guard id != nil, path != nil else {
                    dropped.append("globals.model_folders[\(idx)] (missing id or path)")
                    idx += 1
                    continue
                }
                let source = (try str(o["source"], "globals.model_folders[\(idx)].source", def: "auto")) ?? "auto"
                collectDropped(o, known: ["id", "path", "source"], under: "globals.model_folders[\(idx)]")
                folders.append(ModelFolder(id: id!, path: path!, source: source))
                idx += 1
            }
        }
        host = (try str(g["host"], "globals.host", def: "127.0.0.1")) ?? "127.0.0.1"
        if host.isEmpty { host = "127.0.0.1" }   // an emptied HOST field means "back to the default"
        port = (try int(g["port"], "globals.port", def: 8123)) ?? 8123
        apiKey = (try str(g["api_key"], "globals.api_key", def: "splash-standalone-1")) ?? "splash-standalone-1"
        func stringList(_ v: JSONValue?, _ path: String) throws -> [String] {
            guard let a = try arr(v, path) else { return [] }
            var out = [String]()
            for (i, e) in a.enumerated() {
                guard let s = e.string else {
                    if lenient { continue }
                    throw DecodeError.badType("\(path)[\(i)] must be a string")
                }
                if !s.isEmpty { out.append(s) }
            }
            return out
        }
        allowedHosts = try stringList(g["allowed_hosts"], "globals.allowed_hosts")
        allowedOrigins = try stringList(g["allowed_origins"], "globals.allowed_origins")
        webUI = (try bool(g["web_ui"], "globals.web_ui", def: true)) ?? true
        collectDropped(g, known: ["engine", "model_folders", "host", "port", "api_key",
                                  "allowed_hosts", "allowed_origins", "web_ui"], under: "globals")
        // Strict field rules (the data contract) — enforced on same-version files;
        // a forward file degrades leniently instead.
        if !lenient {
            if !(1...65535).contains(port) {
                throw DecodeError.badValue("globals.port must be between 1 and 65535 (got \(port))")
            }
            if apiKey.isEmpty { throw DecodeError.badValue("globals.api_key must not be empty") }
            if host.isEmpty { throw DecodeError.badValue("globals.host must not be empty") }
        }
        return GlobalCfg(engine: engine, modelFolders: folders, host: host, port: port,
                         apiKey: apiKey, allowedHosts: allowedHosts,
                         allowedOrigins: allowedOrigins, webUI: webUI)
    }

    private mutating func decodeProfiles(_ v: JSONValue?) throws -> [Profile] {
        guard let list = try arr(v, "profiles") else { return [] }
        var out = [Profile]()
        var idx = 0
        for entry in list {
            guard let o = entry.object else {
                if lenient { idx += 1; continue }
                throw DecodeError.badType("profiles[\(idx)] must be an object")
            }
            let id = try str(o["id"], "profiles[\(idx)].id")
            let name = (try str(o["name"], "profiles[\(idx)].name", def: "")) ?? ""
            guard id != nil else {
                dropped.append("profiles[\(idx)] (missing id)")
                idx += 1
                continue
            }
            var source = "none"
            var modelId: String? = nil
            var modelDir: String? = nil
            if let m = try obj(o["model"], "profiles[\(idx)].model") {
                if let s = try str(m["source"], "profiles[\(idx)].model.source", def: "none") { source = s }
                modelId = try str(m["id"], "profiles[\(idx)].model.id")
                modelDir = try str(m["dir"], "profiles[\(idx)].model.dir")
                collectDropped(m, known: ["source", "id", "dir"], under: "profiles[\(idx)].model")
            }
            var options: [String: JSONValue] = [:]
            if let opts = try obj(o["options"], "profiles[\(idx)].options") {
                options = opts   // unknown option keys are KEPT (stale is S7; never dropped)
            }
            var meta = ProfileMeta()
            if let me = try obj(o["meta"], "profiles[\(idx)].meta") {
                let createdAt = try str(me["created_at"], "profiles[\(idx)].meta.created_at")
                let lastUsedAt = try str(me["last_used_at"], "profiles[\(idx)].meta.last_used_at")
                let lastSuccess = try str(me["last_successful_launch"], "profiles[\(idx)].meta.last_successful_launch")
                var lastFailure: ProfileFailure? = nil
                if let f = try obj(me["last_failure"], "profiles[\(idx)].meta.last_failure") {
                    let at = try str(f["at"], "profiles[\(idx)].meta.last_failure.at")
                    let message = try str(f["message"], "profiles[\(idx)].meta.last_failure.message")
                    if at != nil || message != nil {
                        lastFailure = ProfileFailure(at: at ?? "", message: message ?? "")
                    }
                    collectDropped(f, known: ["at", "message"], under: "profiles[\(idx)].meta.last_failure")
                }
                meta = ProfileMeta(createdAt: createdAt, lastUsedAt: lastUsedAt,
                                   lastSuccessfulLaunch: lastSuccess, lastFailure: lastFailure)
                collectDropped(me, known: ["created_at", "last_used_at", "last_successful_launch", "last_failure"],
                               under: "profiles[\(idx)].meta")
            }
            collectDropped(o, known: ["id", "name", "model", "options", "meta"], under: "profiles[\(idx)]")
            out.append(Profile(id: id!, name: name,
                               model: ProfileModel(source: source, id: modelId, dir: modelDir),
                               options: options, meta: meta))
            idx += 1
        }
        return out
    }

    mutating func parse(top: [String: JSONValue]) throws -> ConfigDoc {
        let globals = try decodeGlobals(top["globals"])
        let profiles = try decodeProfiles(top["profiles"])
        var active: String? = nil
        if let a = top["active_profile"], a != .null {
            active = try str(a, "active_profile")
        }
        var reserved: [String: JSONValue] = [:]
        let knownTop: Set<String> = ["schema_version", "globals", "profiles", "active_profile", "first_run_shown"]
        for (k, v) in top where !knownTop.contains(k) { reserved[k] = v }
        let shown = top["first_run_shown"].flatMap { $0.bool } ?? false
        return ConfigDoc(globals: globals, profiles: profiles, activeProfile: active, reserved: reserved, firstRunShown: shown)
    }
}

/// Parse a config.json byte stream.
///
/// - Missing known fields degrade to their documented defaults (a hand-edited file
///   is recoverable); a KNOWN field with a wrong type or rule violation is corrupt.
/// - `schema_version` absent -> 1 (the first version); non-integer -> corrupt.
/// - `version < app` -> the ordered migrator runs (v1: identity).
/// - `version > app` -> lenient read-only doc (nil when even that fails) + `.versionTooNew`;
///   the file is never written back.
/// - corrupt -> `doc == nil` + `.invalidFormat` (the store keeps last-good or defaults;
///   the file is left untouched).
public func parseConfig(_ data: Data) -> (doc: ConfigDoc?, error: ConfigLoadError?, droppedKeys: [String]) {
    let tree: JSONValue
    do {
        tree = JSONValue(any: try JSONSerialization.jsonObject(with: data, options: []))
    } catch {
        return (nil, .invalidFormat("config.json is not valid JSON: \(error.localizedDescription)"), [])
    }
    guard let top = tree.object else {
        return (nil, .invalidFormat("config.json: the top level must be a JSON object"), [])
    }
    var fileVersion = 1
    if let sv = top["schema_version"], sv != .null {
        if let n = sv.number, n.isFinite, n == n.rounded(), n >= 0 {
            fileVersion = Int(n)
        } else {
            return (nil, .invalidFormat("config.json: schema_version must be a non-negative integer"), [])
        }
    }
    if fileVersion > configSchemaVersion {
        var p = ConfigParser()
        p.lenient = true
        let doc = try? p.parse(top: top)
        return (doc, .versionTooNew(fileVersion: fileVersion, appVersion: configSchemaVersion), p.dropped)
    }
    var p = ConfigParser()
    do {
        let doc = try p.parse(top: top)
        let migrated = migrate(doc, from: max(1, fileVersion), to: configSchemaVersion)
        return (migrated, nil, p.dropped)
    } catch let e as ConfigParser.DecodeError {
        let message: String
        switch e {
        case .badType(let m), .badValue(let m): message = "config.json: \(m)"
        }
        return (nil, .invalidFormat(message), p.dropped)
    } catch {
        return (nil, .invalidFormat("config.json: invalid format"), p.dropped)
    }
}

/// Ordered schema migrator: runs the version steps `from -> from+1 -> … -> to`.
/// v1 is the first version, so there is nothing to do yet (identity). Future
/// schema versions add one step each.
public func migrate(_ doc: ConfigDoc, from version: Int, to target: Int) -> ConfigDoc {
    guard version < target else { return doc }
    var d = doc
    var v = max(1, version)   // pre-v1 clamps to v1 (the first version)
    while v < target {
        d = migrateStep(d, from: v)
        v += 1
    }
    return d
}

/// One migration step: schema version `v` -> `v + 1`. v1 is the first version,
/// so the step is the identity; future schema versions add their step here
/// (the migrator runs the steps in order, v1 -> v2 -> …).
private func migrateStep(_ doc: ConfigDoc, from v: Int) -> ConfigDoc {
    switch v {
    case 1: break   // v1 -> v2 (when v2 exists) lands here.
    default: break
    }
    return doc
}

/// Serialize a doc to file bytes: stamps the current `schema_version`, preserves
/// unknown top-level keys verbatim (forward-compat), pretty-prints with sorted keys.
public func configData(_ doc: ConfigDoc, schemaVersion: Int = configSchemaVersion) -> Data {
    var top: [String: JSONValue] = [
        "schema_version": .number(Double(schemaVersion)),
        "globals": .object([
            "engine": .object([
                "mode": .string(doc.globals.engine.mode),
                "manual_path": doc.globals.engine.manualPath.map(JSONValue.string) ?? .null,
                "brew": .bool(doc.globals.engine.brew),
            ]),
            "model_folders": .array(doc.globals.modelFolders.map {
                .object(["id": .string($0.id), "path": .string($0.path), "source": .string($0.source)])
            }),
            "host": .string(doc.globals.host),
            "port": .number(Double(doc.globals.port)),
            "api_key": .string(doc.globals.apiKey),
            "allowed_hosts": .array(doc.globals.allowedHosts.map(JSONValue.string)),
            "allowed_origins": .array(doc.globals.allowedOrigins.map(JSONValue.string)),
            "web_ui": .bool(doc.globals.webUI),
        ]),
        "profiles": .array(doc.profiles.map { p -> JSONValue in
            .object([
                "id": .string(p.id),
                "name": .string(p.name),
                "model": .object([
                    "source": .string(p.model.source),
                    "id": p.model.id.map(JSONValue.string) ?? .null,
                    "dir": p.model.dir.map(JSONValue.string) ?? .null,
                ]),
                "options": .object(p.options),
                "meta": .object([
                    "created_at": p.meta.createdAt.map(JSONValue.string) ?? .null,
                    "last_used_at": p.meta.lastUsedAt.map(JSONValue.string) ?? .null,
                    "last_successful_launch": p.meta.lastSuccessfulLaunch.map(JSONValue.string) ?? .null,
                    "last_failure": p.meta.lastFailure.map { .object(["at": .string($0.at), "message": .string($0.message)]) } ?? .null,
                ]),
            ])
        }),
        "active_profile": doc.activeProfile.map(JSONValue.string) ?? .null,
        "first_run_shown": .bool(doc.firstRunShown),
    ]
    for (k, v) in doc.reserved where top[k] == nil {
        top[k] = v
    }
    return Data(prettyJSONString(.object(top)).utf8)
}

/// The documented defaults, encoded as data (D9): the app reads no `SPLASH_*`
/// environment variable anywhere — these ARE the 9 vars' documented values.
/// Regression anchor for S2a's byte-identical 1.3.0 argv: port 8123, key
/// `splash-standalone-1`, `--persistent-cache --max-cache-disk 100g
/// --idle-release 240m`, ANE on, the 5 auto model roots, the documented model.
public func defaultConfig(home: String, now: Date = Date()) -> ConfigDoc {
    let folders = [
        ModelFolder(id: "lmstudio", path: home + "/.lmstudio/models", source: "auto"),
        ModelFolder(id: "ollama", path: home + "/.ollama/models", source: "auto"),
        ModelFolder(id: "hfhub", path: home + "/.cache/huggingface/hub", source: "auto"),
        ModelFolder(id: "splash", path: home + "/Library/Application Support/Splash/models", source: "auto"),
        ModelFolder(id: "installroot", path: home + "/SplashUI/models", source: "auto"),
    ]
    let globals = GlobalCfg(
        engine: EngineCfg(mode: "auto", manualPath: nil, brew: true),
        modelFolders: folders, port: 8123, apiKey: "splash-standalone-1")
    // The app's historical per-profile flag set (the 9 vars' documented behavior).
    let options: [String: JSONValue] = [
        "persistent_cache": .bool(true),
        "max_cache_disk": .string("100g"),
        "idle_release": .string("240m"),
        "ane": .bool(true),
    ]
    let id = appProfileId(now: now)
    let profile = Profile(
        id: id, name: "Default",
        model: ProfileModel(source: "lmstudio", id: "incoai/Qwen3.8-27B-Splash", dir: nil),
        options: options,
        meta: ProfileMeta(createdAt: iso8601(now)))
    return ConfigDoc(globals: globals, profiles: [profile], activeProfile: id, reserved: [:])
}

/// Existing registry folders plus installed common libraries, without phantom rows.
/// Discovery is in-memory; persistence remains on the normal config save path.
public func existingModelFolders(_ folders: [ModelFolder], home: String,
                                 isDir: (String) -> Bool) -> [ModelFolder] {
    var result = folders.filter { isDir($0.path) }
    let common = [ModelFolder(id: "lmstudio", path: home + "/.lmstudio/models", source: "auto"),
                  ModelFolder(id: "ollama", path: home + "/.ollama/models", source: "auto"),
                  ModelFolder(id: "hfhub", path: home + "/.cache/huggingface/hub", source: "auto"),
                  ModelFolder(id: "splash", path: home + "/Library/Application Support/Splash/models", source: "auto"),
                  ModelFolder(id: "installroot", path: home + "/SplashUI/models", source: "auto")]
    for var folder in common where isDir(folder.path) && !result.contains(where: { $0.path == folder.path }) {
        while result.contains(where: { $0.id == folder.id }) { folder.id += "-auto" }
        result.append(folder)
    }
    return result
}

/// Folder ADD uses the existing validate bridge before changing the draft.
/// Existing paths that later disappear remain saveable, but new ones must exist.
public func modelFolderAdditionErrors(_ candidate: [ModelFolder], existing: [ModelFolder],
                                      isDir: (String) -> Bool) -> [String] {
    candidate.compactMap { folder in
        guard !existing.contains(where: { $0.path == folder.path }), !isDir(folder.path) else { return nil }
        return "model folder does not exist: " + folder.path
    }
}

/// App-generated profile id: `p-<unix-ms>-<rand4>` (not user-editable).
private func appProfileId(now: Date) -> String {
    let ms = Int(now.timeIntervalSince1970 * 1000)
    var g = SystemRandomNumberGenerator()
    let hex = "0123456789abcdef"
    var suffix = ""
    for _ in 0..<4 {
        suffix.append(hex[hex.index(hex.startIndex, offsetBy: Int.random(in: 0..<16, using: &g))])
    }
    return "p-\(ms)-\(suffix)"
}

/// ISO-8601 (UTC, whole seconds) — the timestamp form config.json uses for
/// `created_at` / `last_used_at` / … and the form `startupActivation` parses.
public func iso8601(_ date: Date) -> String {
    ISO8601DateFormatter().string(from: date)
}

/// The first-run seed (D10): the doc the app writes when `config.json` is ABSENT
/// at load (a corrupt file is S1a's last-good path, not this one).
///
/// Documented defaults (port / key / the 5 auto roots / the per-profile options —
/// `defaultConfig`) plus the runtime-dependent parts, detected (never user-set,
/// D16):
/// - a Homebrew keg is present -> engine **auto** (the D2 ladder; the detected
///   runtime becomes the default) and one "Default" profile (D11) preconfigured
///   with that runtime's default model: 1.3.1+ -> the MLX id `mlx-community/
///   Qwen3.8-27B-4bit` (hfid; the 1.3.0 package it cannot read is NOT the keg
///   default); 1.3.0-style, or an unreadable version -> the local 1.3.0 package
///   (the module flavor, as `resolveSplashPaths` does).
/// - no runtime found -> engine **manual** + empty path + model unset
///   (unrunnable until the user configures an engine).
/// `active_profile` = the "Default" profile's id; `created_at` stamped.
/// Pure: FS/detection go through injected closures (T1), `now` is injectable.
public func firstRunConfig(home: String,
                           brewKeg: () -> String?,
                           kitVersion: (String) -> String?,
                           isDir: (String) -> Bool,
                           now: Date = Date()) -> ConfigDoc {
    var d = defaultConfig(home: home, now: now)   // the documented defaults (D10)
    d.globals.modelFolders = existingModelFolders([], home: home, isDir: isDir)
    if let keg = brewKeg(), keg != "", isDir(keg + "/libexec") {
        // The keg's libexec IS the engine kit (same layout as the release kit).
        d.globals.engine = EngineCfg(mode: "auto", manualPath: nil, brew: true)
        let version = kitVersion(keg + "/libexec")
        if let v = version, versionGE(v, "1.3.1") {
            d.profiles[0].model = ProfileModel(source: "hfid", id: "mlx-community/Qwen3.8-27B-4bit", dir: nil)
        }
        // else: 1.3.0-style (or version unreadable) -> the local package, as seeded.
    } else {
        d.globals.engine = EngineCfg(mode: "manual", manualPath: nil, brew: true)
        d.profiles[0].model = ProfileModel(source: "none", id: nil, dir: nil)
    }
    return d
}

/// D12 startup activation: the profile the app should run on start.
/// 1. the most recent `meta.last_used_at` wins (nil or unparseable = unused);
/// 2. a tie on the most recent, or all-nil -> the persisted `active_profile`
///    id, if it still references an existing profile;
/// 3. still none -> the first profile in array order.
/// Pure; an empty profile list -> nil. The caller stamps `last_used_at` (D13).
public func startupActivation(_ profiles: [Profile], persistedActive: String?) -> String? {
    guard !profiles.isEmpty else { return nil }
    let fmt = ISO8601DateFormatter()
    var best: (date: Date, id: String)? = nil
    var tied = false
    for p in profiles {
        guard let s = p.meta.lastUsedAt, let date = fmt.date(from: s) else { continue }
        if let b = best {
            if date > b.date { best = (date, p.id); tied = false }
            else if date == b.date { tied = true }
        } else {
            best = (date, p.id)
        }
    }
    if let b = best, !tied { return b.id }
    if let a = persistedActive, profiles.contains(where: { $0.id == a }) { return a }
    return profiles[0].id
}


/// 1.7.1: one `--sampling-default` NAME=VALUE, checked with the engine's
/// request-field rules (server/request_fields.py sampling_refusal, the same
/// table a per-request value is held to): the 7 sampling field names, top_k an
/// integer >= -1, and each number inside its range (top_p and
/// repetition_penalty strictly positive, matching the float32 subnormal floor
/// the engine enforces). `false` means the engine would refuse the value at
/// start (or per request).
public func samplingDefaultOK(_ text: String) -> Bool {
    let parts = text.split(separator: "=", maxSplits: 1)
    guard parts.count == 2, !parts[0].isEmpty else { return false }
    let name = String(parts[0])
    let value = parts[1].trimmingCharacters(in: .whitespaces)
    if name == "top_k" {
        guard let n = Int(value) else { return false }
        return n >= -1
    }
    // (minInclusive, max) per field — server/request_fields.py SAMPLING_NUMBERS
    // (top_p/repetition_penalty are "a positive number" = above the float32
    // subnormal floor, i.e. strictly > 0).
    let range: (Bool, Double, Double)?
    switch name {
    case "temperature": range = (true, 0, 2)
    case "top_p": range = (false, 0, 1)
    case "presence_penalty": range = (true, -2, 2)
    case "frequency_penalty": range = (true, -2, 2)
    case "repetition_penalty": range = (false, 0, .greatestFiniteMagnitude)
    case "min_p": range = (true, 0, 1)
    default: return false
    }
    guard let d = Double(value), d.isFinite else { return false }
    let (loInclusive, lo, hi) = range!
    return (loInclusive ? d >= lo : d > lo) && d <= hi
}

/// Strict (blocking) + soft rules for a candidate document.
/// Blocking: empty profile name, out-of-range port, empty api key, duplicate names.
/// Warnings (never block — D4 spirit): dangling active_profile, manual mode
/// without a path. The planLaunch dry-run (launch-combo warnings) lands in S4.
public func validateConfig(_ doc: ConfigDoc) -> ConfigSaveResult {
    var errors = [String]()
    var warnings = [String]()
    if !(1...65535).contains(doc.globals.port) {
        errors.append("globals.port must be between 1 and 65535 (got \(doc.globals.port))")
    }
    if doc.globals.apiKey.isEmpty {
        errors.append("globals.api_key must not be empty")
    }
    var seen = Set<String>()
    var dups = [String]()
    let syntaxOptions = contractFor(nil, registry: launchRegistry).contract.options
    for p in doc.profiles {
        if p.name.isEmpty { errors.append("profile \(p.id) has an empty name") }
        if !seen.insert(p.name).inserted, !dups.contains(p.name) { dups.append(p.name) }
        for o in syntaxOptions where !o.builtFromModel && !o.secret && o.key != "port" {
            guard let value = p.options[o.key], value != .null else { continue }
            let text = value.string ?? value.number.map { String($0) } ?? ""
            var valid = true
            if o.kind == .bool { valid = value.bool != nil }
            else if o.kind == .append && o.key != "sampling_defaults" { valid = value.array?.allSatisfy { $0.string != nil } == true }
            else if o.key == "sampling_defaults" {
                // 1.7.1: each NAME=VALUE is checked with the engine's
                // request-field rules (request_fields.sampling_refusal): the
                // same names, integer top_k >= -1, and the same ranges — so a
                // value that would hard-error a `splash serve` start is caught
                // at save time. The error names the offending entries.
                let bad = (value.array ?? []).compactMap { ($0.string ?? "").isEmpty ? nil : $0.string }
                    .filter { !samplingDefaultOK($0) }
                valid = bad.isEmpty
                if !valid {
                    errors.append("profile \(p.id) option \(o.key): not a valid NAME=VALUE for \(o.flag): " + bad.joined(separator: ", "))
                    continue
                }
            }
            else if let choices = o.choices { valid = choices.contains(text) }
            else if ["max_memory", "max_cache_disk", "max_cache_disk_writes", "max_request_size"].contains(o.key) {
                valid = text.range(of: "^(auto|off|[0-9]+(?:\\.[0-9]+)?[kKmMgGtT]?[bB]?)$", options: .regularExpression) != nil
            } else if ["idle_release", "request_timeout", "shutdown_timeout"].contains(o.key) {
                // 1.7.4 --shutdown-timeout rides the duration shape; its 15s
                // ceiling is the engine's own start-time check (backstop).
                valid = text.range(of: "^(off|[0-9]+(?:\\.[0-9]+)?[smh]?)$", options: .regularExpression) != nil
            } else if ["max_context", "max_image_pixels", "queue_size", "thinking_token_budget"].contains(o.key) {
                valid = text == "auto" || text.range(of: "^[0-9]+$", options: .regularExpression) != nil
            } else if o.key == "cache_history_spacing" {
                // 1.7.5: a plain token count ("auto" is not a value the engine
                // takes; the engine's start-time parse is the backstop for the
                // 4K..ceiling range and the K/M suffix, as the other ceilings
                // are).
                valid = text.range(of: "^[0-9]+$", options: .regularExpression) != nil
            } else if o.key == "decode_share" { valid = Double(text).map { $0.isFinite && (0...1).contains($0) } ?? false }
            else { valid = value.string != nil }
            if !valid { errors.append("profile \(p.id) option \(o.key): invalid syntax for \(o.flag)") }
        }
    }
    if !dups.isEmpty {
        errors.append("duplicate profile name(s): " + dups.joined(separator: ", "))
    }
    if let a = doc.activeProfile, !doc.profiles.contains(where: { $0.id == a }) {
        warnings.append("active_profile references an unknown profile id — it will be ignored")
    }
    if doc.globals.engine.mode == "manual", (doc.globals.engine.manualPath ?? "").isEmpty {
        warnings.append("engine mode is manual but no engine path is set — the engine will not resolve")
    }
    return ConfigSaveResult(ok: errors.isEmpty, errors: errors, warnings: warnings)
}

/// Normalize: a dangling `active_profile` becomes null ("treated as null", §2.1);
/// the returned flag rides in `cfg.active_invalid`.
public func normalizeConfig(_ doc: ConfigDoc) -> (doc: ConfigDoc, activeInvalid: Bool) {
    var d = doc
    var invalid = false
    if let a = d.activeProfile, !d.profiles.contains(where: { $0.id == a }) {
        d.activeProfile = nil
        invalid = true
    }
    // The NETWORK fields are service-level globals (the 06 NETWORK panel): trim,
    // drop empty (a cleared row means absent; an emptied HOST means back to the
    // loopback default).
    var g = d.globals
    g.host = g.host.trimmingCharacters(in: .whitespaces)
    if g.host.isEmpty { g.host = "127.0.0.1" }
    g.allowedHosts = g.allowedHosts.map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
    g.allowedOrigins = g.allowedOrigins.map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
    d.globals = g
    // Network keys are GLOBAL, never per-profile options: strip any occurrence
    // in profile.options so the written file keeps the single source of truth.
    for i in d.profiles.indices {
        for k in ["host", "port", "api_key", "allowed_host", "allowed_origin", "no_webui"] {
            d.profiles[i].options[k] = nil
        }
    }
    return (d, invalid)
}

/// Tick-safe rendering of a secret: length + first/last 4 chars. The raw value
/// never appears in tick payloads, logs, or the panel (D6).
public func maskSecret(_ s: String) -> String {
    let n = s.count
    guard n >= 8 else { return "\(n) ch · •••" }
    return "\(n) ch · \(s.prefix(4))…\(s.suffix(4))"
}

/// UI definitions come from the SAME contract as argv; grouping is display-only.
public func profileOptionDefinitions(version: String?) -> [[String: Any]] {
    contractFor(version, registry: launchRegistry).contract.options.compactMap { o in
        guard !o.builtFromModel, !o.secret, o.key != "port" else { return nil }
        if o.key == "mmproj" && version.map({ versionGE($0, "1.5.0") }) != true { return nil }
        // D6: the service-level network options are GLOBAL (the 06 NETWORK
        // panel), never per-profile — they do not appear in a profile at all.
        if o.group == "network" { return nil }
        var group = o.group
        if group == "requests" { group = "api" }   // the API tab combines both groups
        if ["ane", "allow_idle_sleep", "recalibrate_ane"].contains(o.key) { group = "compute" }
        if o.key == "decode_share" { group = "memory" }
        if ["draft_model", "revision", "offline"].contains(o.key) { group = "model-axis" }
        // The image cap, the vision-tower switch, and the projector path get
        // their own VISION tab (the API tab was over-full).
        if ["max_image_pixels", "language_only", "mmproj"].contains(o.key) { group = "vision" }
        // The chat template and the reasoning-effort pair belong with the model.
        if ["chat_template_file", "reasoning_effort", "forced_reasoning_effort"].contains(o.key) { group = "model" }
        var definition: [String: Any] = ["key": o.key, "flag": o.flag, "kind": o.kind.rawValue, "group": group,
                "default": o.defValue ?? NSNull(), "choices": o.choices ?? [], "requires": o.requires]
        if o.key == "ple_file_cache" {
            definition["help"] = "MLX PLE only; GGUF is unchanged. Uses the macOS file cache outside --max-memory; default off."
        }
        return definition
    }
}

// MARK: - Tick payload (contract C4 `j.cfg`, S1a scope)

/// Build the tick's `j.cfg` sub-object from the store's state. In S1a it reflects
/// the config store (not yet the launch plan); the fields later stories own ride
/// along as nulls so the change-gate stays stable until they fill in:
/// engine.resolved/version/tried/valid/error (S3), mapping_fallback/mapping_used
/// (S2a), registry_report (S2b: null while the kit is inSync, a condensed
/// dict when it drifts), first_run (S1b), restart_required/reason (S3/S4),
/// picked (S5). The raw api_key never appears — only its mask (D6).
public func configTickPayload(
    doc: ConfigDoc,
    loadError: String?,
    versionTooNew: Bool,
    activeInvalid: Bool,
    firstRun: Bool,
    inFlight: Int,
    result: ConfigSaveResult?,
    registryReport: RegistryReport? = nil
) -> [String: Any] {
    let engine: [String: Any] = [
        "mode": doc.globals.engine.mode,
        "manual_path": doc.globals.engine.manualPath ?? NSNull(),
        "brew": doc.globals.engine.brew,
        "resolved": NSNull(), "version": NSNull(), "tried": NSNull(),
        "path": NSNull(),
        "valid": NSNull(), "error": NSNull(),
        // S7: the ENGINE panel's new fields (arch/os/verdict are filled by the
        // plan overlay in main; stable nulls keep the change gate quiet; the
        // ladder line renders `tried`).
        "arch": NSNull(), "os": NSNull(),
        "verdict": NSNull(), "verdict_reason": NSNull(),
    ]
    let folders: [Any] = doc.globals.modelFolders.map { f -> [String: Any] in
        ["id": f.id, "path": f.path, "source": f.source,
         "models": [Any](), "scanning": false, "error": NSNull()]
    }
    let profiles: [Any] = doc.profiles.map { p -> [String: Any] in
        ["id": p.id, "name": p.name,
         "model": ["source": p.model.source,
                   "id": p.model.id ?? NSNull(),
                   "dir": p.model.dir ?? NSNull(),
                   "size_bytes": NSNull()] as [String: Any],
         "options": p.options.mapValues { $0.any },
         "meta": ["created_at": p.meta.createdAt ?? NSNull(),
                  "last_used_at": p.meta.lastUsedAt ?? NSNull(),
                  "last_successful_launch": p.meta.lastSuccessfulLaunch ?? NSNull(),
                  "last_failure": p.meta.lastFailure.map { ["at": $0.at, "message": $0.message] } ?? NSNull()] as [String: Any],
         "eligibility": NSNull(), "eligibility_reason": NSNull(), "unrunnable_fix": NSNull(),
         "preview": NSNull()]
    }
    var out: [String: Any] = [
        "load_error": loadError ?? NSNull(),
        "version_too_new": versionTooNew,
        "engine": engine,
        "folders": folders,
        "host": doc.globals.host,
        "port": doc.globals.port,
        "api_key_masked": maskSecret(doc.globals.apiKey),
        "allowed_hosts": doc.globals.allowedHosts as [Any],
        "allowed_origins": doc.globals.allowedOrigins as [Any],
        "web_ui": doc.globals.webUI,
        "profiles": profiles,
        "active_profile": doc.activeProfile ?? NSNull(),
        "active_invalid": activeInvalid,
        "mapping_fallback": NSNull(),
        "mapping_used": NSNull(),
        "registry_report": registryTickValue(registryReport),
        "first_run": firstRun,
        "restart_required": NSNull(),
        "restart_reason": NSNull(),
        "in_flight": inFlight,
        "result": result.map { ["ok": $0.ok, "errors": $0.errors as Any, "warnings": $0.warnings as Any] } ?? NSNull(),
        "picked": NSNull(),
    ]
    if !doc.reserved.isEmpty {
        // Reserved top-level keys ride along so the JS draft can carry them
        // through config.save (the file never loses forward data in a round-trip).
        out["reserved"] = doc.reserved.mapValues { $0.any }
    }
    return out
}

/// The tick's `registry_report` value (S2b): NSNull when there is no report or
/// the kit is inSync (known-good kits stay quiet — no churn on the change
/// gate); otherwise the condensed dict, with EMPTY classifications omitted,
/// so a given report always renders identically (the gate is stable).
private func registryTickValue(_ report: RegistryReport?) -> Any {
    guard let r = report, !r.inSync else { return NSNull() }
    var d: [String: Any] = ["version": r.version ?? NSNull()]
    if !r.missingInContract.isEmpty { d["missing_in_contract"] = r.missingInContract as Any }
    if !r.missingInKit.isEmpty { d["missing_in_kit"] = r.missingInKit as Any }
    if !r.envSecretMismatches.isEmpty { d["env_secret_mismatches"] = r.envSecretMismatches as Any }
    if !r.unrecognized.isEmpty { d["unrecognized"] = r.unrecognized as Any }
    return d
}
// MARK: - Real-FS runtime detection (moved from main.swift)

/// A path is a directory. Follows symlinks: a kit or model dir reached through
/// a symlink (the splash-m1 `current -> 1.7.1-m1` layout, or install.sh's
/// LM-Studio link) is a directory. `attributesOfItem` alone reports the link
/// itself (`.typeSymbolicLink`) and refused such paths.
public func isDir(_ path: String) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
}

/// A path's total on-disk size in bytes: a file's own size; a directory's
/// contents summed (symlinks counted by their link size, never walked — a
/// cycle or a giant outside tree can't inflate a model's readout). nil when the
/// path does not exist.
public func dirSize(_ path: String) -> Int64? {
    let fm = FileManager.default
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: path, isDirectory: &isDir) else { return nil }
    if !isDir.boolValue {
        return (try? fm.attributesOfItem(atPath: path))?[.size] as? Int64
    }
    guard let en = fm.enumerator(atPath: path) else { return 0 }
    var total: Int64 = 0
    for case let rel as String in en {
        let attrs = (try? fm.attributesOfItem(atPath: path + "/" + rel)) ?? [:]
        if attrs[.type] as? FileAttributeType != .typeSymbolicLink,
           let size = attrs[.size] as? Int64 {
            total += size
        }
    }
    return total
}

/// Highest installed Homebrew splash keg across Apple-silicon and Intel prefixes.
/// Numeric ordering handles 1.3.10 after 1.3.9 and Homebrew revision suffixes.
/// Invalid/incomplete kegs are skipped before selecting the highest version.
public func findBrewKeg(prefixes: [String] = ["/opt/homebrew", "/usr/local"],
                        listDir: (String) -> [String]? = { try? FileManager.default.contentsOfDirectory(atPath: $0) },
                        isExecutable: (String) -> Bool = { access($0, X_OK) == 0 }) -> String? {
    var newest: (version: String, path: String)?
    for prefix in prefixes {
        let cellar = prefix + "/Cellar/splash"
        for version in listDir(cellar) ?? [] where version.first?.isNumber == true {
            let keg = cellar + "/" + version
            guard isExecutable(keg + "/libexec/engine/splash"),
                  isExecutable(keg + "/libexec/python/bin/python") ||
                    isExecutable(keg + "/libexec/python/bin/python3") else { continue }
            if newest == nil || newest!.version.compare(version, options: .numeric) == .orderedAscending {
                newest = (version, keg)
            }
        }
    }
    return newest?.path
}

/// A kit's on-disk engine version, from its release.json — the flavor
/// discriminator the launch contract is keyed to. nil when absent (the test
/// harness injects its own).
public func kitVersion(_ kit: String) -> String? {
    guard let data = FileManager.default.contents(atPath: kit + "/release.json") else { return nil }
    guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    return obj["version"] as? String
}

// MARK: - ConfigStore: the single owner of config.json (D1, R8)

/// Owns `~/Library/Application Support/SplashUI/config.json`:
/// - loads at app start, BEFORE the first engine launch (D1 — load must not
///   block launch; the file is small and read synchronously once);
/// - first run (file absent, not corrupt): seeds `firstRunConfig` synchronously
///   and writes it 0600 exactly once, before the first launch/adopt (D10, R10);
/// - startup activation: after load/seed, picks the D12 profile, stamps
///   `last_used_at` (D13), and persists a changed choice (D15);
/// - keeps the in-memory doc as the single source of truth (D9);
/// - is the ONLY code path that writes the file (R8 single-writer; the API key
///   makes this a 0600 file in a 0700 dir);
/// - writes atomically: tmp in the same dir -> fsync -> chmod 0600 -> rename(2).
///
/// All FS/detection access goes through injected closures (T1), so the whole
/// load/seed/save/corrupt/last-good/version-too-new state machine is
/// unit-testable without AppKit.
/// Main-thread only (the app reads it from the bridge handler and the 1 s tick).
public final class ConfigStore {
    public static let dirName = "SplashUI"
    public static let fileName = "config.json"

    public let home: String
    public let path: String
    public let dir: String

    /// The in-memory doc — the single source of truth for the running app.
    public var doc: ConfigDoc
    /// Human-readable reason the file could not be loaded (a corrupt file). nil when healthy.
    public var loadError: String?
    /// The file on disk is a newer schema version: the store is read-only.
    public var versionTooNew = false
    /// The file's schema version as read at load (nil when the file was unreadable).
    public private(set) var fileVersion: Int?
    /// The persisted `active_profile` referenced an unknown profile id.
    public var activeInvalid = false
    /// The first-run seed ran this launch (S1b sets it; the tick consumes it one-shot).
    public var firstRun = false
    /// The last save/validate result, stamped for one tick of `cfg.result` (then nulled).
    public var saveResult: ConfigSaveResult?

    private var lastGood: ConfigDoc?
    private var loggedDropped = Set<String>()

    private let read: (String) -> Data?
    private let write: (Data, String) -> Bool
    private let ensureDir: (String, Int) -> Bool
    /// First-run runtime detection (D10): the Homebrew keg prefix or nil, the
    /// kit version from release.json, directory existence — injected so the seed
    /// is testable (T1); the real-FS implementations are the defaults. (Names
    /// differ from the free functions so those stay reachable unqualified.)
    private let detectKeg: () -> String?
    private let detectKitVersion: (String) -> String?
    private let detectIsDir: (String) -> Bool

    public init(home: String,
                path: String? = nil,
                read: @escaping (String) -> Data? = ConfigStore.defaultRead,
                write: @escaping (Data, String) -> Bool = ConfigStore.defaultWrite,
                ensureDir: @escaping (String, Int) -> Bool = ConfigStore.defaultEnsureDir,
                brewKeg: @escaping () -> String? = ConfigStore.defaultBrewKeg,
                kitVersion: @escaping (String) -> String? = ConfigStore.defaultKitVersion,
                isDir: @escaping (String) -> Bool = ConfigStore.defaultIsDir) {
        self.home = home
        self.path = path ?? home + "/Library/Application Support/SplashUI/" + ConfigStore.fileName
        self.dir = (self.path as NSString).deletingLastPathComponent
        self.read = read
        self.write = write
        self.ensureDir = ensureDir
        self.detectKeg = brewKeg
        self.detectKitVersion = kitVersion
        self.detectIsDir = isDir
        self.doc = defaultConfig(home: home)
        self.load()
    }

    // MARK: Load

    /// (Re)load the file. Absent file -> first-run seed (D10): `firstRunConfig`
    /// (documented defaults + detected runtime) is written 0600 atomically,
    /// exactly once this launch (R10 — this load is synchronous in
    /// applicationDidFinishLaunching, ahead of the first server.launch/adopt and
    /// of any config command), and `firstRun` = true; it is derived from "file
    /// absent at load" (T12), so a deleted file re-arms the next launch (intended).
    /// Corrupt file -> last-good (or the defaults) + `loadError`; the file is left
    /// untouched (a next valid save repairs it). Newer version -> read-only doc.
    public func load() {
        _ = ensureDir(dir, 0o700)
        guard let data = read(path) else {
            doc = firstRunConfig(home: home, brewKeg: detectKeg, kitVersion: detectKitVersion, isDir: detectIsDir)
            firstRun = true
            let ok = commit(doc)
            loadError = ok ? nil : "could not write config.json (first-run seed): \(path)"
            versionTooNew = false
            fileVersion = ok ? configSchemaVersion : nil
            return
        }
        firstRun = false
        let (parsed, error, dropped) = parseConfig(data)
        for k in dropped where !loggedDropped.contains(k) {
            loggedDropped.insert(k)
            NSLog("SplashUI config: dropping unknown key '\(k)' from config.json")
        }
        switch error {
        case .versionTooNew(let f, _):
            // Forward data: show what parses (lenient), keep the file sacred.
            let (normalized, invalid) = normalizeConfig(parsed ?? defaultConfig(home: home))
            doc = normalized
            activeInvalid = invalid
            loadError = nil
            versionTooNew = true
            fileVersion = f
        case .invalidFormat(let message):
            doc = lastGood ?? defaultConfig(home: home)
            activeInvalid = false
            loadError = message
            versionTooNew = false
            fileVersion = nil
        case nil:
            guard let d = parsed else {
                doc = defaultConfig(home: home)
                return
            }
            let (normalized, invalid) = normalizeConfig(d)
            doc = normalized
            activeInvalid = invalid
            loadError = nil
            versionTooNew = false
            fileVersion = configSchemaVersion
            lastGood = normalized
        }
    }

    // MARK: Save (the single write path)

    /// The shared write core: normalize + ensureDir + the atomic 0600 write
    /// (tmp -> fsync -> chmod -> rename) + the in-memory state update. `save()`
    /// runs strict validation first and stamps a result; the startup activation
    /// (D12) reuses it WITHOUT a result stamp — it is not a user action
    /// (`cfg.result` replies to config.save/config.validate only).
    @discardableResult
    private func commit(_ candidate: ConfigDoc) -> Bool {
        let (normalized, invalid) = normalizeConfig(candidate)
        _ = ensureDir(dir, 0o700)
        guard write(configData(normalized), path) else { return false }
        doc = normalized
        activeInvalid = invalid
        loadError = nil
        versionTooNew = false
        lastGood = normalized
        return true
    }

    /// Validate a candidate doc and write it atomically (tmp -> fsync -> 0600 ->
    /// rename). The ONLY path that writes the file on user action (R8). A
    /// version-too-new store refuses (never destroy forward data). Returns the
    /// result stamp, which also rides one tick of `cfg.result` (consumed via
    /// `consumeSaveResult`).
    @discardableResult
    public func save(candidate: ConfigDoc) -> ConfigSaveResult {
        if versionTooNew {
            let v = fileVersion.map(String.init) ?? "?"
            let r = ConfigSaveResult(ok: false,
                errors: ["config file is schema version \(v) — newer than this app's v\(configSchemaVersion) — read-only, refusing to write"],
                warnings: [])
            saveResult = r
            return r
        }
        let v = validateConfig(candidate)
        guard v.ok else {
            saveResult = v
            return v
        }
        guard commit(candidate) else {
            let r = ConfigSaveResult(ok: false, errors: ["cannot write config file: \(path)"], warnings: v.warnings)
            saveResult = r
            return r
        }
        saveResult = ConfigSaveResult(ok: true, errors: [], warnings: v.warnings)
        return saveResult!
    }

    // MARK: Startup activation (D12 — after load/seed, before the first launch)

    /// D12: pick the profile the app runs on — most-recent `last_used_at` -> the
    /// persisted `active_profile` -> the first profile — stamp it (D13), and
    /// persist the choice with one explicit save when it changed the active
    /// profile, before the first planLaunch/launch. On a fresh seed the pick is
    /// the seeded "Default" itself, already on disk via the seed write (R10: one
    /// write); a pick matching the persisted active profile stamps in memory
    /// only and flushes with the next explicit save (D15: no background writes).
    /// A corrupt file stays untouched (S1a) and a forward file (version-too-new)
    /// stays sacred: the pick applies in memory.
    public func activateStartup(now: Date = Date()) {
        guard let pick = startupActivation(doc.profiles, persistedActive: doc.activeProfile) else { return }
        if let i = doc.profiles.firstIndex(where: { $0.id == pick }) {
            doc.profiles[i].meta.lastUsedAt = iso8601(now)   // D13: activation stamps last_used_at
        }
        guard pick != doc.activeProfile else { return }   // choice unchanged: already persisted (or a fresh seed)
        doc.activeProfile = pick
        guard validateConfig(doc).ok, loadError == nil, !versionTooNew else { return }
        _ = commit(doc)   // the single explicit save of the D12 choice (no result stamp)
    }

    /// Save the current in-memory doc (metadata flush, D15).
    @discardableResult
    public func saveCurrent() -> ConfigSaveResult {
        save(candidate: doc)
    }

    /// `config.save` bridge entry: parse the raw candidate doc (strict), validate, write.
    @discardableResult
    public func saveCandidate(_ data: Data) -> ConfigSaveResult {
        let (parsed, error, _) = parseConfig(data)
        if let error = error {
            let r = ConfigSaveResult(ok: false, errors: [Self.message(for: error)], warnings: [])
            saveResult = r
            return r
        }
        guard let d = parsed else {
            let r = ConfigSaveResult(ok: false, errors: ["invalid config document"], warnings: [])
            saveResult = r
            return r
        }
        return save(candidate: d)
    }

    /// D14: full draft + activation metadata are one validated atomic commit.
    /// No engine operation belongs here; D13 remains a plan-signature comparison.
    @discardableResult
    public func activateCandidate(_ data: Data, profileId: String, now: Date = Date()) -> ConfigSaveResult {
        let parsed = parseConfig(data)
        guard parsed.error == nil, var candidate = parsed.doc,
              let index = candidate.profiles.firstIndex(where: { $0.id == profileId }) else {
            let r = ConfigSaveResult(ok: false, errors: ["invalid activation document or unknown profile"], warnings: [])
            saveResult = r
            return r
        }
        candidate.activeProfile = profileId
        candidate.profiles[index].meta.lastUsedAt = iso8601(now)
        return save(candidate: candidate)
    }

    /// `config.validate` bridge entry: the same rules, no write (JS debounces 400 ms).
    @discardableResult
    public func validateCandidate(_ data: Data) -> ConfigSaveResult {
        let (parsed, error, _) = parseConfig(data)
        if let error = error {
            return ConfigSaveResult(ok: false, errors: [Self.message(for: error)], warnings: [])
        }
        guard let d = parsed else {
            return ConfigSaveResult(ok: false, errors: ["invalid config document"], warnings: [])
        }
        return validateConfig(normalizeConfig(d).doc)
    }

    private static func message(for error: ConfigLoadError) -> String {
        switch error {
        case .invalidFormat(let m): return m
        case .versionTooNew(let f, let a):
            return "config is schema version \(f), newer than this app's v\(a) — read-only, refusing to write"
        }
    }

    /// Consume the one-shot result stamp (the tick picks it up; it is then nulled).
    public func consumeSaveResult() -> ConfigSaveResult? {
        defer { saveResult = nil }
        return saveResult
    }

    // MARK: Real-FS defaults (injectable in tests)

    public static func defaultRead(_ path: String) -> Data? {
        FileManager.default.contents(atPath: path)
    }

    /// The real runtime detection (the free functions above, which main.swift's
    /// `resolve()` uses as well): the Homebrew keg prefix or nil, the kit
    /// version from release.json, directory existence.
    public static func defaultBrewKeg() -> String? { findBrewKeg() }
    public static func defaultKitVersion(_ kit: String) -> String? { kitVersion(kit) }
    public static func defaultIsDir(_ path: String) -> Bool { isDir(path) }

    public static func defaultEnsureDir(_ path: String, _ mode: Int) -> Bool {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDir) {
            guard isDir.boolValue else { return false }
        } else {
            do { try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true) }
            catch { return false }
        }
        // The dir holds the API key: 0700 even when it pre-existed with a wider mode.
        try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
        return true
    }

    /// Atomic write: create the tmp file in the SAME directory, write, fsync, chmod
    /// 0600 (before the rename, so the target is never world-readable), then
    /// rename(2) over the target. A crash at any point leaves either the old file
    /// or the complete new one — never a partial 0600 file.
    public static func defaultWrite(_ data: Data, _ path: String) -> Bool {
        let tmp = path + ".tmp"
        FileManager.default.createFile(atPath: tmp, contents: data)
        guard let fh = FileHandle(forWritingAtPath: tmp) else {
            try? FileManager.default.removeItem(atPath: tmp)
            return false
        }
        do { try fh.synchronize() } catch {   // fsync: the bytes hit the disk before the rename
            fh.closeFile()
            try? FileManager.default.removeItem(atPath: tmp)
            return false
        }
        fh.closeFile()
        guard chmod(tmp, 0o600) == 0 else {
            try? FileManager.default.removeItem(atPath: tmp)
            return false
        }
        guard rename(tmp, path) == 0 else {   // rename(2): atomic within the same directory
            try? FileManager.default.removeItem(atPath: tmp)
            return false
        }
        return true
    }
}

// MARK: Coding-agent integration (Model Provider buttons, Web UI OPEN)

/// The external coding agent a provider snippet targets.
public enum ProviderTarget: String {
    case openCode = "opencode"
    case pi
}

/// The host a local client dials. A 0.0.0.0 or :: bind listens on every
/// interface, so loopback is the address this machine can always reach.
public func loopbackHost(_ host: String) -> String {
    host == "0.0.0.0" || host == "::" ? "127.0.0.1" : host
}

/// The id a coding agent must send: the profile's served_model_name override
/// when it is set and non-blank, else the model id. nil when the profile has
/// no model (such a profile cannot serve).
public func servedModelName(for profile: Profile) -> String? {
    var override: String? = nil
    switch profile.options["served_model_name"] {
    case .string(let s)?: override = s
    case .array(let items)?:
        if case .string(let s)? = items.first { override = s }
    default: break
    }
    if let o = override?.trimmingCharacters(in: .whitespaces), !o.isEmpty { return o }
    return profile.model.id
}

/// Config block for OpenCode (@ai-sdk/openai-compatible) or Pi (models.json).
public func providerSnippet(target: ProviderTarget, profileName: String, servedName: String,
                            host: String, port: Int, apiKey: String) -> String {
    let base = "http://\(loopbackHost(host)):\(port)/v1"
    let obj: [String: Any]
    switch target {
    case .openCode:
        obj = [
            "$schema": "https://opencode.ai/config.json",
            "provider": ["splash": [
                "npm": "@ai-sdk/openai-compatible",
                "name": profileName,
                "options": ["baseURL": base, "apiKey": apiKey],
                "models": [servedName: ["name": profileName]],
            ] as [String: Any]],
        ]
    case .pi:
        obj = [
            "providers": ["splash": [
                "baseUrl": base,
                "api": "openai-completions",
                "apiKey": apiKey,
                "models": [["id": servedName]],
            ] as [String: Any]],
        ]
    }
    let data = (try? JSONSerialization.data(withJSONObject: obj,
        options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
    return String(decoding: data, as: UTF8.self)
}

/// The effective offline value. Unset means offline only for a model from a local
/// folder; a Hugging Face id downloads (one-time) unless the profile sets offline.
/// The launch planner and the panel's shown value both call this, so they agree.
public func offlineEffective(_ profile: Profile, folders: [ModelFolder]) -> Bool {
    let source = folders.first(where: { $0.id == profile.model.source && $0.source != "auto" })?.source ?? profile.model.source
    return profile.options["offline"]?.bool ?? !["hfid", "hfhub", "hf", "none"].contains(source)
}
