import assert from 'node:assert/strict';
import { spawn, execFileSync } from 'node:child_process';
import { once } from 'node:events';
import { createHash } from 'node:crypto';
import { chmodSync, closeSync, existsSync, mkdtempSync, openSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const root = resolve(here, '../..');
const args = process.argv.slice(2);
const roundTrips = args.includes('--round-trips');
const freshLaunch = args.includes('--fresh-launch');
assert.ok(args.every(arg => arg === '--round-trips' || arg === '--fresh-launch') && !(roundTrips && freshLaunch),
  'usage: live_smoke.sh [--round-trips | --fresh-launch]');
assert.equal(process.platform, 'darwin', 'live smoke requires macOS and a graphical login');
const configPath = process.env.SPLASHUI_CONFIG || join(homedir(), 'Library/Application Support/SplashUI/config.json');
assert.equal(process.env.SPLASHUI_CONFIG, undefined, 'the app uses its standard config path; overrides are not supported');
const binary = join(root, 'build/SplashUI.app/Contents/MacOS/splash-launcher');
assert.ok(existsSync(binary), 'run ./build.sh first');
const original = readFileSync(configPath), mode = statSync(configPath).mode & 0o777;
const doc = JSON.parse(original), hash = data => createHash('sha256').update(data).digest('hex');
const originalHash = hash(original), port = doc.globals.port;
const activeProfile = doc.profiles.find(profile => profile.id === doc.active_profile);
if (roundTrips) {
  assert.equal(port, 8123, 'round-trip fixture must begin at port 8123');
}
function pids(name) {
  try { return execFileSync('pgrep', ['-x', name], { encoding: 'utf8' }).trim().split(/\s+/).filter(Boolean); }
  catch (error) { if (error.status === 1) return []; throw error; }
}
assert.deepEqual(pids('splash-launcher'), [], 'quit existing SplashUI app first (never stop the engine)');
function listeners() {
  try { return [...new Set(execFileSync('lsof', ['-nP', '-t', `-iTCP:${port}`, '-sTCP:LISTEN'], { encoding: 'utf8' }).trim().split(/\s+/))]; }
  catch (error) { if (error.status === 1) return []; throw error; }
}
const enginePIDs = listeners();
if (freshLaunch) {
  assert.deepEqual(enginePIDs, [], 'fresh launch needs the engine stopped first; this harness never stops an engine it did not start');
} else {
  assert.equal(enginePIDs.length, 1, 'exactly one engine must already be listening');
}
let enginePID = freshLaunch ? null : Number(enginePIDs[0]);
// Fresh mode: the 1.8.0 keg is the selected kit (the upgrade gate). Ownership is recorded only
// for processes proven to be children of this app and running from that keg.
let kegLibexec = null;
const ownedPids = new Set();
if (freshLaunch) {
  assert.ok(activeProfile, 'config must name an existing active profile');
  kegLibexec = join(execFileSync('brew', ['--prefix'], { encoding: 'utf8' }).trim(), 'Cellar/splash/1.8.0/libexec');
  assert.equal(JSON.parse(readFileSync(join(kegLibexec, 'release.json'), 'utf8')).version, '1.8.0',
    'the 1.8.0 keg must be installed before a fresh launch');
}
const directory = mkdtempSync('/tmp/splashui-live-');
chmodSync(directory, 0o700);
const output = join(directory, 'result.json'), evidence = join(directory, 'evidence.png');
writeFileSync(join(directory, 'config.before.json'), original, { mode: 0o600 });
const folderPaths = new Set([...doc.globals.model_folders.map(f => f.path),
  join(homedir(), '.lmstudio/models'), join(homedir(), '.ollama/models'),
  join(homedir(), '.cache/huggingface/hub'), join(homedir(), 'Library/Application Support/Splash/models'),
  join(homedir(), 'SplashUI/models')].filter(path => existsSync(path) && statSync(path).isDirectory()));
const freshTimeoutMS = Number(process.env.SPLASHUI_FRESH_TIMEOUT_S || 540) * 1000; // within the 10-min live-smoke goal
const expected = { port, enginePID, roundTrips, freshLaunch, freshTimeoutMS, engineVersion: '1.8.0',
  profileId: doc.active_profile, modelId: activeProfile?.model.id ?? null, manualPath: doc.globals.engine.manual_path || '',
  folderCount: folderPaths.size };
const hookPath = join(directory, 'assertions.js');
writeFileSync(hookPath, readFileSync(join(here, 'live_assertions.js'), 'utf8')
  .replace('/* EXPECTED */', JSON.stringify(expected)), { mode: 0o600 });
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
function argv(pid) { return execFileSync('ps', ['-o', 'command=', '-p', String(pid)], { encoding: 'utf8' }).trim(); }
function ppid(pid) { return Number(execFileSync('ps', ['-o', 'ppid=', '-p', String(pid)], { encoding: 'utf8' }).trim()); }
function processAlive(pid) { try { process.kill(pid, 0); return true; } catch { return false; } }
function childrenOf(pid) {
  try { return execFileSync('pgrep', ['-P', String(pid)], { encoding: 'utf8' }).trim().split(/\s+/).filter(Boolean).map(Number); }
  catch (error) { if (error.status === 1) return []; throw error; }
}
// A process counts as this run's engine only while alive and running from the 1.8.0 keg.
function ownedByRun(pid) { return processAlive(pid) && argv(pid).includes(kegLibexec); }
async function engineHealth() {
  process.kill(enginePID, 0);
  const url = `http://127.0.0.1:${port}/v1/models`;
  const authenticated = await fetch(url, { headers: { 'x-api-key': doc.globals.api_key }, signal: AbortSignal.timeout(2000) });
  await authenticated.arrayBuffer();
  const anonymous = await fetch(url, { signal: AbortSignal.timeout(2000) });
  await anonymous.arrayBuffer();
  assert.equal(authenticated.status, 200, 'engine must keep serving with key');
  assert.equal(anonymous.status, 401, 'engine must reject missing key');
  return { pid: enginePID, with_key: authenticated.status, without_key: anonymous.status };
}
async function readyNow() {
  try {
    // Public readiness endpoint (no key): 200 and {"status":"ready"} once serving; 503 until then.
    const response = await fetch(`http://127.0.0.1:${port}/ready`, { signal: AbortSignal.timeout(2000) });
    return response.status === 200 && (await response.json()).status === 'ready';
  } catch { return false; }
}
let app, cleaned = false, interrupted = false;
async function waitUntil(predicate, label, timeoutMS) {
  const deadline = Date.now() + timeoutMS;
  for (;;) {
    const value = await predicate();
    if (value) return value;
    assert.equal(app.exitCode, null, `app exited before ${label}; app log: ${join(directory, 'app.log')}`);
    assert.ok(Date.now() < deadline, `timed out waiting for ${label}; app log: ${join(directory, 'app.log')}`);
    await sleep(250);
  }
}
function restore() {
  writeFileSync(configPath, original, { mode }); chmodSync(configPath, mode);
}
// Stops only processes this run owns: the recorded engine plus its descendants on the 1.8.0 keg.
async function stopOwned() {
  const targets = new Set(ownedPids);
  for (const pid of ownedPids) for (const child of childrenOf(pid)) if (ownedByRun(child)) targets.add(child);
  ownedPids.clear();
  for (const pid of targets) if (ownedByRun(pid)) process.kill(pid, 'SIGTERM');
  const until = Date.now() + 20000;
  while ([...targets].some(processAlive) && Date.now() < until) await sleep(200);
  for (const pid of targets) if (processAlive(pid) && argv(pid).includes(kegLibexec)) process.kill(pid, 'SIGKILL');
}
async function cleanup() {
  if (cleaned) return;
  cleaned = true;
  // While the app is alive, adopt its own keg children even if startup failed before a listener appeared.
  if (freshLaunch && app && app.exitCode === null && app.signalCode === null) {
    for (const child of childrenOf(app.pid)) if (ownedByRun(child)) ownedPids.add(child);
  }
  // Terminate only the app PID launched here; never send the bridge's Stop command.
  if (app && app.exitCode === null && app.signalCode === null) {
    const exited = once(app, 'exit'); app.kill('SIGTERM');
    await Promise.race([exited, sleep(2500)]);
    if (app.exitCode === null && app.signalCode === null) { app.kill('SIGKILL'); await exited; }
  }
  restore();
  if (freshLaunch) await stopOwned();
}
for (const signal of ['SIGINT', 'SIGTERM', 'SIGHUP']) process.on(signal, () => {
  interrupted = true;
  cleanup().then(() => process.exit(130));
});
process.on('exit', () => { if (app) { try { app.kill('SIGTERM'); } catch {} } restore(); });
try {
  const initialHealth = freshLaunch ? null : await engineHealth();
  const log = openSync(join(directory, 'app.log'), 'w', 0o600);
  try {
    app = spawn(binary, [], { env: { ...process.env, SPLASHUI_SMOKE: '1', SPLASHUI_SMOKE_CHANNEL: '01',
      SPLASHUI_SMOKE_JS: hookPath, SPLASHUI_SMOKE_OUT: output }, stdio: ['ignore', log, log] });
  } finally { closeSync(log); }
  let freshReady = null, servedName = null;
  if (freshLaunch) {
    const found = await waitUntil(() => { const pids = listeners(); return pids.length ? pids : null; },
      'the app to start an engine on the port', freshTimeoutMS);
    assert.equal(found.length, 1, 'exactly one engine must own the port');
    const listener = Number(found[0]);
    // Ownership first: the listener must be this app's child, on the 1.8.0 keg, before cleanup may kill it.
    assert.equal(ppid(listener), app.pid, 'the engine must be a child of the app this harness launched');
    assert.ok(argv(listener).includes(kegLibexec), 'the engine must run from the 1.8.0 keg');
    ownedPids.add(listener);
    enginePID = listener;
    const command = argv(listener);
    // Model identity: the exact profile model ID with its variant, as the engine's --model value
    // (both "--model ID" and "--model=ID" forms). The engine resolves its own paths, so none are compared.
    const modelID = activeProfile.model.id.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    assert.ok(new RegExp(`(^|\\s)--model(=|\\s)${modelID}(\\s|$)`).test(command),
      `the engine must serve the exact active profile model ID ${activeProfile.model.id}`);
    if (['hfid', 'hfhub', 'hf'].includes(activeProfile.model.source)) assert.ok(!command.includes('--model-dir'),
      'a Hugging Face cache route must not pass --model-dir');
    // The launcher consumes --offline before re-exec, so the final engine process must not carry it.
    // The offline contract is asserted on the tick's preview (live_assertions.js). Env is never dumped: it holds the key.
    assert.ok(!/(^|\s)--offline(\s|$)/.test(command), 'the final engine process must not carry --offline');
    // ANE contract (ui_logic.swift buildArgv): on by default; --disable-ane only when the profile sets ane=false.
    assert.equal(command.includes('--disable-ane'), activeProfile.options?.ane === false,
      'ANE must stay enabled unless the active profile disables it');
    // Served name: the profile option, else the engine's own --served-model-name, else the model id.
    servedName = [].concat(activeProfile.options?.served_model_name ?? [])[0]
      ?? (command.match(/--served-model-name=(\S+)/) || [])[1] ?? activeProfile.model.id;
    await waitUntil(readyNow, 'engine /ready', freshTimeoutMS);
    freshReady = await engineHealth();
    const models = await fetch(`http://127.0.0.1:${port}/v1/models`, { headers: { 'x-api-key': doc.globals.api_key },
      signal: AbortSignal.timeout(2000) });
    const served = ((await models.json()).data || []).map(model => model.id);
    assert.ok(served.includes(servedName), `served model ${servedName} must be listed: ${JSON.stringify(served)}`);
  }
  const deadline = Date.now() + (freshLaunch ? freshTimeoutMS + 120000 : 45000);
  let changedPortAt = null, maxAlternatePortMS = 0, nextHealthAt = 0, samples = 0;
  while (!existsSync(output)) {
    assert.ok(!interrupted, 'interrupted');
    assert.equal(app.exitCode, null, 'app exited before producing assertions');
    assert.ok(Date.now() < deadline, `timed out; app log: ${join(directory, 'app.log')}`);
    const savedPort = JSON.parse(readFileSync(configPath, 'utf8')).globals.port;
    if (savedPort === 8199) changedPortAt ??= Date.now();
    if (changedPortAt !== null) {
      maxAlternatePortMS = Math.max(maxAlternatePortMS, Date.now() - changedPortAt);
      assert.ok(maxAlternatePortMS < 4500, '8199 window exceeded 4.5s watchdog');
      if (savedPort !== 8199) changedPortAt = null;
    }
    if (Date.now() >= nextHealthAt) { await engineHealth(); samples++; nextHealthAt = Date.now() + 400; }
    await sleep(50);
  }
  const result = JSON.parse(readFileSync(output, 'utf8'));
  for (const item of result.checks || []) console.log(JSON.stringify(item));
  for (const step of result.steps || []) console.log(JSON.stringify({ step }));
  assert.equal(result.suite, 'panel-live', `unexpected hook result: ${JSON.stringify(result)}`);
  assert.equal(result.failed, 0, 'live DOM assertions failed');
  assert.ok(result.assertions >= (freshLaunch ? 4 : roundTrips ? 22 : 19), 'hook must execute every requested assertion');
  execFileSync('screencapture', ['-x', evidence]); // Evidence only; never parsed or compared.
  // Fresh mode: the app must not rewrite config, and must keep its permissions. Checked before restore.
  if (freshLaunch) {
    assert.equal(hash(readFileSync(configPath)), originalHash, 'the app must not rewrite config during a fresh launch');
    assert.equal(statSync(configPath).mode & 0o777, mode, 'config permissions must be preserved by the app');
  }
  const freshPID = enginePID;
  await cleanup();
  assert.equal(hash(readFileSync(configPath)), originalHash, 'config must be restored byte-identical');
  assert.equal(statSync(configPath).mode & 0o777, mode, 'config permissions must be restored');
  assert.deepEqual(listeners(), freshLaunch ? [] : enginePIDs,
    freshLaunch ? 'the engine this run started must be stopped' : 'original engine PID must still own the port');
  assert.deepEqual(pids('splash-launcher'), [], 'no stray app processes');
  const finalHealth = freshLaunch ? null : await engineHealth();
  const summary = { suite: result.suite, mode: freshLaunch ? 'fresh-launch' : roundTrips ? 'round-trips' : 'adoption',
    assertions: result.assertions, failed: 0, engine_samples: samples, initialHealth, freshReady, finalHealth,
    fresh_engine: freshLaunch ? { pid: freshPID, keg: kegLibexec, profile: doc.active_profile,
      model: activeProfile.model.id, served_name: servedName, started_by_app: true, stopped_by_harness: true } : undefined,
    config_sha256: originalHash, config_restored: true, port_8199_window_ms: maxAlternatePortMS,
    ignored_physical_events: result.ignoredInput.length, evidence, output, app_processes: [] };
  writeFileSync(join(directory, 'summary.json'), JSON.stringify(summary, null, 2) + '\n');
  console.log(JSON.stringify(summary));
} catch (error) {
  await cleanup();
  console.error(JSON.stringify({ suite: 'panel-live', failed: 1, error: error.message,
    config_restored: hash(readFileSync(configPath)) === originalHash, output, directory }));
  process.exitCode = 1;
}
