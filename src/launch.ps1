# What launch.cmd needs when no Node.js on the PC can run the server.
#   launch.ps1           gets Node.js. Exit 0: it is there. Too slow for the client: answers it meanwhile, then exits 1
#   launch.ps1 -GetNode  gets Node.js and waits for the end (install.ps1 and engine.mjs). Exit 1: the reason is in problem.txt
#   launch.ps1 -Explain  answers the MCP client with the reason in problem.txt: otherwise all the player sees is "failed to connect"
# Node.js comes from nodejs.org, checked against the hash below, into %USERPROFILE%\.pob-verdict\node: no installer,
# no administrator rights, nothing on PATH. Not under AppData: there, Windows gives each Store app its own copy.
param([switch]$GetNode, [switch]$Explain)
$ErrorActionPreference = "Stop"
$version = "24.24.0"
$sha256 = "97cde0e6f2bfc44422cdb37ea507ca06f257b8bd70852ee532d44684e46561fc"
$root = if ($env:POB_VERDICT_HOME) { $env:POB_VERDICT_HOME } else { Join-Path $env:USERPROFILE ".pob-verdict" }
$node = Join-Path $root "node\node.exe"
$problem = Join-Path $root "problem.txt"
$utf8 = New-Object System.Text.UTF8Encoding $false

function Get-Node {
  New-Item -ItemType Directory -Force $root | Out-Null
  # Two conversations can start at once: the second waits for the first
  $mutex = New-Object System.Threading.Mutex $false, "pob-verdict-node"
  try { [void]$mutex.WaitOne(300000) } catch [System.Threading.AbandonedMutexException] {}
  $work = Join-Path $root "node-download"
  try {
    if (Test-Path $node) { return }
    Remove-Item $problem -Force -ErrorAction SilentlyContinue
    if (Test-Path $work) { Remove-Item $work -Recurse -Force }
    New-Item -ItemType Directory $work | Out-Null
    $name = "node-v$version-win-x64"
    $zip = Join-Path $work "node.zip"
    $url = if ($env:POB_VERDICT_NODE_URL) { $env:POB_VERDICT_NODE_URL } else { "https://nodejs.org/dist/v$version/$name.zip" }
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    (New-Object Net.WebClient).DownloadFile($url, $zip)
    $algorithm = [Security.Cryptography.SHA256]::Create()
    $stream = [IO.File]::OpenRead($zip)
    try { $hash = ([BitConverter]::ToString($algorithm.ComputeHash($stream)) -replace "-").ToLower() } finally { $stream.Close() }
    if ($hash -ne $sha256) { throw "the download is damaged (its hash is not the one nodejs.org gives)" }
    & "$env:SystemRoot\System32\tar.exe" -xf $zip -C $work
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path "$work\$name\node.exe")) { throw "the download could not be unpacked" }
    Move-Item "$work\$name" (Join-Path $root "node")
  } catch {
    $why = $_.Exception; while ($why.InnerException) { $why = $why.InnerException }
    [IO.File]::WriteAllText($problem, "PoB Verdict needs Node.js and could not download it: $($why.Message.Trim().TrimEnd('.')). What to do: 1. Check the internet connection (a VPN, a proxy or an antivirus can block nodejs.org), then try again: open a new conversation. 2. If it fails again, install Node.js by hand from https://nodejs.org (the LTS button, then Next until the end), restart the PC, then try again.", $utf8)
    throw
  } finally {
    Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
    $mutex.ReleaseMutex()
  }
}

# What to tell the player now: the download can end while the conversation is open
function Get-Advice {
  if ((Test-Path $node) -and -not $Explain) { return "PoB Verdict is ready now. Tell the player to open a new conversation: the Path of Building tools are there." }
  if (Test-Path $problem) { return [IO.File]::ReadAllText($problem, $utf8) }
  if ($Explain) { return "PoB Verdict could not start and gave no reason. Tell the player to run its installer again (https://github.com/Swih/pob-verdict#install): it repairs the install, then checks it." }
  return "PoB Verdict is getting ready: it downloads Node.js (38 MB, only once). Tell the player to wait a minute, then to open a new conversation."
}

# A minimal MCP server: one tool, that says what to do
function Answer-Client {
  $in = New-Object IO.StreamReader ([Console]::OpenStandardInput()), $utf8
  $out = [Console]::OpenStandardOutput()
  while ($null -ne ($line = $in.ReadLine())) {
    if (-not $line.Trim()) { continue }
    try { $m = $line | ConvertFrom-Json } catch { continue }
    if ($null -eq $m.id -or -not $m.method) { continue }
    $answer = @{ jsonrpc = "2.0"; id = $m.id }
    switch ($m.method) {
      "initialize" { $answer.result = @{ protocolVersion = $m.params.protocolVersion; capabilities = @{ tools = @{} }; serverInfo = @{ name = "pob-verdict"; version = "0" }
        instructions = "PoB Verdict (Path of Building for Path of Exile 2) is installed but cannot run yet. Call pob_status and tell the player what it says, before anything else. Compute nothing yourself." } }
      "tools/list" { $answer.result = @{ tools = @(@{ name = "pob_status"; description = "Why PoB Verdict (the Path of Building tools for Path of Exile 2) is not running, and what the player has to do."; inputSchema = @{ type = "object"; properties = @{} }; annotations = @{ readOnlyHint = $true } }) } }
      "tools/call" { $answer.result = @{ content = @(@{ type = "text"; text = (Get-Advice) }) } }
      "ping" { $answer.result = @{} }
      default { $answer.error = @{ code = -32601; message = "Method not found" } }
    }
    $bytes = $utf8.GetBytes((ConvertTo-Json $answer -Depth 10 -Compress) + "`n")
    $out.Write($bytes, 0, $bytes.Length); $out.Flush()
  }
}

if ($GetNode) { try { Get-Node; exit 0 } catch { exit 1 } }
if ($Explain) { Answer-Client; exit 1 }
# The download goes on in its own process if the client gives up on us (Claude Code waits 30 seconds)
$job = Start-Process "$PSHOME\powershell.exe" -WindowStyle Hidden -PassThru -ArgumentList "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "`"$PSCommandPath`"", "-GetNode"
[void]$job.WaitForExit(20000)
if ($job.HasExited -and (Test-Path $node)) { exit 0 }
Answer-Client
exit 1
