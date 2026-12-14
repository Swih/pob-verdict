# Install PoB Verdict (steps for an AI agent)

You are installing PoB Verdict for a Path of Exile 2 player: an MCP server that runs Path of Building (PoB) on their PC, and the `min-max` skill that says how to use it. One command does it all. Nothing here needs an account, a cookie, a game file or administrator rights.

## 1. Run the installer

Windows 10 or 11 only: there is no version for Mac or Linux, where you say so and stop. In PowerShell:

```powershell
irm https://raw.githubusercontent.com/Swih/pob-verdict/main/install.ps1 | iex
```

It takes about 15 seconds, up to 2 minutes on a slow line. It needs the network and writes to the player's home folder: if your sandbox blocks that, ask for the approval and tell the player why (it downloads PoB Verdict from GitHub and sets it up). You can [read it](https://raw.githubusercontent.com/Swih/pob-verdict/main/install.ps1) first. It:

- puts the newest release in `%USERPROFILE%\.pob-verdict`, and Node.js with it when the PC has none that fits (from nodejs.org, only in that folder: nothing to ask the player). No Git needed;
- starts the server once, the way the player's app will, and looks for their PoB;
- adds the plugin to Claude Code and to Codex, whichever are there. With only Claude Desktop, it opens its install window, where the player clicks **Install**.

## 2. Act on what it prints

| Line | What you do |
|---|---|
| `[OK]` | Nothing |
| `[TO DO]` Install Path of Building | Give the player the link, in their language: PoB Verdict drives their own PoB and computes nothing without it. They install it themselves: started by you, its setup can end up in a folder only your app sees. Nothing to run again afterwards |
| `[TO DO]` Update Path of Building | Tell the player theirs is old and numbers can be off, and offer to update it for them: it opens, updates and restarts by itself. Once they agree, run `$env:POB_VERDICT_YES = "update"; irm https://raw.githubusercontent.com/Swih/pob-verdict/main/install.ps1 \| iex` |
| `[TO DO]` An older PoB Verdict | Offer to remove it. Once they agree, run the command on that line |
| `[TO DO]` anything else | Tell the player what the line says |
| `[PROBLEM]` | Do what the line says, or have the player do what you cannot, then run the command again yourself: it repairs what is there. Still the same after that: write the report for the player (the whole output) and give them <https://github.com/Swih/pob-verdict/issues/new> to paste it |

Do not replace the installer with your own steps when it fails: its message says what is wrong.

## 3. Hand over

The tools appear in a **new conversation**, not in this one. Tell the player to open one in this same app and to say, in their own language:

> Here is my build: `<PoB code or pobb.in link>`. What should I upgrade first? Then compare me with the best players of my class.

They get the code in PoB with **Import/Export Build > Generate > Copy**, or from their character's page on poe.ninja. "My build is in the clipboard" works too.

## Update

The same command updates PoB Verdict. The tools say when a newer PoB Verdict or a newer PoB is out: the player only has to agree, or to ask "update my PoB" at any time.

## Another MCP client

Run the same command, then add a stdio server named `pob` to the client: command `cmd`, arguments `/d`, `/c`, `call`, `%USERPROFILE%\.pob-verdict\launch.cmd` (write the player's real path), with a start timeout of 60 seconds if the client has one. If it reads skills, copy `skills\min-max` from the `app-…` folder in `%USERPROFILE%\.pob-verdict`.
