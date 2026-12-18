# Installs, updates or repairs PoB Verdict on Windows, then checks that it runs. In PowerShell:
#   irm https://raw.githubusercontent.com/Swih/pob-verdict/main/install.ps1 | iex
# Needs no Git, no Node.js and no administrator rights. It puts the newest release in %USERPROFILE%\.pob-verdict,
# adds it to Claude Code and Codex when they are there (Claude Desktop shows its own install window), then starts it
# the way those apps do. Every line says [OK], [TO DO] (for you) or [PROBLEM], with what to do.
# It offers to install or update Path of Building, and to remove an older PoB Verdict added by hand. An AI, which cannot
# press Y, passes what its player agreed to: POB_VERDICT_YES = "update", "older" or "update,older" ("install" for tests).
# For tests: POB_VERDICT_BUNDLE (a .mcpb to install instead of the newest release), POB_VERDICT_HOME.
function Install-PobVerdict {
  $ErrorActionPreference = "Stop"
  $ProgressPreference = "SilentlyContinue"
  $site = "https://github.com/Swih/pob-verdict"
  $again = "irm https://raw.githubusercontent.com/Swih/pob-verdict/main/install.ps1 | iex"
  $pobSetup = "https://github.com/PathOfBuildingCommunity/PathOfBuilding-PoE2/releases/latest/download/PathOfBuildingCommunity-PoE2-Setup.exe"
  $root = if ($env:POB_VERDICT_HOME) { $env:POB_VERDICT_HOME } else { Join-Path $env:USERPROFILE ".pob-verdict" }
  $utf8 = New-Object System.Text.UTF8Encoding $false
  function Say($tag, $text) { Write-Host ("[{0}] {1}" -f $tag, $text) }

  # Runs a program; its output and exit code, never an exception (a program that writes to stderr is one in PowerShell 5)
  function Run($exe, [string[]]$arguments) {
    $ErrorActionPreference = "Continue"
    $global:LASTEXITCODE = 1
    $text = (& $exe @arguments 2>&1 | ForEach-Object { "$_" }) -join "`n"
    return @{ ok = ($LASTEXITCODE -eq 0); text = $text.Trim() }
  }
  # The end of a program's answer, for a message
  function Last($run) { return (($run.text -split "`n" | Where-Object { $_.Trim() } | Select-Object -Last 2) -join " ").Trim() }

  # Starts the server as an app would and calls this tool: its text, or $null with the reason in $script:why
  function Ask-Server($tool = "pob_status") {
    $info = New-Object Diagnostics.ProcessStartInfo "$env:SystemRoot\System32\cmd.exe", "/d /c call `"$app\src\launch.cmd `""
    $info.UseShellExecute = $false; $info.CreateNoWindow = $true; $info.WorkingDirectory = $root
    $info.RedirectStandardInput = $true; $info.RedirectStandardOutput = $true; $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = $utf8
    $p = [Diagnostics.Process]::Start($info)
    $errors = $p.StandardError.ReadToEndAsync()
    try {
      $p.StandardInput.WriteLine('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"pob-verdict-installer","version":"1"}}}')
      $p.StandardInput.WriteLine('{"jsonrpc":"2.0","method":"notifications/initialized"}')
      $p.StandardInput.WriteLine('{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"' + $tool + '","arguments":{}}}')
      $p.StandardInput.Flush()
      $end = (Get-Date).AddSeconds(180)
      while ((Get-Date) -lt $end) {
        $read = $p.StandardOutput.ReadLineAsync()
        while (-not $read.Wait(500)) { if ((Get-Date) -ge $end) { $script:why = "it did not answer in 3 minutes"; return $null } }
        if ($null -eq $read.Result) { $script:why = "it stopped: " + (($errors.Result -split "`n" | Where-Object { $_.Trim() } | Select-Object -Last 2) -join " "); return $null }
        $m = $null; try { $m = $read.Result | ConvertFrom-Json } catch {}
        if ($m.id -eq 2) { return $m.result.content[0].text }
      }
    } finally {
      try { $p.StandardInput.Close() } catch {}
      if (-not $p.WaitForExit(5000)) { & "$env:SystemRoot\System32\taskkill.exe" /PID $p.Id /T /F 2>$null | Out-Null }
    }
  }

  # A player at the keyboard presses Y or N. An AI running this, or no answer in a minute: no
  function Ask-Yes($what, $question) {
    if ($env:POB_VERDICT_YES) { return ($env:POB_VERDICT_YES -split "[,\s]+") -contains $what }
    $yes = $false
    try {
      if ([Console]::IsInputRedirected) { return $false }
      while ([Console]::KeyAvailable) { [void][Console]::ReadKey($true) }
      Write-Host "     $question (Y/N) " -NoNewline
      $end = (Get-Date).AddSeconds(60)
      while ((Get-Date) -lt $end) {
        if (-not [Console]::KeyAvailable) { Start-Sleep -Milliseconds 100; continue }
        $key = "$([Console]::ReadKey($true).KeyChar)"
        if ($key -match "^[yon]$") { $yes = $key -ne "n"; break } # o: oui
      }
      Write-Host $(if ($yes) { "Y" } else { "N" })
    } catch {}
    return $yes
  }

  # Path of Building's own setup, from its releases on GitHub, checked against the hash GitHub gives. No administrator rights
  function Install-Pob {
    $setup = Join-Path $root "pob-setup.exe"
    try {
      $url = $pobSetup; $digest = $null; $what = ""
      try {
        $release = Invoke-RestMethod "https://api.github.com/repos/PathOfBuildingCommunity/PathOfBuilding-PoE2/releases/latest" -UseBasicParsing
        $asset = $release.assets | Where-Object { $_.name -like "*-Setup.exe" } | Select-Object -First 1
        if ($asset) { $url = $asset.browser_download_url; $digest = $asset.digest; $what = " $($release.tag_name.TrimStart('v')) ($([int]($asset.size / 1MB)) MB)" }
      } catch {} # GitHub's API limits calls from one address (403): the direct link gives the same file, without its hash
      Write-Host "     Downloading Path of Building$($what): a few minutes, leave this window open..."
      (New-Object Net.WebClient).DownloadFile($url, $setup)
      if ($digest -and "sha256:$((Get-FileHash $setup -Algorithm SHA256).Hash)" -ne $digest) { throw "the download is damaged" }
      Write-Host "     Installing it..."
      Start-Process $setup -ArgumentList "/S" -Wait
      return $true
    } catch { Write-Host "     That did not work: $($_.Exception.Message.Trim())"; return $false }
    finally { Remove-Item $setup -Force -ErrorAction SilentlyContinue }
  }

  # A PoB Verdict added by hand, before this installer: two would run
  function Remove-Older($name, $exe, $entry, [string[]]$arguments) {
    if ($entry -notmatch "pob-verdict|pob-mcp|src[\\/]+(server|start)\.mjs") { return }
    $older = "An older PoB Verdict, added by hand, is still in $name and would run twice."
    if ((Ask-Yes "older" "$older Remove that one?") -and (Run $exe $arguments).ok) { Say "OK" "The older PoB Verdict is removed from $name" }
    else { Say "TO DO" "$older To remove it: & `"$exe`" $($arguments -join ' ')" }
  }

  # Removes a folder whole, or leaves it whole: Windows refuses to rename one whose files are in use
  function Clear-Folder($path) {
    if (-not (Test-Path $path)) { return $true }
    $old = "$path.old"
    try { if (Test-Path $old) { Remove-Item $old -Recurse -Force }; Rename-Item $path $old } catch { return $false }
    Remove-Item $old -Recurse -Force -ErrorAction SilentlyContinue
    return $true
  }
  function First([string[]]$paths) { foreach ($x in $paths) { if ($x -and (Test-Path $x -PathType Leaf)) { return $x } } }
  function Newest([string]$pattern) { (Get-ChildItem $pattern -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1).FullName }
  function On-Path($name) { (Get-Command $name -CommandType Application -ErrorAction SilentlyContinue | Where-Object { $_.Source -match "\.(exe|cmd)$" } | Select-Object -First 1).Source }

  Write-Host "PoB Verdict: install and check"
  if ([Environment]::OSVersion.Platform -ne "Win32NT" -or -not [Environment]::Is64BitOperatingSystem) {
    Say "PROBLEM" "PoB Verdict needs 64-bit Windows 10 or 11, as Path of Building does."; return 1
  }

  # 1. The files. One folder per version: the one before may be running in an open conversation
  $new = Join-Path $root "app.new"
  try {
    New-Item -ItemType Directory -Force $root | Out-Null
    $file = Join-Path $root "pob-verdict.mcpb"
    if ($env:POB_VERDICT_BUNDLE) { Copy-Item $env:POB_VERDICT_BUNDLE $file -Force }
    else {
      [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
      (New-Object Net.WebClient).DownloadFile("$site/releases/latest/download/pob-verdict.mcpb", $file)
    }
  } catch {
    $e = $_.Exception; while ($e.InnerException) { $e = $e.InnerException }
    Say "PROBLEM" "Could not download PoB Verdict from github.com: $($e.Message.Trim().TrimEnd('.')). Check the internet connection (a VPN, proxy or antivirus can block it), then run this again: $again"; return 1
  }
  try {
    if (Test-Path $new) { Remove-Item $new -Recurse -Force }
    New-Item -ItemType Directory $new | Out-Null
    $tar = Run "$env:SystemRoot\System32\tar.exe" @("-xf", $file, "-C", $new)
    if (-not $tar.ok -or -not (Test-Path "$new\src\launch.cmd")) { throw "the download is damaged. $(Last $tar)" }
    $version = (Get-Content "$new\package.json" -Raw | ConvertFrom-Json).version
    $app = Join-Path $root "app-$version"
    for ($i = 2; -not (Clear-Folder $app); $i++) { $app = Join-Path $root "app-$version-$i" }
    Move-Item $new $app
    # For an app set up by hand: the same path whatever the version
    [IO.File]::WriteAllText((Join-Path $root "launch.cmd"), "@call `"%~dp0$(Split-Path $app -Leaf)\src\launch.cmd`" %*`r`n", $utf8)
  } catch {
    Say "PROBLEM" "Could not write PoB Verdict to ${root}: $($_.Exception.Message.Trim().TrimEnd('.')). Check that the disk is not full and that the antivirus does not block it, then run this again: $again"; return 1
  }
  Say "OK" "PoB Verdict $version is in $app"

  # 2. Does it run, with which Path of Building? The first start downloads Node.js when the PC has none
  $answer = Ask-Server
  for ($i = 0; $i -lt 60 -and $answer -match "is getting ready|is ready now"; $i++) {
    if ($i -eq 0) { Write-Host "     Downloading Node.js (38 MB, only once)..." }
    Start-Sleep 5
    $answer = Ask-Server
  }
  $pobMissing = $answer -match "is not installed on this PC"
  if ($pobMissing) {
    Say "OK" "It runs"
    Write-Host "     Path of Building (PoE2) is not on this PC, and PoB Verdict computes nothing without it."
    Write-Host "     (A portable one somewhere else? Press N, then tell the AI its folder.)"
    if ((Ask-Yes "install" "Download and install it now, from its official GitHub page?") -and (Install-Pob)) {
      $answer = Ask-Server
      $pobMissing = $answer -match "is not installed on this PC"
    }
    if ($pobMissing) { Say "TO DO" "Install Path of Building (PoE2): download it, run it, click Next until the end: $pobSetup" }
  }
  $status = $null; try { $status = $answer | ConvertFrom-Json } catch {}
  $newest = if ($answer -match "is too old for PoB Verdict \(PoB (\S+) is out\)") { $Matches[1] } else { $status.pob_newest }
  if ($status.pob_version -or $newest) {
    Say "OK" "It runs$(if ($status.pob_version) { ", with Path of Building $($status.pob_version)" })"
    if ($status.pob_note) { Write-Host "     $($status.pob_note)" } # a copy runs in place of the player's PoB: why
    if ($newest) {
      $update = $null
      Write-Host "     Path of Building $newest is out: yours lacks the newest items, skills and corrections."
      if (Ask-Yes "update" "Update it now? Path of Building opens, updates and restarts by itself.") {
        Write-Host "     Updating Path of Building..."
        try { $update = (Ask-Server "pob_update" | ConvertFrom-Json).player_pob } catch {}
      }
      if ($update.state -match "^(updated|up_to_date)$") { Say "OK" "Path of Building is updated to $($update.version)" }
      elseif ($update.state -eq "updating") { Say "OK" "Path of Building is updating itself. Its window can look frozen for a few minutes: leave it open, it restarts by itself" }
      elseif ($update.tell_player) { Say "TO DO" $update.tell_player }
      else { Say "TO DO" "Update Path of Building to ${newest}: say `"update my Path of Building`" in the new conversation, or open Path of Building and click Update Ready at the bottom left of its window." }
    }
  } elseif (-not $pobMissing) {
    Say "PROBLEM" "PoB Verdict does not run: $(if ($answer) { $answer } else { $script:why })"
    Write-Host "     To try again: $again"
    Write-Host "     Still the same? Copy all these lines into $site/issues/new"
    return 1
  }

  # 3. The AI apps
  $claude = First @((On-Path "claude"), $env:CLAUDE_CODE_EXECPATH, "$env:USERPROFILE\.local\bin\claude.exe",
    (Newest "$env:LOCALAPPDATA\Claude-Data\claude_*\claude-code\*\*\claude.exe"), (Newest "$env:LOCALAPPDATA\Packages\Claude_*\LocalCache\Roaming\Claude\claude-code\*\claude.exe"), (Newest "$env:APPDATA\Claude\claude-code\*\claude.exe"))
  $codex = First @((On-Path "codex"), $env:CODEX_CLI_PATH, "$env:LOCALAPPDATA\Programs\OpenAI\Codex\bin\codex.exe")
  $added = @(); $failed = $false
  if ($claude) {
    $r = Run $claude @("plugin", "marketplace", "add", $app)
    if ($r.ok) { $r = Run $claude @("plugin", "install", "pob-verdict@swih") }
    if ($r.ok) { $r = Run $claude @("plugin", "update", "pob-verdict@swih") } # when an older version was there
    if ($r.ok) { $added += "Claude Code (Claude app: the Code tab)"; Say "OK" "Added to Claude Code (the app's Code tab and the terminal)" }
    else { $failed = $true; Say "PROBLEM" "Claude Code refused the plugin: $(Last $r) In Claude Code, type: /plugin marketplace add $app   then: /plugin install pob-verdict@swih" }
    $settings = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { $env:USERPROFILE }
    $own = $null; try { $own = (Get-Content "$settings\.claude.json" -Raw -Encoding UTF8 | ConvertFrom-Json).mcpServers.pob } catch {}
    if ($r.ok) { Remove-Older "Claude Code" $claude "$($own.command) $($own.args)" @("mcp", "remove", "pob", "--scope", "user") }
  }
  if ($codex) {
    [void](Run $codex @("plugin", "marketplace", "remove", "swih")) # Codex keeps the first source of a name
    $r = Run $codex @("plugin", "marketplace", "add", $app)
    if ($r.ok) { $r = Run $codex @("plugin", "add", "pob-verdict@swih") }
    if ($r.ok) { $added += "Codex"; Say "OK" "Added to Codex" }
    else { $failed = $true; Say "PROBLEM" "Codex refused the plugin: $(Last $r) Update Codex, then run this again: $again" }
    $settings = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { "$env:USERPROFILE\.codex" }
    $own = ""; try { $own = [regex]::Match([IO.File]::ReadAllText("$settings\config.toml"), "(?ms)^\[mcp_servers\.pob\].*?(?=^\[|\z)").Value } catch {}
    if ($r.ok) { Remove-Older "Codex" $codex $own @("mcp", "remove", "pob") }
  }
  if (-not $claude -and -not $codex) {
    $desktop = (Test-Path "$env:LOCALAPPDATA\AnthropicClaude") -or (Get-AppxPackage -Name "Claude" -ErrorAction SilentlyContinue)
    if ($desktop) {
      Start-Process explorer.exe "`"$file`""
      $added += "Claude Desktop"
      Say "TO DO" "Claude Desktop opens an install window for PoB Verdict: click Install there. (No window? Drag $file onto Claude's Settings > Extensions page.)"
    } else {
      Say "TO DO" "No AI app found on this PC. Install Claude (https://claude.ai/download) or Codex (https://developers.openai.com/codex), open it once, then run this again: $again"
      Write-Host "     Another app? Add an MCP server (stdio) to it, command: cmd   arguments: /d /c call `"$root\launch.cmd `""
      return 1
    }
  }
  if ($failed) { return 1 }
  # The version before this one stays, for the conversations still open on it
  Get-ChildItem $root -Directory -Filter "app-*.old" | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
  Get-ChildItem $root -Directory -Filter "app-*" | Where-Object { $_.FullName -ne $app -and $_.Name -notlike "*.old" } | Sort-Object LastWriteTime -Descending | Select-Object -Skip 1 | ForEach-Object { [void](Clear-Folder $_.FullName) }

  Write-Host ""
  Write-Host "Next: $(if ($pobMissing) { 'install Path of Building (above), then ' })open a NEW conversation in $($added -join ' or ') (not the one you are in) and say:"
  Write-Host "  Here is my Path of Exile 2 build: <your PoB code or pobb.in link>. What should I upgrade first?"
  Write-Host "To update PoB Verdict later, or to repair it: run this same command again."
  return 0
}
$code = Install-PobVerdict | Select-Object -Last 1
if ($PSCommandPath) { exit $code } # run as a file; with iex, exit would close the player's window
