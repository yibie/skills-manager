// Zero-LLM Pi skill listing through Pi's own loader.
// usage: node pi-probe.mjs <pi-dist-index.js> <cwd> <name-filter>
// Expects PI_CODING_AGENT_DIR, HOME and PI_OFFLINE=1 to point into the fixture.
// Project trust is resolved the way main.js does without a prompt:
// trust.json decision for cwd, else trusted only when the project has no trust-requiring files.
import { pathToFileURL } from "node:url";

const [distIndex, cwd, filter] = process.argv.slice(2);
if (!distIndex || !cwd || !filter) {
  console.error("usage: pi-probe.mjs <pi-dist-index.js> <cwd> <name-filter>");
  process.exit(64);
}
const pi = await import(pathToFileURL(distIndex).href);
const { DefaultResourceLoader, SettingsManager, ProjectTrustStore, hasTrustRequiringProjectResources, getAgentDir } = pi;

const agentDir = getAgentDir();
const stored = new ProjectTrustStore(agentDir).get(cwd);
const requiresTrust = hasTrustRequiringProjectResources(cwd);
const projectTrusted = stored ?? !requiresTrust;
console.log(`TRUST stored=${stored} requiresTrust=${requiresTrust} projectTrusted=${projectTrusted}`);

const settingsManager = SettingsManager.create(cwd, agentDir, { projectTrusted });
const loader = new DefaultResourceLoader({
  cwd,
  agentDir,
  settingsManager,
  noExtensions: true,
  noPromptTemplates: true,
  noThemes: true,
  noContextFiles: true,
});
await loader.reload();
const { skills, diagnostics } = loader.getSkills();
const settingsErrors = settingsManager.drainErrors();

for (const s of skills) {
  if (!s.name.includes(filter)) continue;
  const info = s.sourceInfo ?? {};
  console.log(
    `SKILL ${s.name} origin=${info.origin} scope=${info.scope} source=${info.source} file=${s.filePath} desc=${s.description}`,
  );
}
for (const d of diagnostics) console.log(`DIAG ${JSON.stringify(d)}`);
for (const e of settingsErrors) console.log(`SETTINGS_ERROR ${JSON.stringify(e, Object.getOwnPropertyNames(e))}`);
console.log(
  `TOTAL skills=${skills.length} matching=${skills.filter((s) => s.name.includes(filter)).length} diagnostics=${diagnostics.length} settingsErrors=${settingsErrors.length}`,
);
