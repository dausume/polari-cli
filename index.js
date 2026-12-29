#!/usr/bin/env node
/**
 * pol — the Polari suite CLI.
 *
 * Two-tier dispatcher modeled on the Isle-Mesh CLI:
 *   Tier 1 (this file): a SINGLE DECLARATIVE COMMAND TABLE is the source of
 *     truth for routing, aliases, preconditions, deprecations and help.
 *   Tier 2 (scripts/*.sh): one bash namespace dispatcher per module, each
 *     with its own boxed show_help(); leaves do the real work.
 *
 * Dispatch is uniform: `bash scripts/<script> <subcommand> <args...>` with
 * inherited stdio and the child's exit code propagated (no Node stack
 * traces on script failure).
 *
 * Docs: docs/CLI-ARCHITECTURE.md (how this works), docs/EXTENSION-GUIDE.md
 * (how to add a command), docs/QUICK-REFERENCE.md (cheat sheet).
 */

const fs = require('fs');
const path = require('path');
const { execSync, spawnSync } = require('child_process');

// Resolve the real location of this file even when invoked through the
// /usr/local/bin/pol symlink (see shells/cli-paths.sh).
const CLI_DIR = path.dirname(fs.realpathSync(__filename));
const scriptsDir = path.join(CLI_DIR, 'scripts');

// The polari-cli checkout normally lives INSIDE the polari-suite checkout;
// POLARI_SUITE_ROOT overrides for out-of-tree installs.
function resolveSuiteRoot() {
  const candidates = [
    process.env.POLARI_SUITE_ROOT,
    path.dirname(CLI_DIR),
  ].filter(Boolean);
  for (const c of candidates) {
    if (fs.existsSync(path.join(c, 'setup-polari-security.sh'))) return c;
  }
  return null;
}

