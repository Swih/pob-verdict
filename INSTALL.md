# Install PoB Verdict (steps for an AI agent)

You are installing PoB Verdict for a Path of Exile 2 player: an MCP server that runs Path of Building (PoB) on their PC, and the `min-max` skill that says how to use it. One command does it all. Nothing here needs an account, a cookie, a game file or administrator rights.

## 1. Run the installer

Windows 10 or 11 only (PoB's engine does not run elsewhere: on another system, say so and stop). In PowerShell:

```powershell
irm https://raw.githubusercontent.com/Swih/pob-verdict/main/install.ps1 | iex
```

It takes about 15 seconds, up to 2 minutes on a slow line. It needs the network and writes to the player's home folder: if your sandbox blocks that, ask for the approval. You can [read it](https://raw.githubusercontent.com/Swih/pob-verdict/main/install.ps1) first. It:

- puts the newest release in `%USERPROFILE%\.pob-verdict`, and Node.js with it when the PC has none that fits (from nodejs.org, only in that folder). No Git needed;
- starts the server once, the way the player's app will, and looks for their PoB;
- adds the plugin to Claude Code and to Codex, whichever are there. With only Claude Desktop, it opens its install window.

## 2. Act on what it prints

| Line | What you do |
|---|---|
| `[OK]` | Nothing |
| `[TO DO]` | Tell the player, in their language, with the link it gives. The usual one is PoB itself, missing or old: PoB Verdict drives the player's own PoB and computes nothing without it. Leave PoB's setup to the player: started by you, it can end up in a folder only your app sees |
| `[PROBLEM]` | Do what the line says, then run the command again: it repairs what is there. Still the same after that: give the player the whole output and <https://github.com/Swih/pob-verdict/issues/new> |

Do not replace the installer with your own steps when it fails: its message says what is wrong.

## 3. Hand over

The tools appear in a **new conversation**, not in this one. Tell the player to open one and to say, for example:

> Here is my build: `<PoB code or pobb.in link>`. What should I upgrade first? Then compare me with the best players of my class.

They get the code in PoB with **Import/Export Build > Generate > Copy**, or from their character's page on poe.ninja. "My build is in the clipboard" works too.

## Update

The same command updates PoB Verdict. PoB updates itself: the player can ask "is my PoB up to date?" at any time.

## Another MCP client

Run the same command, then add a stdio server named `pob` to the client: command `cmd`, arguments `/d`, `/c`, `call`, `%USERPROFILE%\.pob-verdict\launch.cmd` (write the player's real path), with a start timeout of 60 seconds if the client has one. If it reads skills, copy `skills\min-max` from the `app-…` folder in `%USERPROFILE%\.pob-verdict`.
