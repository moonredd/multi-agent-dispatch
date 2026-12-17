<#
.SYNOPSIS
  Single-shot Codex dispatch for Antigravity (ChatGPT login, no paid API).
  Supports 3 explicit modes: Review, Diagnose, Implement.
  Enforces authorized project roots, true physical path isolation (anti-junction),
  per-task_id single-call guard, and sanitized structured metrics.
  ASCII-only on purpose (Windows PowerShell 5.1 reads BOM-less scripts as ANSI).
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][string]$Directory,
  [ValidateSet('Review', 'Diagnose', 'Implement')][string]$Mode = 'Review',
  [string]$TaskFile,
  [string]$Task,
  [ValidateSet('', 'read-only', 'workspace-write')][string]$Sandbox = '',
  [switch]$ConfirmIsolatedCopy,
  [string]$OriginalDirectory,
  [switch]$SkipGitRepoCheck,
  [string]$Model = 'gpt-6.3-astra',
  [ValidateSet('low', 'medium', 'high')][string]$ReasoningEffort = 'medium',
  [string]$OutputSchema,
  [switch]$IgnoreUserConfig,
  [string]$TaskId,
  [string]$SubtaskId = 'default',
  [switch]$StandaloneManual,
  [ValidateRange(1, 99)][int]$AttemptId = 1,
  [switch]$AllowAdditionalCall,
  [string]$UserApprovalNote,
  [ValidateSet('fast-path-high-risk', 'post-deepseek-rework', 'independent-review', 'user-requested', 'diagnose-escalation', 'other')][string]$TriggerReason = 'independent-review',
  [ValidateRange(2, 7200)][int]$TimeoutSec = 1200,
  [int]$MaxMessageChars = 6000,
  [string]$LedgerPath,
  [string]$AllowedRootsFile,
  [string]$CodexGuardDir,
  [switch]$SaveRawLogs,
  [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$toolRoot = $PSScriptRoot
if (-not $LedgerPath) { $LedgerPath = Join-Path $toolRoot 'metrics\ledger.jsonl' }
if (-not $AllowedRootsFile) {
  $AllowedRootsFile = if ($env:MULTI_AGENT_ALLOWED_ROOTS_FILE) { $env:MULTI_AGENT_ALLOWED_ROOTS_FILE } else { Join-Path $toolRoot 'allowed-roots.json' }
}
if (-not $CodexGuardDir) { $CodexGuardDir = Join-Path $toolRoot 'metrics\codex-guard' }

function Fail([string]$msg, [string]$code = 'validation_rejected') {
  [pscustomobject]@{
    ok              = $false
    error_code      = $code
    mode            = $Mode
    requested_model = $Model
    actual_model    = 'none'
    error           = $msg
  } | ConvertTo-Json -Compress
  exit 2
}

# Win32 physical path resolver (dereferences Windows Junctions & Directory Symlinks)
Add-Type -TypeDefinition @"
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

public static class WinPathResolver {
    private const uint FILE_FLAG_BACKUP_SEMANTICS = 0x02000000;
    private const uint FILE_SHARE_READ = 1;
    private const uint FILE_SHARE_WRITE = 2;
    private const uint FILE_SHARE_DELETE = 4;
    private const uint OPEN_EXISTING = 3;

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern SafeFileHandle CreateFileW(
        string lpFileName, uint dwDesiredAccess, uint dwShareMode,
        IntPtr lpSecurityAttributes, uint dwCreationDisposition,
        uint dwFlagsAndAttributes, IntPtr hTemplateFile);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern uint GetFinalPathNameByHandleW(
        SafeFileHandle hFile, StringBuilder lpszFilePath, uint cchFilePath, uint dwFlags);

    public static string GetPhysicalPath(string path) {
        using (SafeFileHandle h = CreateFileW(path, 0, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
            IntPtr.Zero, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, IntPtr.Zero)) {
            if (h.IsInvalid) return Path.GetFullPath(path);
            StringBuilder sb = new StringBuilder(1024);
            uint res = GetFinalPathNameByHandleW(h, sb, (uint)sb.Capacity, 0);
            if (res == 0) return Path.GetFullPath(path);
            if (res >= sb.Capacity) {
                sb = new StringBuilder((int)res + 16);
                res = GetFinalPathNameByHandleW(h, sb, (uint)sb.Capacity, 0);
                if (res == 0) return Path.GetFullPath(path);
            }
            string s = sb.ToString();
            if (s.StartsWith("\\\\?\\") && s.Length >= 6 && s[5] == ':') return s.Substring(4);
            return s;
        }
    }
}
"@ -ErrorAction SilentlyContinue

function Test-DriveRoot([string]$p) {
  if ([string]::IsNullOrWhiteSpace($p)) { return $false }
  return ($p.Trim() -match '^[A-Za-z]:\\*$')
}

function Test-FullWinAbsPath([string]$p) {
  if ([string]::IsNullOrWhiteSpace($p)) { return $false }
  if ($p.Trim() -ne $p -or $p.Contains([char]0)) { return $false }
  if ($p.StartsWith('\\')) { return $false }
  return ($p -match '^[A-Za-z]:\\')
}

function Norm-WinPath([string]$p) {
  $full = [System.IO.Path]::GetFullPath($p)
  if (Test-DriveRoot $full) {
    return ($full.Substring(0, 2).ToLowerInvariant() + '\')
  }
  return $full.TrimEnd('\').ToLowerInvariant()
}

function Test-IsInside([string]$childNorm, [string]$parentNorm) {
  if ($childNorm -eq $parentNorm) { return $true }
  if ($parentNorm.EndsWith('\')) { return $childNorm.StartsWith($parentNorm) }
  return $childNorm.StartsWith($parentNorm + '\')
}

function Resolve-PhysicalDir([string]$raw) {
  if (-not (Test-FullWinAbsPath $raw)) {
    Fail "Directory must be a full Windows drive absolute path (e.g. F:\Codex\Projects\proj), rejected: '$raw'"
  }
  if ((Test-DriveRoot $raw) -or (Test-DriveRoot ([System.IO.Path]::GetFullPath($raw)))) {
    Fail "Drive root directory is forbidden: '$raw'"
  }
  if (-not (Test-Path -LiteralPath $raw -PathType Container)) {
    Fail "Directory not found: '$raw'"
  }
  $phys = [WinPathResolver]::GetPhysicalPath($raw)
  if (Test-DriveRoot $phys) {
    Fail "Resolved physical drive root is forbidden: '$phys'"
  }
  return $phys.TrimEnd('\')
}

function Quote-Arg([string]$s) {
  if ($s.Length -gt 0 -and $s -notmatch '[\s"]') { return $s }
  $sb = New-Object System.Text.StringBuilder
  [void]$sb.Append('"')
  $bs = 0
  foreach ($ch in $s.ToCharArray()) {
    if ($ch -eq '\') { $bs++; continue }
    if ($ch -eq '"') { [void]$sb.Append('\' * (2 * $bs + 1)); [void]$sb.Append('"'); $bs = 0; continue }
    if ($bs) { [void]$sb.Append('\' * $bs); $bs = 0 }
    [void]$sb.Append($ch)
  }
  if ($bs) { [void]$sb.Append('\' * (2 * $bs)) }
  [void]$sb.Append('"')
  $sb.ToString()
}

# ---------- 1. Validate safe identifiers (P0-3: mandatory TaskId in global collaboration mode) ----------
if ($TaskId) {
  if ($TaskId -notmatch '^[A-Za-z0-9._-]{1,64}$') {
    Fail "TaskId must match ^[A-Za-z0-9._-]{1,64}$ (no prose or sensitive text)."
  }
} elseif ($StandaloneManual) {
  $TaskId = 'cdx-' + (Get-Date -Format 'yyyyMMddHHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 6)
} else {
  Fail 'TaskId is required in global collaboration mode (pass -StandaloneManual only for standalone manual CLI runs).'
}

if ($SubtaskId -notmatch '^[A-Za-z0-9._-]{1,32}$') {
  Fail "SubtaskId must match ^[A-Za-z0-9._-]{1,32}$."
}

if ($UserApprovalNote -and $UserApprovalNote -notmatch '^[A-Za-z0-9._-]{3,48}$') {
  Fail "UserApprovalNote must match ^[A-Za-z0-9._-]{3,48}$."
}

# ---------- 2. Derive and verify sandbox vs mode ----------
$effectiveSandbox = if ($Mode -eq 'Implement') { 'workspace-write' } else { 'read-only' }
if ($Sandbox -and $Sandbox -ne $effectiveSandbox) {
  Fail "Sandbox '$Sandbox' conflicts with Mode '$Mode' (expected '$effectiveSandbox')."
}

# ---------- 3. Strict physical directory + authorized roots validation ----------
$dir = Resolve-PhysicalDir $Directory
$dirNorm = Norm-WinPath $dir

$policyAllowed = @()
$policyForbiddenExact = @()
if (-not (Test-Path -LiteralPath $AllowedRootsFile -PathType Leaf)) {
  Fail "Allowed-roots policy file not found: $AllowedRootsFile"
}
try {
  $pol = Get-Content -LiteralPath $AllowedRootsFile -Raw -Encoding UTF8 | ConvertFrom-Json
  $policyAllowed = @($pol.allowed_roots)
  $policyForbiddenExact = @($pol.forbidden_exact_roots)
} catch {
  Fail "Failed to parse allowed-roots policy file: $AllowedRootsFile"
}

$forbiddenExact = @(
  (Norm-WinPath $toolRoot),
  (Norm-WinPath $env:USERPROFILE),
  (Norm-WinPath $env:SystemRoot),
  (Norm-WinPath 'F:\Codex'),
  (Norm-WinPath 'F:\Codex\Projects'),
  (Norm-WinPath 'G:\Codex'),
  (Norm-WinPath 'G:\Codex\Projects')
)
foreach ($fx in $policyForbiddenExact) {
  if ($fx -and (Test-FullWinAbsPath $fx) -and -not (Test-DriveRoot $fx)) {
    $forbiddenExact += (Norm-WinPath $fx)
  }
}

$forbiddenTrees = @(
  (Norm-WinPath (Join-Path $toolRoot 'runs')),
  (Norm-WinPath (Join-Path $toolRoot 'logs')),
  (Norm-WinPath (Join-Path $toolRoot 'metrics')),
  (Norm-WinPath (Join-Path $toolRoot 'deepseek-mcp')),
  (Norm-WinPath (Join-Path $toolRoot 'backups')),
  (Norm-WinPath 'F:\Codex\Projects\OpenCode-Delegate-MCP'),
  (Norm-WinPath 'F:\Codex\Projects\OpenCode-DeepSeek'),
  (Norm-WinPath "$env:USERPROFILE\.gemini"),
  (Norm-WinPath "$env:USERPROFILE\.codex"),
  (Norm-WinPath $env:SystemRoot),
  (Norm-WinPath 'C:\Program Files'),
  (Norm-WinPath 'C:\Program Files (x86)'),
  (Norm-WinPath 'C:\ProgramData')
)

foreach ($ex in $forbiddenExact) {
  if ($dirNorm -eq $ex) { Fail "Refusing to use forbidden root/collection directory: $dir" }
}
foreach ($tr in $forbiddenTrees) {
  if (Test-IsInside $dirNorm $tr) { Fail "Refusing to use directory inside forbidden path '$tr': $dir" }
}

if ($policyAllowed.Count -eq 0) { Fail 'allowed_roots policy is empty.' }
$inAllowed = $false
foreach ($ar in $policyAllowed) {
  if (-not (Test-FullWinAbsPath $ar) -or (Test-DriveRoot $ar)) { continue }
  $arPhys = if (Test-Path -LiteralPath $ar -PathType Container) { [WinPathResolver]::GetPhysicalPath($ar) } else { [System.IO.Path]::GetFullPath($ar) }
  $arNorm = Norm-WinPath $arPhys
  if ((Test-IsInside $dirNorm $arNorm) -and ($dirNorm -ne $arNorm)) {
    $inAllowed = $true
    break
  }
}
if (-not $inAllowed) {
  Fail "Directory '$dir' is outside authorized project roots (see allowed-roots.json)."
}

# ---------- 4. True physical isolated-copy enforcement for Implement ----------
if ($effectiveSandbox -eq 'workspace-write') {
  if (-not $ConfirmIsolatedCopy) {
    Fail 'Mode Implement (workspace-write) requires -ConfirmIsolatedCopy.'
  }
  if ([string]::IsNullOrWhiteSpace($OriginalDirectory)) {
    Fail 'Mode Implement requires -OriginalDirectory as a full Windows absolute path.'
  }
  $orig = Resolve-PhysicalDir $OriginalDirectory
  $origNorm = Norm-WinPath $orig
  if ((Test-IsInside $dirNorm $origNorm) -or (Test-IsInside $origNorm $dirNorm)) {
    Fail "Physical isolated copy '$dir' overlaps with physical OriginalDirectory '$orig' (junction/symlink/nested path rejected)."
  }
}

# ---------- 5. Validate OutputSchema and Task ----------
$schemaPath = $null
if ($OutputSchema) {
  if (-not (Test-FullWinAbsPath $OutputSchema)) { Fail "OutputSchema must be a full Windows absolute path: '$OutputSchema'" }
  if (-not (Test-Path -LiteralPath $OutputSchema -PathType Leaf)) { Fail "OutputSchema not found: '$OutputSchema'" }
  $schemaPath = [WinPathResolver]::GetPhysicalPath($OutputSchema)
}

if ([bool]$TaskFile -eq [bool]$Task) { Fail 'Specify exactly one of -TaskFile or -Task.' }
if ($TaskFile) {
  if (-not (Test-FullWinAbsPath $TaskFile)) { Fail "TaskFile must be a full Windows absolute path: '$TaskFile'" }
  if (-not (Test-Path -LiteralPath $TaskFile -PathType Leaf)) { Fail "TaskFile not found: '$TaskFile'" }
  $taskText = [System.IO.File]::ReadAllText((Resolve-Path -LiteralPath $TaskFile).ProviderPath, [System.Text.Encoding]::UTF8)
} else {
  $taskText = $Task
}
if ([string]::IsNullOrWhiteSpace($taskText)) { Fail 'Task text is empty.' }

# ---------- 6. Per-task_id Codex call count guard (atomic registration before spawn) ----------
function Acquire-CodexGuardSlot([string]$guardDir, [string]$tid, [bool]$allowExtra, [string]$approval) {
  New-Item -ItemType Directory -Path $guardDir -Force | Out-Null
  $attempt1Lock = Join-Path $guardDir "$tid.attempt-1.lock"

  if (-not $allowExtra) {
    try {
      $fs = [System.IO.File]::Open($attempt1Lock, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
      $meta = ([pscustomobject]@{ ts = (Get-Date).ToUniversalTime().ToString('o'); task_id = $tid; attempt = 1; pid = $PID } | ConvertTo-Json -Compress)
      $bytes = [System.Text.Encoding]::UTF8.GetBytes($meta)
      $fs.Write($bytes, 0, $bytes.Length)
      $fs.Close()
      return 1
    } catch [System.IO.IOException] {
      Fail "Codex call limit reached for task_id '$tid' (default max 1). Pass -AllowAdditionalCall and -UserApprovalNote only after explicit user consent." 'codex_quota_limit_reached'
    }
  } else {
    if ([string]::IsNullOrWhiteSpace($approval)) {
      Fail 'Additional Codex call requires -UserApprovalNote after explicit user consent.' 'codex_quota_limit_reached'
    }
    for ($n = 2; $n -le 10; $n++) {
      $lockN = Join-Path $guardDir "$tid.attempt-$n.lock"
      try {
        $fs = [System.IO.File]::Open($lockN, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        $meta = ([pscustomobject]@{ ts = (Get-Date).ToUniversalTime().ToString('o'); task_id = $tid; attempt = $n; approval = $approval; pid = $PID } | ConvertTo-Json -Compress)
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($meta)
        $fs.Write($bytes, 0, $bytes.Length)
        $fs.Close()
        return $n
      } catch [System.IO.IOException] {
        continue
      }
    }
    Fail "Exceeded maximum safety cap of Codex attempts for task_id '$tid'." 'codex_quota_limit_reached'
  }
}

# ---------- 7. Locate codex.exe dynamically ----------
$codex = $null
if ($env:CODEX_EXE -and (Test-Path -LiteralPath $env:CODEX_EXE)) { $codex = $env:CODEX_EXE }
if (-not $codex) {
  $cmd = Get-Command codex.exe -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($cmd) { $codex = $cmd.Source }
}
if (-not $codex) {
  try {
    $pkg = Get-AppxPackage -Name OpenAI.Codex -ErrorAction Stop | Sort-Object Version -Descending | Select-Object -First 1
    if ($pkg) {
      $cand = Join-Path $pkg.InstallLocation 'app\resources\codex.exe'
      if (Test-Path -LiteralPath $cand) { $codex = $cand }
    }
  } catch { }
}
if (-not $codex) { Fail 'codex.exe not found (PATH / CODEX_EXE / Get-AppxPackage OpenAI.Codex).' 'spawn_error' }

# ---------- 8. Build mode-specific lean argv ----------
$argv = @(
  'exec',
  '--ephemeral',
  '--sandbox', $effectiveSandbox,
  '-C', $dir,
  '-m', $Model,
  '--json',
  '--disable', 'plugins',
  '--disable', 'apps',
  '--disable', 'sleep_tool',
  '-c', "model_reasoning_effort=`"$ReasoningEffort`"",
  '-c', 'mcp_servers.opencode_delegate.enabled=false',
  '-c', 'mcp_servers.node_repl.enabled=false',
  '-c', 'web_search="disabled"',
  '-c', 'notify=[]'
)
if ($Mode -eq 'Review') {
  $argv += @('--disable', 'shell_tool', '--disable', 'unified_exec')
}
if ($IgnoreUserConfig) { $argv += '--ignore-user-config' }
if ($SkipGitRepoCheck) { $argv += '--skip-git-repo-check' }
if ($schemaPath) { $argv += @('--output-schema', $schemaPath) }

$hasNonAsciiPath = ($dir -match '[^\x00-\x7F]')

if ($DryRun) {
  $existingLocks = @(Get-ChildItem -LiteralPath $CodexGuardDir -Filter "$TaskId.attempt-*.lock" -ErrorAction SilentlyContinue)
  if ($existingLocks.Count -gt 0 -and -not $AllowAdditionalCall) {
    Fail "Codex call limit reached for task_id '$TaskId' (default max 1)." 'codex_quota_limit_reached'
  }
  if ($AllowAdditionalCall -and [string]::IsNullOrWhiteSpace($UserApprovalNote)) {
    Fail 'Additional Codex call requires -UserApprovalNote after explicit user consent.' 'codex_quota_limit_reached'
  }
  [pscustomobject]@{
    ok                 = $true
    dry_run            = $true
    mode               = $Mode
    sandbox            = $effectiveSandbox
    directory          = $dir
    non_ascii_path     = $hasNonAsciiPath
    codex_exe          = $codex
    requested_model    = $Model
    reasoning_effort   = $ReasoningEffort
    ignore_user_config = [bool]$IgnoreUserConfig
    task_id            = $TaskId
    attempt_id         = [string]$AttemptId
    trigger_reason     = $TriggerReason
    argv               = ($argv + @('-o', '<last_message_path>', '-'))
  } | ConvertTo-Json -Depth 5
  exit 0
}

# Atomically claim guard slot BEFORE spawning Codex
$claimedAttempt = Acquire-CodexGuardSlot -guardDir $CodexGuardDir -tid $TaskId -allowExtra ([bool]$AllowAdditionalCall) -approval $UserApprovalNote
$effectiveAttempt = if ($AttemptId -gt $claimedAttempt) { $AttemptId } else { $claimedAttempt }

# ---------- 9. Prepare prompt header ----------
$headerLines = @(
  "[Dispatch Context]",
  "Mode: $Mode | Sandbox: $effectiveSandbox",
  "Target Directory (absolute): $dir"
)
if ($Mode -eq 'Review') {
  $headerLines += 'Rule: Shell is disabled for 1-turn review. Review the provided inline code directly; if critical context is missing, state what is missing instead of guessing.'
} elseif ($hasNonAsciiPath) {
  $headerLines += "Rule: Target path contains non-ASCII characters; Windows elevated sandbox may start shells in C:\. Always use full absolute paths under '$dir' (never relative .\ paths)."
} else {
  $headerLines += "Rule: Prefer full absolute paths under '$dir' and minimize tool turns. If context is insufficient, read only the specific referenced files or report what is missing."
}
$fullPrompt = ($headerLines -join "`n") + "`n`n" + $taskText

# ---------- 10. Run directories (sanitized summary persisted; no project_name, no raw errors) ----------
$sha = [System.Security.Cryptography.SHA256]::Create()
$projHash = -join ($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($dirNorm))[0..5] | ForEach-Object { $_.ToString('x2') })
$runId = (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
$runDir = Join-Path $toolRoot "runs\$projHash\$runId"
New-Item -ItemType Directory -Path $runDir -Force | Out-Null

$workDir = if ($SaveRawLogs) { $runDir } else {
  $td = Join-Path ([System.IO.Path]::GetTempPath()) ("cdx-run-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
  New-Item -ItemType Directory -Path $td -Force | Out-Null
  $td
}

$promptPath = Join-Path $workDir 'prompt.txt'
$eventsPath = Join-Path $workDir 'events.jsonl'
$stderrPath = Join-Path $workDir 'stderr.txt'
$lastPath   = Join-Path $workDir 'last_message.txt'
$utf8NoBom  = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($promptPath, $fullPrompt, $utf8NoBom)

$argv += @('-o', $lastPath, '-')
$argLine = ($argv | ForEach-Object { Quote-Arg $_ }) -join ' '

$startedIso = (Get-Date).ToUniversalTime().ToString('o')
$eventId = 'ev-' + (Get-Date -Format 'yyyyMMddHHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
$sw = [System.Diagnostics.Stopwatch]::StartNew()
$timedOut = $false
$exitCode = -1

try {
  $p = Start-Process -FilePath $codex -ArgumentList $argLine -WorkingDirectory $dir -NoNewWindow -PassThru `
    -RedirectStandardInput $promptPath -RedirectStandardOutput $eventsPath -RedirectStandardError $stderrPath
  $null = $p.Handle
  $exited = $p.WaitForExit($TimeoutSec * 1000)
  if (-not $exited) {
    $timedOut = $true
    try { & taskkill.exe /PID $p.Id /T /F 2>&1 | Out-Null } catch { }
    if (-not $p.WaitForExit(5000)) {
      try { $p.Kill() } catch { }
      $null = $p.WaitForExit(2000)
    }
    $exitCode = -1
  } else {
    $null = $p.WaitForExit(5000)
    $exitCode = $p.ExitCode
  }
  $sw.Stop()

  $threadId = $null
  $usage = $null
  $hasTurnError = $false
  $lastAgentMsg = $null
  $turnCompleted = $false
  $toolTurns = 0
  $actualModel = 'unknown'
  $modelEvidence = 'unverified_not_in_events'

  if (Test-Path -LiteralPath $eventsPath) {
    foreach ($line in [System.IO.File]::ReadAllLines($eventsPath, [System.Text.Encoding]::UTF8)) {
      if (-not $line.Trim().StartsWith('{')) { continue }
      try { $e = $line | ConvertFrom-Json } catch { continue }
      if ($e.model -and [string]$e.model) {
        $actualModel = [string]$e.model
        $modelEvidence = 'codex_event_stream'
      }
      switch ($e.type) {
        'thread.started' { $threadId = $e.thread_id }
        'turn.completed' { $turnCompleted = $true; $usage = $e.usage }
        'turn.failed'    { $hasTurnError = $true }
        'error'          { $hasTurnError = $true }
        'item.completed' {
          if ($e.item.type -eq 'agent_message') { $lastAgentMsg = $e.item.text }
          elseif ($e.item.type -eq 'tool_call') { $toolTurns++ }
        }
      }
    }
  }

  $final = if (Test-Path -LiteralPath $lastPath) {
    [System.IO.File]::ReadAllText($lastPath, [System.Text.Encoding]::UTF8)
  } else {
    $lastAgentMsg
  }
  if ($final -and $final.Length -gt $MaxMessageChars) {
    $final = $final.Substring(0, $MaxMessageChars) + "`n...[truncated]"
  }

  # P0-2: Independently validate presence of every usage field (never coerce missing to 0)
  function Get-NullableLongProp($obj, [string]$propName) {
    if ($null -eq $obj) { return $null }
    $p = $obj.PSObject.Properties[$propName]
    if ($null -eq $p -or $null -eq $p.Value) { return $null }
    try { return [long]$p.Value } catch { return $null }
  }

  $totalIn    = Get-NullableLongProp $usage 'input_tokens'
  $cachedIn   = Get-NullableLongProp $usage 'cached_input_tokens'
  $outTok     = Get-NullableLongProp $usage 'output_tokens'
  $reasonTok  = Get-NullableLongProp $usage 'reasoning_output_tokens'
  $uncachedIn = if ($null -ne $totalIn -and $null -ne $cachedIn) { [math]::Max(0, $totalIn - $cachedIn) } else { $null }
  $weighted   = if ($null -ne $uncachedIn -and $null -ne $cachedIn -and $null -ne $outTok) {
    [math]::Round($uncachedIn + $cachedIn * 0.1 + $outTok * 4, 0)
  } else {
    $null
  }
  $usageSource = if ($null -ne $usage) { 'codex_turn_completed_event' } else { 'unknown' }

  $durS = [math]::Round($sw.Elapsed.TotalSeconds, 1)
  $ok   = ($exitCode -eq 0 -and $turnCompleted -and -not $timedOut -and -not $hasTurnError)

  $errorCode = 'none'
  if ($timedOut) { $errorCode = 'timeout' }
  elseif ($hasTurnError) { $errorCode = 'turn_failed' }
  elseif (-not $ok) { $errorCode = 'process_failed' }

  # Sanitized summary (NO project_name, NO raw prompt/code, NO raw error text)
  $sanitizedSummary = [ordered]@{
    event_id              = $eventId
    ts                    = $startedIso
    ok                    = $ok
    exit_code             = $exitCode
    timed_out             = $timedOut
    turn_completed        = $turnCompleted
    task_id               = $TaskId
    subtask_id            = $SubtaskId
    attempt_id            = [string]$effectiveAttempt
    trigger_reason        = $TriggerReason
    mode                  = $Mode
    sandbox               = $effectiveSandbox
    ignore_user_config    = [bool]$IgnoreUserConfig
    project_hash          = $projHash
    non_ascii_path        = $hasNonAsciiPath
    requested_model       = $Model
    actual_model          = $actualModel
    model_evidence        = $modelEvidence
    reasoning_effort      = $ReasoningEffort
    thread_id             = $threadId
    duration_s            = $durS
    tool_turns            = $toolTurns
    total_input_tokens    = $totalIn
    uncached_input_tokens = $uncachedIn
    cached_input_tokens   = $cachedIn
    output_tokens         = $outTok
    reasoning_tokens      = $reasonTok
    weighted_tokens       = $weighted
    usage_source          = $usageSource
    cost_amount           = $null
    cost_currency         = 'unknown'
    cost_unit             = 'chatgpt_subscription_quota'
    cost_source           = 'subscription_not_billed_per_token'
    raw_logs_saved        = [bool]$SaveRawLogs
    error_code            = $errorCode
  }
  [System.IO.File]::WriteAllText((Join-Path $runDir 'summary.json'), ($sanitizedSummary | ConvertTo-Json -Depth 5), $utf8NoBom)

  # Sanitized ledger append (NO project_name, NO raw error text)
  $ledgerRec = [ordered]@{
    event_id              = $eventId
    ts                    = $startedIso
    task_id               = $TaskId
    subtask_id            = $SubtaskId
    attempt_id            = [string]$effectiveAttempt
    project_hash          = $projHash
    executor              = 'codex'
    mode                  = $Mode
    trigger_reason        = $TriggerReason
    ok                    = $ok
    verification_status   = $(if ($ok) { 'completed' } else { 'failed' })
    requested_model       = $Model
    actual_model          = $actualModel
    model_evidence        = $modelEvidence
    total_input_tokens    = $totalIn
    uncached_input_tokens = $uncachedIn
    cached_input_tokens   = $cachedIn
    output_tokens         = $outTok
    reasoning_tokens      = $reasonTok
    weighted_tokens       = $weighted
    usage_source          = $usageSource
    tool_turns            = $toolTurns
    duration_s            = $durS
    cost_amount           = $null
    cost_currency         = 'unknown'
    cost_unit             = 'chatgpt_subscription_quota'
    cost_source           = 'subscription_not_billed_per_token'
    rework                = ($effectiveAttempt -gt 1)
    accepted              = $null
    error_code            = $errorCode
  }
  $ledgerDir = Split-Path $LedgerPath -Parent
  if ($ledgerDir) { New-Item -ItemType Directory -Path $ledgerDir -Force | Out-Null }
  [System.IO.File]::AppendAllText($LedgerPath, (($ledgerRec | ConvertTo-Json -Compress) + "`n"), $utf8NoBom)

  $response = [ordered]@{
    ok                    = $ok
    error_code            = $errorCode
    event_id              = $eventId
    exit_code             = $exitCode
    timed_out             = $timedOut
    turn_completed        = $turnCompleted
    task_id               = $TaskId
    attempt_id            = [string]$effectiveAttempt
    trigger_reason        = $TriggerReason
    mode                  = $Mode
    sandbox               = $effectiveSandbox
    directory             = $dir
    requested_model       = $Model
    actual_model          = $actualModel
    model_evidence        = $modelEvidence
    reasoning_effort      = $ReasoningEffort
    thread_id             = $threadId
    duration_s            = $durS
    tool_turns            = $toolTurns
    usage                 = [ordered]@{
      total_input_tokens    = $totalIn
      uncached_input_tokens = $uncachedIn
      cached_input_tokens   = $cachedIn
      output_tokens         = $outTok
      reasoning_tokens      = $reasonTok
      weighted_tokens       = $weighted
      usage_source          = $usageSource
    }
    run_dir               = $runDir
    final_message         = $final
  }
  $response | ConvertTo-Json -Depth 5
  if ($ok) { exit 0 } else { exit 1 }
} finally {
  if (-not $SaveRawLogs -and (Test-Path -LiteralPath $workDir)) {
    Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction SilentlyContinue
  }
}