// ============================================================================
// THE COMMAND TABLE — single source of truth.
// name → { script, desc, aliases?, docker?, deprecated? }
//   script     tier-2 dispatcher under scripts/
//   desc       one-liner; feeds help output AND docs
//   aliases    alternative names resolved to the canonical one
//   docker     true → verify the docker daemon is reachable before dispatch
//   deprecated string → print notice, still dispatch
// ============================================================================
// Orchestration modes are first-class namespaces: compose (defined by the
// existing compose family) | swarm (being defined now — the isle-mesh
// stand-in) | isle (future, refuses honestly). node/suite are shortcuts
// into compose's two main roles.
const commands = {
  security: { script: 'security.sh', desc: 'Credential + cert setup (self-generating)', aliases: ['sec'] },
  tidy:     { script: 'tidy.sh',     desc: 'Where the space is (disks, memory) + routine clean-up of old builds (runs after pol build image)', docker: true },
  purge:    { script: 'purge.sh',    desc: 'Remove ALL polari/isle runtime from this dev box (backups first; code/odoo spared)', docker: true },
  start:    { script: 'lifecycle.sh', injectArgs: ['start'],   desc: 'Bring the last configured build up',  docker: true },
  rebuild:  { script: 'lifecycle.sh', injectArgs: ['rebuild'], desc: 'Rebuild the last configured build from scratch', docker: true },
  stop:     { script: 'lifecycle.sh', injectArgs: ['stop'],    desc: 'Stop the last configured build',      docker: true },
  last:     { script: 'lifecycle.sh', injectArgs: ['last'],    desc: 'Show the recorded build approach' },
  config:   { script: 'config.sh',   desc: 'Effective config + nested per-service views', aliases: ['cfg'] },
  compose:  { script: 'compose.sh',  desc: 'Compose orchestration: suite|node|engines|dask|twin roles', aliases: ['c'], docker: true },
  swarm:    { script: 'swarm.sh',    desc: 'Swarm orchestration — the isle-mesh stand-in', docker: true },
  prod:     { script: 'prod.sh',     desc: 'Production deployment guide — the lean swarm profile (guide|check|plan|apply|status|cert|debs)', docker: true },
  forge:    { script: 'forge.sh',    desc: 'The self-hosted forge (Forgejo) — the capability, never the content: up/status, mirror the forest, the storage meter, package retention, posture', docker: true },
  isle:     { script: 'isle.sh',     desc: 'Isle-mesh mode (future; swarm stands in today)' },
  dev:      { script: 'dev.sh',      desc: 'Isle-oriented dev workflow: setup/deploy/teardown/status', docker: true },
  node:     { script: 'node.sh',     desc: 'Shortcut for `pol compose node`',   docker: true },
  suite:    { script: 'suite.sh',    desc: 'Shortcut for `pol compose suite`',  docker: true },
  db:       { script: 'db.sh',       desc: 'Database backend per PRF instance (sqlite|combo)', docker: true },
  modules:  { script: 'modules.sh',  desc: 'PRF feature modules: list, deps, selftests', aliases: ['mod'] },
  build:    { script: 'build.sh',    desc: 'jinja-script build pipeline (render/parity)', aliases: ['b'] },
  proxy:    { script: 'proxy.sh',    desc: 'Generated nginx configs (render/check/promote)', docker: true },
  deploy:   { script: 'deploy.sh',   desc: 'ssh deploys to configured nodes (nodes.yml)' },
  registry: { script: 'registry.sh', desc: 'Service-kind accountability + interconnect map', aliases: ['reg', 'services'] },
  topology: { script: 'topology.sh', desc: 'Topology as core-instance data: pull/push/diff/report/assign', aliases: ['top', 'topo'] },
  apps:     { script: 'apps.sh',     desc: 'Polari-Apps: use-case module configs — plan/export/deploy JSON packages', aliases: ['app'], docker: true },
  iso:      { script: 'iso.sh',      desc: 'New computers: the probe kit, compatibility, unattended Ubuntu + Polari images, the Ventoy stick' },
  shell:    { script: 'shell.sh',    desc: 'App Store native shells: build/dist/publish artifacts + mint enrollment deep links', aliases: ['appshell'] },
  allocate: { script: 'topology.sh', injectArgs: ['allocate'], desc: 'Place a module on an instance / an instance on a machine (targeted deploy)', docker: true },
  cert:     { script: 'cert.sh',     desc: 'Certs per env tier; prod: self-signed OR Let\'s Encrypt + auto-renew', aliases: ['certs', 'ca'] },
  backup:   { script: 'backup.sh',   desc: 'Backups (plan only so far): plan = what a device-backup of this machine would hold and whether the target can take it; read-only' },
  odoo:     { script: 'odoo.sh',     desc: 'Odoo ERP: business sims + real-ops backbone (up/init-db/backup)', aliases: ['erp'], docker: true },
  remote:   { script: 'remote.sh',   desc: 'Remote staging access over WireGuard (init/apply/up/down/status)', aliases: ['wg'] },
  hwmap:    { script: 'hwmap.sh',    desc: 'Hardware map: scan this device (usb/pci/iommu/serial/nics/kvm), push, and ask what can be mapped to a KVM', aliases: ['hw'] },
  board:    { script: 'board.sh',    desc: 'Boards programmed over USB (brd arc): detect what is plugged in on this host (board | adapter, target unknown | unadmitted), push as BoardInstance rows, list the tracked devices, their roads and cited facts; the UNO end to end: gen / build / flash (DRY-RUN unless detected + --yes) / twin (simavr at a pty) / cost; the firmware installer: variants / install (plan + run + attach) / result', aliases: ['boards'] },
  faults:   { script: 'faults.sh',   desc: 'Firmware scenario analysis (sc arc): force a concurrency/physics fault on the UNO twin at an exact PC — BEFORE the technique (the fault at a named cycle, a refuted claim) and AFTER (it holds, a witnessed claim) — with what the technique costs (bytes, cycles, ISR latency); list / run / show / engines', aliases: ['fault'] },
  circuit:  { script: 'circuit.sh',  desc: 'Circuit states (cst arc): the electronic states of a firmware config\'s bench circuit (button open | closed, LED off | forward, each pin driven | pulled | high-Z), the transitions between them (a finger, a firmware atom, power/reset) and one SPICE .op per state judged against the cited pin/supply limits — states / transitions / findings / deck', aliases: ['cst'] },
  bench:    { script: 'bench.sh',    desc: 'Bench Solutions over a backend\'s HTTP API (cis arc): list / show / status / topology / apply-spec / node add / edge add / run [--pin] / run-all / retest / runs / captures / vcd / diff / coverage / confirm / hardware-record / check add / profiles / canvas / structs — every Workbench and Runs page action as a command; --api https://api.<name>.isle, --json; exit 0 ok / 1 refused or NOT GREEN / 2 unreachable', aliases: ['benches'] },
  engines:  { script: 'engines.sh',  desc: 'Engines a backend bound from the isle registry (fix 11, cis arc): list / sync — GET /api/islemesh/engines, POST /api/islemesh/engines/sync; --api, --json; exit 0 / 1 refused or registry unreachable / 2 backend unreachable', aliases: ['engine'] },
  resources: { script: 'resources.sh', desc: 'What a device has free and what Polari\'s resource rows say (iwd arc): device [--record <node>] (this machine: memory, swap, disk, memory per container) / tools [--record <node> | --recorded [<node>]] (which programs the manifests name this device has) / accelerators (which PyTorch backend this device can run) / compute [--record <node>] (this device\'s measured AI compute) / ai-capacity (the core AI maximum and the cluster equivalent) / offers / compare (rent or buy more compute, in AI units: ATU and AIU) / train-plan / train-plans (plan training a model on a substrate, buffered, feasible or not) / rungs (the 6-96 GB memory ladder) / benchmark [--record <node> | --recorded] (measure this device under PyTorch through the torch-engines worker: ATU, AFTU, AIU an hour) / nodes / node / refresh / profiles / measure / fit <node> <modules> — read-only except --record and measure; --api, --json; exit 0 / 1 refused or does not fit / 2 unreachable', aliases: ['res'] },
  'batch-jobs': { script: 'batch-jobs.sh', desc: 'A backend\'s batch-job queue over its HTTP API (work scheduled to run later, started by the backend when its device has room): list (what waits and why) / run-next / cancel / promote' },
  plans:    { script: 'plans.sh',   desc: 'Plans from one place (cis arc, aliases only): task show|set|also-runs-on (mission task plans), app (= pol apps plan), spec list|apply (= pol bench specs|apply-spec)', aliases: ['plan'] },
  cmod:     { script: 'cmod.sh',     desc: 'C modularization (cmod arc): a normal C firmware project (make alone builds it) read as ATOMS — C functions with declared ports, the registers/globals/ISRs they touch, pure / ISR-safe, their cost — derived by parsing into polari-firmware.json; atoms / conform / show / drift / registers / engines; cmod-1: a no-code graph over atoms → generated plain-C glue (graphs / cost / render / diff / build / prove)', aliases: ['catoms'] },
  hwnocode: { script: 'hwnocode.sh', desc: 'Hardware as no-code (hn arc): one graph across a board, the bridge, the backend and a screen — the placement of every node (Python refused on a device), hn-split (the board half through cmod-glue, unchanged; the backend half as its own solution), make-alone build for the twin, the runtime suggestion (suggest only); solutions / place / render / build / suggest / runtime', aliases: ['hwnc'] },
  firmware: { script: 'firmware.sh', desc: 'Firmware Solutions (fs-0 arc): a CGraph + a board (fixed or a run-time variable, validated it still exists) → a DERIVED schedule (D-fs-1: ISR/tick/loop/init, never authored) and DERIVED register map (D-fs-2: bound/unbound/conflict against the board\'s own pins); build/run reuse cmod-glue + the board installer/twin; list / show / validate / build / run / assign', aliases: ['fw'] },
  capability: { script: 'capability.sh', desc: 'CapabilityDefinition (hw priorities P1): the thread across a Firmware Solution\'s c-device tasks, a Cross-Domain relay, and a backend handler — one goal in a person\'s words, DERIVED status (planned/proven-on-twin/proven-on-hardware/failing) read off its acceptance Scenario, never hand-set; list / show / prove [--twin|--hardware]', aliases: ['cap'] },
  pcb:      { script: 'pcb.sh',      desc: 'PCB from scratch (pcb arc): KiCad as the relay engine (kicad-cli, never linked) — Polari holds the design as rows and writes .kicad_sch/.kicad_pcb itself; ingest a real open KiCad board (parts/footprints/nets/placements + ERC/DRC/Gerbers/drill/pos/SVG/STEP against DKRed’s cited fab rules) and render the UNO shield schematic skeleton from brd-bo’s rows; engines / ingest / render-schematic' },
  grpc:     { script: 'grpc.sh',     desc: 'The gRPC hardware bridge (grpc arc): hosted — run the generated Java bridge on a worker beside a twin session (sim-2) so a server\'s LightState row follows a simulated board; hosted start <session> / list / show / stop / logs / engines' },
  project:  { script: 'project.sh',  desc: 'ONE module/app as its own project: init/lint/test/up/build/deploy/update/remove (the Polari Developer loop)', aliases: ['proj'] },
  jenkins:  { script: 'jenkins.sh',  desc: 'Host-tier build + publish controller (polari-jenkins/): SETUP walkthrough, the dev\u2192test\u2192main promote/test-status/queue verbs, up/status/doctor/preflight/target/stages/secrets', aliases: ['ci'] },
  scan:     { script: 'scan.sh',     desc: 'ADVISORY scanners (scn-0): source/deps/images/debs through pinned Trivy + gitleaks + pip-audit + npm audit. Nothing it finds ever gates a build, a test verdict or a release.', aliases: ['scans'] },
  vpn:      { script: 'vpn.sh',      desc: 'Isle VPN (isle-vpn: Isle Link / Isle Bridge) — mirror, proposals, conf render, qr, demo', aliases: ['islevpn'] },
  net:      { script: 'net.sh',      desc: 'Firewall-handshake plumbing: port-needs table (needs) + the hand-back journal (handback) — the handshake itself is pol swarm ports --apply / join' },
};

