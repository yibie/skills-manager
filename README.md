# Skills Manager

<img src="SkillsManager_Logo.png" width="76" alt="Skills Manager Icon" align="right">

A native macOS home for your coding agent skills. Keep every Skill in one local library; organize them into Collections; load them into **Claude Code, Codex, Cursor, Pi, Amp, OpenCode, Gemini CLI**, and individual projects — without scattering or duplicating files.

**Latest release: [v3.0.0](https://github.com/yibie/skills-manager/releases/tag/v3.0.0)** · [Download for macOS (Universal)](https://github.com/yibie/skills-manager/releases/download/v3.0.0/SkillsManager-v3.0.0.zip) · [Website](http://www.gtdstudy.com/skills-manager/) · [3.0.0 Release Notes & Upgrade Guide](docs/releases/3.0.0.md)

---

## Screenshots

![Control Center](docs/screenshots/control-center.png)
*Control Center — group Library skills into Collections and mount them across agents with live on-disk status*

![Collection & Skill Usage](docs/screenshots/collection-detail.png)
*Collection & Skill Detail — toggle per-agent mounts, bind Collections to projects, and see every Collection, agent, and project using a Skill*

![Discover Directory](docs/screenshots/discover.png)
*Discover — search the full skills.sh directory, read translated summaries across 8 languages, try in an LLM sandbox, and install straight to your Library*

---

## How 3.0 Works

```text
Library       ~/.skills-manager/library/skills/  (single source of truth)
   ↓
Collection    reusable skill groups for a stack, role, or workflow
   ↓
Agent         loads via native agent config (Claude Code, Pi, Amp, OpenCode) or symlinks
Project       binds a Collection to one repository with a full pre-flight preview
```

- **One Central Library & Safe Import** — New installs land in `~/.skills-manager/library/skills/`. **Import Skills…** moves existing Skills into the library and leaves a back-link at the old path so nothing breaks.
- **Native Agent Loading (No Symlinks Required)** — **Claude Code, Pi, Amp, and OpenCode** can load Collections directly through their own config files. Edits preserve comments and formatting, back up originals to `~/.skills-manager/backups/`, and switch cleanly back to links anytime.
- **Project Bindings** — Bind a Collection to a project folder (through links or project-scoped agent config). Every link change, `.git/info/exclude` rule, and Reader outcome is previewed and re-verified before execution.
- **Discover, Translate & Sandbox Try** — Search [skills.sh](https://skills.sh/) full-site with offline cache, read bundled + on-demand summaries in **8 languages** (English, Simplified & Traditional Chinese, Japanese, Korean, French, German, Spanish), and A/B test skills against Claude, OpenAI, OpenRouter, Ollama, or LM Studio before installing.
- **100% Local-First** — Pure SwiftUI + Swift 6 + SwiftData macOS app. No account, no Skills Manager cloud backend, and FSEvents live-reloads changes on disk automatically.

---

## Supported Agents (36 Registered)

| Loading Mode | Agents |
| --- | --- |
| **Native Config or Symlinks** | Claude Code (`enabledPlugins` local marketplace), Pi (`packages`), Amp (`amp.skills.path`), OpenCode (`skills`) |
| **Direct Link Mount & Multi-Install** | Codex, Cursor, Gemini CLI, GitHub Copilot, Qwen Code, Roo Code, Continue, OpenHands, Augment, Command Code, iFlow CLI, Kilo Code, Kiro CLI, MCPJam, Mux, Neovate |
| **Auto-Detected & Scanned** | Antigravity, Windsurf, Cline, Warp, Goose, Droid, Crush, Deep Agents, Firebender, Kimi Code CLI, Replit, IBM Bob, CodeBuddy, Cortex Code, Junie, Kode, Mistral Vibe, Pochi, Qoder, Trae, Trae CN, Zencoder, AdaL, OpenClaw |

---

## Installation

### Download

Download **[Skills Manager 3.0.0](https://github.com/yibie/skills-manager/releases/download/v3.0.0/SkillsManager-v3.0.0.zip)** (macOS 14 Sonoma or later, Universal `arm64` + `x86_64`) and drag `Skills Manager.app` to `Applications`.

- Signed with **Developer ID** and **Apple-notarized** (`SHA-256: 35ad583161cc927ef4ab6daa2f9e79e4805e34558931b792882e5a86b40d682d`)
- Upgrading from 2.0? Nothing changes on disk at launch — read the [3.0.0 backup, upgrade, and rollback guide](docs/releases/3.0.0.md) before switching agents to native loading.

### Build from Source

```bash
git clone https://github.com/yibie/skills-manager.git
cd skills-manager
open SkillsManager.xcodeproj
```

### Companion Terminal UI (`tui/`)

A keyboard-first Blessed terminal UI is maintained in `tui/` (shares starred state with the macOS app via `~/.skills-manager/tui-state.json` and provides local Git diff/rollback history; note that TUI installs target the legacy canonical folder rather than the 3.0 library):

```bash
cd tui && npm ci && npm run build
npm exec skills-manager
```

---

## Contributing & License

Issues and PRs welcome — see [CONTRIBUTING.md](CONTRIBUTING.md) and [CHANGELOG.md](CHANGELOG.md). Released under the [MIT License](LICENSE).
