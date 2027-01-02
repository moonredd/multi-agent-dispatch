<#
.SYNOPSIS
  Independent fallback CLI launcher locked to deepseek/deepseek-v4-pro.
  Enforces authorized roots, drive-root/config isolation, bounded timeout + cleanup,
  independent short session-export timeout, strict model + session_directory verification,
  and sanitized structured metrics.
  Does NOT modify F:\Codex\Projects\OpenCode-DeepSeek\OpenCode.ps1 or any original config.
  ASCII-only for Windows PowerShell 5.1 safety.
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][string]$WorkingDirectory,
  [string]$Task,
  [string]$TaskFile,
  [string]$Model = 'deepseek/deepseek-v4-pro',
  [string]$Agent = 'build',
  [string]$TaskId,
  [string]$SubtaskId = 'default',
  [ValidateRange(1, 99)][int]$AttemptId = 1,
  [ValidatePattern('^[A-Za-z0-9_-]+$')][string]$RunName = ('oc-pro-' + (Get-Date -Format 'yyyyMMdd-HHmmss')),
  [ValidateRange(2, 1800)][int]$TimeoutSec = 300,
  [ValidateRange(2, 60)][int]$SessionExportTimeoutSec = 8,
  [string]$LedgerPath,
  [string]$AllowedRootsFile,
  [switch]$SaveRawLogs,
  [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$lockedModel = 'deepseek/deepseek-v4-pro'
$ocRoot = 'F:\Codex\Projects\OpenCode-DeepSeek'
$toolRoot = $PSScriptRoot
if (-not $LedgerPath) { $LedgerPath = Join-Path $toolRoot 'metrics\ledger.jsonl' }
if (-not $AllowedRootsFile) {
  $AllowedRootsFile = if ($env:MULTI_AGENT_ALLOWED_ROOTS_FILE) { $env:MULTI_AGENT_ALLOWED_ROOTS_FILE } else { Join-Path $toolRoot 'allowed-roots.json' }
}

function Fail([string]$msg, [string]$code = 'validation_rejected') {
  [pscustomobject]@{
    ok                  = $false
    verification_status = 'failed'
    auto_accept_allowed = $false
    auto_retry_allowed  = $false
    error_code          = $code
    requested_model     = $lockedModel
    actual_model        = 'none'
    error               = $msg
  } | ConvertTo-Json -Compress
  exit 2
}

Add-Type -TypeDefinition @"
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

public static class WinPathResolverOc {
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

function Invoke-BoundedProcess([string]$exe, [string[]]$argArr, [string]$cwd, [string]$stdoutFile, [string]$stderrFile, [int]$timeoutSec) {
  $argLine = ($argArr | ForEach-Object { Quote-Arg $_ }) -join ' '
  $p = Start-Process -FilePath $exe -ArgumentList $argLine -WorkingDirectory $cwd -NoNewWindow -PassThru `
    -RedirectStandardOutput $stdoutFile -RedirectStandardError $stderrFile
  $null = $p.Handle
  $exited = $p.WaitForExit($timeoutSec * 1000)
  if (-not $exited) {
    try { & taskkill.exe /PID $p.Id /T /F 2>&1 | Out-Null } catch { }
    if (-not $p.WaitForExit(5000)) {
      try { $p.Kill() } catch { }
      $null = $p.WaitForExit(2000)
    }
    return [pscustomobject]@{ timed_out = $true; exit_code = -1 }
  }
  $null = $p.WaitForExit(5000)
  return [pscustomobject]@{ timed_out = $false; exit_code = $p.ExitCode }
}

# 1. Hard model lock & safe ID check
if ($Model -ne $lockedModel) {
  Fail "Model '$Model' is rejected. Only '$lockedModel' is permitted."
}
if ($TaskId) {
  if ($TaskId -notmatch '^[A-Za-z0-9._-]{1,64}$') {
    Fail "TaskId must match ^[A-Za-z0-9._-]{1,64}$ (no prose or sensitive text)."
  }
} else {
  $TaskId = 'ocpro-' + (Get-Date -Format 'yyyyMMddHHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 6)
}
if ($SubtaskId -notmatch '^[A-Za-z0-9._-]{1,32}$') {
  Fail "SubtaskId must match ^[A-Za-z0-9._-]{1,32}$."
}

# 2. Strict full absolute physical directory + authorized roots validation
if (-not (Test-FullWinAbsPath $WorkingDirectory)) {
  Fail "WorkingDirectory must be a full Windows absolute path (e.g. F:\Codex\Projects\proj): '$WorkingDirectory'"
}
if ((Test-DriveRoot $WorkingDirectory) -or (Test-DriveRoot ([System.IO.Path]::GetFullPath($WorkingDirectory)))) {
  Fail "Drive root directory is forbidden: '$WorkingDirectory'"
}
if (-not (Test-Path -LiteralPath $WorkingDirectory -PathType Container)) {
  Fail "WorkingDirectory does not exist: '$WorkingDirectory'"
}
$physDir = [WinPathResolverOc]::GetPhysicalPath($WorkingDirectory)
if (Test-DriveRoot $physDir) { Fail "Resolved drive root is forbidden: '$physDir'" }
$dir = $physDir.TrimEnd('\')
$dirNorm = Norm-WinPath $dir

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
  (Norm-WinPath $ocRoot),
  (Norm-WinPath "$env:USERPROFILE\.gemini"),
  (Norm-WinPath "$env:USERPROFILE\.codex"),
  (Norm-WinPath $env:SystemRoot),
  (Norm-WinPath 'C:\Program Files'),
  (Norm-WinPath 'C:\Program Files (x86)'),
  (Norm-WinPath 'C:\ProgramData')
)
foreach ($ex in $forbiddenExact) {
  if ($dirNorm -eq $ex) { Fail "Refusing to run in forbidden root/collection directory: '$dir'" }
}
foreach ($tr in $forbiddenTrees) {
  if (Test-IsInside $dirNorm $tr) { Fail "Refusing to run inside forbidden path '$tr': '$dir'" }
}

if ($policyAllowed.Count -eq 0) { Fail 'allowed_roots policy is empty.' }
$inAllowed = $false
foreach ($ar in $policyAllowed) {
  if (-not (Test-FullWinAbsPath $ar) -or (Test-DriveRoot $ar)) { continue }
  $arPhys = if (Test-Path -LiteralPath $ar -PathType Container) { [WinPathResolverOc]::GetPhysicalPath($ar) } else { [System.IO.Path]::GetFullPath($ar) }
  $arNorm = Norm-WinPath $arPhys
  if ((Test-IsInside $dirNorm $arNorm) -and ($dirNorm -ne $arNorm)) {
    $inAllowed = $true
    break
  }
}
if (-not $inAllowed) {
  Fail "WorkingDirectory '$dir' is outside authorized project roots (see allowed-roots.json)."
}

# 3. Task validation
if ([bool]$Task -eq [bool]$TaskFile) { Fail 'Specify exactly one of -Task or -TaskFile.' }
if ($TaskFile) {
  if (-not (Test-FullWinAbsPath $TaskFile)) { Fail "TaskFile must be a full Windows absolute path: '$TaskFile'" }
  if (-not (Test-Path -LiteralPath $TaskFile -PathType Leaf)) { Fail "TaskFile not found: '$TaskFile'" }
  $taskText = [System.IO.File]::ReadAllText((Resolve-Path -LiteralPath $TaskFile).ProviderPath, [System.Text.Encoding]::UTF8)
} else {
  $taskText = $Task
}
if ([string]::IsNullOrWhiteSpace($taskText)) { Fail 'Task text is empty.' }

$ocExe = if ($env:OPENCODE_EXE -and (Test-Path -LiteralPath $env:OPENCODE_EXE -PathType Leaf)) { $env:OPENCODE_EXE } else { Join-Path $ocRoot 'bin\opencode.exe' }
if (-not (Test-Path -LiteralPath $ocExe -PathType Leaf)) { Fail "opencode.exe not found: $ocExe" 'spawn_error' }

$argv = @('run', '--standalone', '--format', 'json', '--model', $lockedModel, '--agent', $Agent, '--title', $RunName)

if ($DryRun) {
  [pscustomobject]@{
    ok                         = $true
    dry_run                    = $true
    task_id                    = $TaskId
    attempt_id                 = [string]$AttemptId
    requested_model            = $lockedModel
    directory                  = $dir
    opencode_exe               = $ocExe
    timeout_sec                = $TimeoutSec
    session_export_timeout_sec = $SessionExportTimeoutSec
    args_preview               = ($argv + '<task>')
  } | ConvertTo-Json -Depth 4
  exit 0
}

# 4. Run with bounded timeout + saved/restored environment
$envNames = @('XDG_CONFIG_HOME','XDG_DATA_HOME','XDG_CACHE_HOME','XDG_STATE_HOME','OPENCODE_DB','TEMP','TMP','DEEPSEEK_API_KEY')
$savedEnv = @{}
foreach ($n in $envNames) { $savedEnv[$n] = [Environment]::GetEnvironmentVariable($n, 'Process') }

$tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ("oc-pro-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
$evPath = Join-Path $tmpDir 'events.jsonl'
$errPath = Join-Path $tmpDir 'stderr.txt'
$expOutPath = Join-Path $tmpDir 'export.json'
$expErrPath = Join-Path $tmpDir 'export.stderr.txt'
$startedIso = (Get-Date).ToUniversalTime().ToString('o')
$eventId = 'ev-' + (Get-Date -Format 'yyyyMMddHHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

$proConfigDir = Join-Path $toolRoot 'deepseek-mcp\opencode-config'
$configuredBuildSteps = 20
$proConfigFile = Join-Path $proConfigDir 'opencode\opencode.json'
if (Test-Path -LiteralPath $proConfigFile -PathType Leaf) {
  try {
    $proCfgObj = Get-Content -LiteralPath $proConfigFile -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($proCfgObj.agents.build.steps) { $configuredBuildSteps = [int]$proCfgObj.agents.build.steps }
  } catch { }
}

try {
  if (-not $env:OPENCODE_EXE) {
    . (Join-Path $ocRoot 'Set-OpenCodeEnvironment.ps1') -WithKey
    if (Test-Path -LiteralPath $proConfigDir -PathType Container) {
      $env:XDG_CONFIG_HOME = $proConfigDir
    }
  }
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  $procRes = Invoke-BoundedProcess -exe $ocExe -argArr ($argv + @($taskText)) -cwd $dir -stdoutFile $evPath -stderrFile $errPath -timeoutSec $TimeoutSec
  $sw.Stop()
  $timedOut = $procRes.timed_out
  $exitCode = $procRes.exit_code

  $events = @()
  if (Test-Path -LiteralPath $evPath) {
    foreach ($ln in [System.IO.File]::ReadAllLines($evPath, [System.Text.Encoding]::UTF8)) {
      if (-not $ln.Trim().StartsWith('{')) { continue }
      try { $events += ($ln | ConvertFrom-Json) } catch { }
    }
  }
  $sessionId = ($events | Where-Object { $_.sessionID } | Select-Object -First 1).sessionID
  $textParts = @($events | Where-Object { $_.type -eq 'text' -and $_.part.text } | ForEach-Object { $_.part.text })
  $finalText = if ($textParts.Count -gt 0) { $textParts[$textParts.Count - 1].Trim() } else { '' }
  # P0-2: Independently check presence of every usage field across step_finish events (never coerce missing to 0)
  function Get-StrictNumericProp($obj, [string]$propName) {
    if ($null -eq $obj) { return $null }
    $p = $obj.PSObject.Properties[$propName]
    if ($null -eq $p -or $null -eq $p.Value) { return $null }
    try { return [double]$p.Value } catch { return $null }
  }
  function Sum-StrictStepField([object[]]$stepList, [scriptblock]$getter, [bool]$asLong = $true) {
    if ($stepList.Count -eq 0) { return $null }
    [double]$sum = 0
    foreach ($st in $stepList) {
      $val = & $getter $st
      if ($null -eq $val) { return $null }
      $sum += [double]$val
    }
    if ($asLong) { return [long]$sum }
    return [double]$sum
  }

  $steps = @($events | Where-Object { $_.type -eq 'step_finish' })
  $uncachedIn = Sum-StrictStepField $steps { param($s) Get-StrictNumericProp $s.part.tokens 'input' } $true
  $cachedIn   = Sum-StrictStepField $steps { param($s) Get-StrictNumericProp $s.part.tokens.cache 'read' } $true
  $outTok     = Sum-StrictStepField $steps { param($s) Get-StrictNumericProp $s.part.tokens 'output' } $true
  $reasonTok  = Sum-StrictStepField $steps { param($s) Get-StrictNumericProp $s.part.tokens 'reasoning' } $true
  $costAmt    = Sum-StrictStepField $steps { param($s) Get-StrictNumericProp $s.part 'cost' } $false
  $usageSource = if ($steps.Count -gt 0) { 'opencode_events_jsonl' } else { 'unknown' }
  $costSource  = if ($null -ne $costAmt) { 'opencode_events_jsonl' } else { 'unknown' }
  $toolCount   = @($events | Where-Object { $_.type -eq 'tool_use' }).Count

  # Verify actual model AND canonical session_directory with independent short timeout
  $actualModel = 'unknown'
  $evidence = 'unverified_no_session_id'
  $rawSessionDir = $null
  $canonSessionDir = $null
  $assistantTurns = $null
  $lengthTruncations = $null
  $hitStepLimit = $false

  if ($sessionId -and -not $timedOut) {
    # Strip DEEPSEEK_API_KEY during read-only session export so --standalone can never spend quota auto-resuming old sessions
    [Environment]::SetEnvironmentVariable('DEEPSEEK_API_KEY', $null, 'Process')
    $expRes = Invoke-BoundedProcess -exe $ocExe -argArr @('session', 'export', '--standalone', $sessionId) -cwd $dir -stdoutFile $expOutPath -stderrFile $expErrPath -timeoutSec $SessionExportTimeoutSec
    if ($expRes.timed_out) {
      $evidence = 'unverified_export_timeout'
    } elseif ($expRes.exit_code -eq 0 -and (Test-Path -LiteralPath $expOutPath)) {
      try {
        $exp = [System.IO.File]::ReadAllText($expOutPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        $rawSessionDir = if ($exp.info.location.directory) { [string]$exp.info.location.directory } else { $null }
        # Backfill missing fields from raw session export if present
        if ($null -eq $uncachedIn) { $v = Get-StrictNumericProp $exp.info.tokens 'input'; if ($null -ne $v) { $uncachedIn = [long]$v; $usageSource = 'opencode_session_export' } }
        if ($null -eq $cachedIn)   { $v = Get-StrictNumericProp $exp.info.tokens.cache 'read'; if ($null -ne $v) { $cachedIn = [long]$v; $usageSource = 'opencode_session_export' } }
        if ($null -eq $outTok)     { $v = Get-StrictNumericProp $exp.info.tokens 'output'; if ($null -ne $v) { $outTok = [long]$v; $usageSource = 'opencode_session_export' } }
        if ($null -eq $reasonTok)  { $v = Get-StrictNumericProp $exp.info.tokens 'reasoning'; if ($null -ne $v) { $reasonTok = [long]$v; $usageSource = 'opencode_session_export' } }
        if ($null -eq $costAmt)    { $v = Get-StrictNumericProp $exp.info 'cost'; if ($null -ne $v) { $costAmt = [double]$v; $costSource = 'opencode_session_export' } }

        $models = New-Object System.Collections.Generic.HashSet[string]
        if ($exp.info.model.providerID -and $exp.info.model.id) {
          [void]$models.Add("$($exp.info.model.providerID)/$($exp.info.model.id)")
        }
        $asstCount = 0
        $lenCount = 0
        foreach ($m in @($exp.messages)) {
          if ($m.type -eq 'assistant') {
            $asstCount++
            if ($m.finish -eq 'length') { $lenCount++ }
            if ($m.model.providerID -and $m.model.id) {
              [void]$models.Add("$($m.model.providerID)/$($m.model.id)")
            }
          }
        }
        $assistantTurns = $asstCount
        $lengthTruncations = $lenCount
        $hitStepLimit = ($configuredBuildSteps -gt 0 -and $asstCount -ge $configuredBuildSteps)
        if ($models.Count -gt 0) {
          $actualModel = ($models -join ',')
          $evidence = 'opencode_session_export'
        } else {
          $evidence = 'unverified_no_model_in_export'
        }
      } catch {
        $evidence = 'unverified_export_parse_error'
      }
    } else {
      $evidence = 'unverified_export_failed'
    }
  }

  $weighted = if ($null -ne $uncachedIn -and $null -ne $cachedIn -and $null -ne $outTok) {
    [math]::Round($uncachedIn + $cachedIn * 0.1 + $outTok * 4, 0)
  } else {
    $null
  }
  $costCurrency = if ($null -ne $costAmt) { 'unconfirmed_provider_unit' } else { 'unknown' }

  # Unified 3-state verification (matches validator.mjs)
  $verStatus = 'verified'
  $errorCode = 'none'
  $autoAccept = $true

  if ($actualModel -ne 'unknown' -and $actualModel -ne $lockedModel) {
    $verStatus = 'failed'; $errorCode = 'model_mismatch'; $autoAccept = $false
  } elseif ($rawSessionDir) {
    if (-not (Test-FullWinAbsPath $rawSessionDir) -or (Test-DriveRoot $rawSessionDir)) {
      $verStatus = 'failed'; $errorCode = 'directory_mismatch'; $autoAccept = $false
    } else {
      $canonSessionDir = if (Test-Path -LiteralPath $rawSessionDir) { ([WinPathResolverOc]::GetPhysicalPath($rawSessionDir)).TrimEnd('\') } else { ([System.IO.Path]::GetFullPath($rawSessionDir)).TrimEnd('\') }
      if ((Norm-WinPath $canonSessionDir) -ne $dirNorm) {
        $verStatus = 'failed'; $errorCode = 'directory_mismatch'; $autoAccept = $false
      }
    }
  }

  if ($verStatus -eq 'verified') {
    if ($actualModel -eq 'unknown') {
      $verStatus = 'unverified'; $errorCode = 'model_unverified'; $autoAccept = $false
    } elseif (-not $canonSessionDir) {
      $verStatus = 'unverified'; $errorCode = 'directory_unverified'; $autoAccept = $false
    }
  }

  $execOk = (-not $timedOut -and $exitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($finalText))
  if ($timedOut) { $errorCode = 'timeout'; $verStatus = 'failed'; $autoAccept = $false }
  elseif (-not $execOk -and $errorCode -eq 'none') { $errorCode = 'process_failed'; $verStatus = 'failed'; $autoAccept = $false }

  $ok = ($execOk -and $verStatus -eq 'verified')

  if ($SaveRawLogs) {
    $rawDir = Join-Path $toolRoot "logs\opencode-pro\$RunName"
    New-Item -ItemType Directory -Path $rawDir -Force | Out-Null
    if (Test-Path -LiteralPath $evPath) { Copy-Item -LiteralPath $evPath -Destination (Join-Path $rawDir 'events.jsonl') -Force }
    if (Test-Path -LiteralPath $errPath) { Copy-Item -LiteralPath $errPath -Destination (Join-Path $rawDir 'stderr.txt') -Force }
  }

  $sha = [System.Security.Cryptography.SHA256]::Create()
  $projHash = -join ($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($dirNorm))[0..5] | ForEach-Object { $_.ToString('x2') })
  $durS = [math]::Round($sw.Elapsed.TotalSeconds, 1)

  # Sanitized ledger record (NO project_name, NO raw error text)
  $ledgerRec = [ordered]@{
    event_id              = $eventId
    ts                    = $startedIso
    task_id               = $TaskId
    subtask_id            = $SubtaskId
    attempt_id            = [string]$AttemptId
    project_hash          = $projHash
    executor              = 'deepseek-v4-pro-cli'
    mode                  = 'fallback-cli'
    trigger_reason        = 'fallback-direct'
    ok                    = $ok
    verification_status   = $verStatus
    requested_model       = $lockedModel
    actual_model          = $actualModel
    model_evidence        = $evidence
    uncached_input_tokens = $uncachedIn
    cached_input_tokens   = $cachedIn
    output_tokens         = $outTok
    reasoning_tokens      = $reasonTok
    weighted_tokens       = $weighted
    usage_source          = $usageSource
    tool_turns            = $toolCount
    assistant_turns       = $assistantTurns
    length_truncations    = $lengthTruncations
    hit_step_limit        = $hitStepLimit
    duration_s            = $durS
    cost_amount           = $costAmt
    cost_currency         = $costCurrency
    cost_unit             = 'opencode_reported_cost'
    cost_source           = $costSource
    rework                = ($AttemptId -gt 1)
    accepted              = $null
    error_code            = $errorCode
  }
  $ledgerDir = Split-Path $LedgerPath -Parent
  if ($ledgerDir) { New-Item -ItemType Directory -Path $ledgerDir -Force | Out-Null }
  [System.IO.File]::AppendAllText($LedgerPath, (($ledgerRec | ConvertTo-Json -Compress) + "`n"), $utf8NoBom)

  $outObj = [ordered]@{
    ok                  = $ok
    execution_ok        = $execOk
    verification_status = $verStatus
    auto_accept_allowed = ($ok -and $autoAccept)
    auto_retry_allowed  = $false
    error_code          = $errorCode
    event_id            = $eventId
    task_id             = $TaskId
    subtask_id          = $SubtaskId
    attempt_id          = [string]$AttemptId
    requested_model     = $lockedModel
    actual_model        = $actualModel
    model_evidence      = $evidence
    directory           = $dir
    session_directory   = $canonSessionDir
    session_id          = $sessionId
    exit_code           = $exitCode
    timed_out           = $timedOut
    duration_s          = $durS
    usage               = [ordered]@{
      uncached_input_tokens = $uncachedIn
      cached_input_tokens   = $cachedIn
      output_tokens         = $outTok
      reasoning_tokens      = $reasonTok
      weighted_tokens       = $weighted
      usage_source          = $usageSource
      cost_amount           = $costAmt
      cost_currency         = $costCurrency
      cost_unit             = 'opencode_reported_cost'
      cost_source           = $costSource
    }
    tool_turns          = $toolCount
    assistant_turns     = $assistantTurns
    length_truncations  = $lengthTruncations
    hit_step_limit      = $hitStepLimit
    result              = $finalText
  }
  $outObj | ConvertTo-Json -Depth 5
  if ($ok) { exit 0 } else { exit 1 }
} finally {
  foreach ($n in $envNames) { [Environment]::SetEnvironmentVariable($n, $savedEnv[$n], 'Process') }
  Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
}