// Bare verbs that people will guess; they need a namespace. Guard them with
// a helpful error instead of a silent unknown-command failure.
const namespacelessCommands = ['up', 'down', 'logs', 'ps', 'render', 'parity', 'setup'];
// (start/rebuild/stop are deliberately namespaceless — they replay the
// recorded last-build approach; see scripts/lifecycle.sh)

const aliasMap = {};
for (const [name, def] of Object.entries(commands)) {
  for (const a of def.aliases || []) aliasMap[a] = name;
}
const resolve = (name) => (commands[name] ? name : aliasMap[name]);

function validateScripts() {
  let ok = true;
  for (const def of Object.values(commands)) {
    const p = path.join(scriptsDir, def.script);
    try {
      const st = fs.statSync(p);
      if ((st.mode & fs.constants.S_IXUSR) === 0) fs.chmodSync(p, st.mode | 0o755);
    } catch {
      console.error(`pol: missing tier-2 script: ${p}`);
      ok = false;
    }
  }
  return ok;
}

function checkDocker() {
  const r = spawnSync('docker', ['info'], { stdio: 'ignore' });
  if (r.status !== 0) {
    console.error('pol: docker daemon not reachable. Is docker running, and is your user in the docker group?');
    process.exit(1);
  }
}

const C = { cyan: '\x1b[36m', yellow: '\x1b[33m', bold: '\x1b[1m', dim: '\x1b[2m', nc: '\x1b[0m' };

