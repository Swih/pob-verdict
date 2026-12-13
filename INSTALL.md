# Install PoB Verdict (steps for an AI agent)

You are installing PoB Verdict for a Path of Exile 2 player: an MCP server that runs Path of Building (PoB) on their PC, and the `min-max` skill that says how to use it. Run the commands yourself, then report in one or two sentences. Nothing here needs an account, a cookie or a game file.

## 1. Check

- Windows 10 or 11. PoB's engine does not run elsewhere: on another system, say so and stop.
- `node --version` prints v20 or later, and `git --version` works. If one is missing, ask the player before you install it: `winget install OpenJS.NodeJS.LTS`, `winget install Git.Git`. A new terminal is needed afterwards.
- **Path of Building (PoE2) is installed.** PoB Verdict drives the player's own PoB and computes nothing without it. The version is in `%APPDATA%\Path of Building Community (PoE2)\manifest.xml` (`<Version number="…">`).
  - Missing: tell the player to download `PathOfBuildingCommunity-PoE2-Setup.exe` from <https://github.com/PathOfBuildingCommunity/PathOfBuilding-PoE2/releases/latest> and install it. You can go on with step 2 meanwhile.
  - Older than that release: say so. Many players have an old one without knowing it, and then new items and skills are missing. `pob_update` updates it once PoB Verdict runs, or the player opens PoB and clicks **Update Ready** at the bottom left.

## 2. Install

**Claude Code**

```powershell
claude plugin marketplace add Swih/pob-verdict
claude plugin install pob-verdict@swih
```

**Codex**

```powershell
codex plugin marketplace add Swih/pob-verdict
codex plugin add pob-verdict@swih
```

**Any other MCP client**: clone the repository into a folder the player keeps, then register a stdio server named `pob` that runs `node <folder>\src\start.mjs`, with a start timeout of 120 seconds if the client has one. If the client reads skills, copy `skills/min-max` to its skills folder.

```powershell
git clone https://github.com/Swih/pob-verdict
```

If a server named `pob` was added by hand before, remove that entry so it does not run twice: `claude mcp remove pob --scope user` or `codex mcp remove pob`.

## 3. Check that it runs

`claude mcp list` or `codex mcp list` shows `pob`. The first start installs the npm packages and takes about 10 seconds: if the first check says it failed, run it again.

## 4. Hand over

The tools appear in a **new conversation** (in Claude Code's terminal, `/reload-plugins` is enough). When PoB is missing or old, say that first. Then tell the player to open a new conversation and say, for example:

> Here is my build: `<PoB code or pobb.in link>`. What should I upgrade first? Then compare me with the best players of my class.

They get the code in PoB with **Import/Export Build > Generate > Copy**, or from their character's page on poe.ninja. "My build is in the clipboard" works too.

## Update

PoB updates itself, and PoB Verdict follows it: ask "is my PoB up to date?" at any time. For a new version of PoB Verdict:

| | |
|---|---|
| Claude Code | `claude plugin marketplace update swih`, then `claude plugin update pob-verdict@swih` |
| Codex | `codex plugin marketplace upgrade swih`, then `codex plugin add pob-verdict@swih` |
| Clone | `git pull`, then `npm install` |

Then open a new conversation.