function showHelp() {
  const rows = Object.entries(commands)
    .map(([name, d]) => `  ${C.cyan}pol ${name.padEnd(9)}${C.nc} ${d.desc}${d.aliases ? C.dim + '  (alias: ' + d.aliases.join(', ') + ')' + C.nc : ''}`)
    .join('\n');
  console.log(`${C.bold}╔══════════════════════════════════════════════════════════╗
║  pol — Polari suite CLI                                  ║
╚══════════════════════════════════════════════════════════╝${C.nc}

${rows}

  ${C.cyan}pol help${C.nc}       this overview; ${C.cyan}pol <module> help${C.nc} for module details

${C.bold}Quick start${C.nc}
  pol security setup          generate ALL credentials (random, no prompts)
  pol suite up --env staging  bring up the combined prf+psc staging stack
  pol build parity            verify generated compose files match hand-written

Docs: polari-cli/docs/  (INDEX.md → architecture, extension, quick reference)`);
}

// ============================================================================
// Dispatch
// ============================================================================
const command = process.argv[2];
const rest = process.argv.slice(3);

if (!validateScripts()) process.exit(1);
if (command === undefined || command === 'help' || command === '--help' || command === '-h') {
  showHelp();
  process.exit(0);
}
if (namespacelessCommands.includes(command)) {
  console.error(`pol: '${command}' needs a namespace — try one of:`);
  for (const [name, d] of Object.entries(commands)) console.error(`  pol ${name} ${command}`);
  process.exit(1);
}

const canonical = resolve(command);
const def = canonical && commands[canonical];
if (!def) {
  console.error(`pol: unknown command '${command}'. Run 'pol help'.`);
  process.exit(1);
}
if (def.deprecated) console.error(`${C.yellow}pol: '${command}' is deprecated — ${def.deprecated}${C.nc}`);
if (def.docker) checkDocker();

const suiteRoot = resolveSuiteRoot();
if (!suiteRoot) {
  console.error('pol: cannot locate the polari-suite root (looked for setup-polari-security.sh).');
  console.error('     Set POLARI_SUITE_ROOT=/path/to/polari-suite and retry.');
  process.exit(1);
}

const scriptPath = path.join(scriptsDir, def.script);
const allArgs = [...(def.injectArgs || []), ...rest];
try {
  execSync(`bash ${JSON.stringify(scriptPath)} ${allArgs.map((a) => JSON.stringify(a)).join(' ')}`, {
    stdio: 'inherit',
    cwd: suiteRoot,
    env: { ...process.env, POL_SUITE_ROOT: suiteRoot, POL_CLI_DIR: CLI_DIR, POL_CWD: process.cwd() },
  });
} catch (error) {
  process.exit(error.status || 1); // the script printed its own error
}
