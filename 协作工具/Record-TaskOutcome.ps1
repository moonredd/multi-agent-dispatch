<#
.SYNOPSIS
  Record a zero-delegation task, first-pass acceptance event, or final acceptance outcome
  into metrics\ledger.jsonl.
  Strictly sanitized: no project_name, no free-text Notes, safe IDs only, null for unknown usage.
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][string]$TaskId,
  [Parameter(Mandatory = $true)][string]$ProjectDirectory,
  [string]$SubtaskId = 'default',
  [ValidateSet('antigravity-local', 'outcome-update', 'first-pass-check')][string]$RecordType = 'outcome-update',
  [ValidateSet('accepted', 'rejected', 'aborted', 'cancelled_before_acceptance')][string]$Outcome = 'accepted',
  [ValidateSet('unspecified', 'passed', 'failed', 'cancelled_before_acceptance')][string]$FirstPassStatus = 'unspecified',
  [ValidateSet('unspecified', 'S', 'M', 'L', 'XL')][string]$TaskTier = 'unspecified',
  [ValidateSet('unspecified', 'low', 'medium', 'high')][string]$RiskLevel = 'unspecified',
  [ValidateRange(0, 99)][int]$ReworkCount = 0,
  [Nullable[double]]$DurationSec = $null,
  [ValidateSet('local-direct', 'delegated-final', 'fast-path-high-risk', 'post-deepseek-rework', 'independent-review', 'user-requested', 'other')][string]$TriggerReason = 'local-direct',
  [ValidateSet('none', 'verified_ok', 'tests_failed', 'diff_rejected', 'timeout_aborted', 'user_cancelled', 'unverified_blocked', 'model_mismatch', 'directory_mismatch', 'other')][string]$ReasonCode = 'none',
  [string]$EventId,
  [string]$LedgerPath
)

$ErrorActionPreference = 'Stop'
if (-not $LedgerPath) { $LedgerPath = Join-Path $PSScriptRoot 'metrics\ledger.jsonl' }

if ($TaskId -notmatch '^[A-Za-z0-9._-]{1,64}$') {
  throw "TaskId must match ^[A-Za-z0-9._-]{1,64}$ (no prose or sensitive text)."
}
if ($SubtaskId -notmatch '^[A-Za-z0-9._-]{1,32}$') {
  throw "SubtaskId must match ^[A-Za-z0-9._-]{1,32}$."
}
if ($EventId -and $EventId -notmatch '^[A-Za-z0-9._-]{1,64}$') {
  throw "EventId must match ^[A-Za-z0-9._-]{1,64}$."
}
if (-not $EventId) {
  $EventId = 'ev-' + (Get-Date -Format 'yyyyMMddHHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
}

$full = [System.IO.Path]::GetFullPath($ProjectDirectory)
$norm = if ($full -match '^[A-Za-z]:\\*$') { $full.Substring(0, 2).ToLowerInvariant() + '\' } else { $full.TrimEnd('\').ToLowerInvariant() }
$sha = [System.Security.Cryptography.SHA256]::Create()
$projHash = -join ($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($norm))[0..5] | ForEach-Object { $_.ToString('x2') })

$RiskLevel = $RiskLevel.ToLowerInvariant()
$TaskTier = if ($TaskTier -ieq 'unspecified') { 'unspecified' } else { $TaskTier.ToUpperInvariant() }
$Outcome = $Outcome.ToLowerInvariant()
$FirstPassStatus = $FirstPassStatus.ToLowerInvariant()

$errCode = if ($Outcome -eq 'accepted') { 'none' } elseif ($ReasonCode -ne 'none') { $ReasonCode } else { 'other' }
$durVal = if ($null -ne $DurationSec) { [math]::Round([double]$DurationSec, 1) } else { $null }

$effFirstPass = $FirstPassStatus
if ($RecordType -eq 'first-pass-check' -and $effFirstPass -eq 'unspecified') {
  if ($Outcome -eq 'accepted') { $effFirstPass = 'passed' }
  elseif ($Outcome -eq 'cancelled_before_acceptance') { $effFirstPass = 'cancelled_before_acceptance' }
  else { $effFirstPass = 'failed' }
} elseif ($Outcome -eq 'cancelled_before_acceptance' -and $effFirstPass -eq 'unspecified') {
  $effFirstPass = 'cancelled_before_acceptance'
}

$acceptedVal = if ($RecordType -eq 'first-pass-check') { $null } elseif ($Outcome -eq 'accepted') { $true } else { $false }
$attemptLabel = if ($RecordType -eq 'first-pass-check') { 'first-pass' } else { 'final' }

$rec = [ordered]@{
  event_id              = $EventId
  ts                    = (Get-Date).ToUniversalTime().ToString('o')
  task_id               = $TaskId
  subtask_id            = $SubtaskId
  attempt_id            = $attemptLabel
  project_hash          = $projHash
  executor              = $RecordType
  mode                  = $RecordType
  trigger_reason        = $TriggerReason
  ok                    = ($Outcome -eq 'accepted')
  verification_status   = $(if ($Outcome -eq 'accepted') { 'verified' } else { 'failed' })
  requested_model       = $(if ($RecordType -eq 'antigravity-local') { 'antigravity-host' } else { 'n/a' })
  actual_model          = $(if ($RecordType -eq 'antigravity-local') { 'antigravity-host' } else { 'n/a' })
  model_evidence        = 'host_recorded'
  uncached_input_tokens = $null
  cached_input_tokens   = $null
  output_tokens         = $null
  reasoning_tokens      = $null
  weighted_tokens       = $null
  usage_source          = 'not_applicable'
  tool_turns            = $null
  duration_s            = $durVal
  cost_amount           = $null
  cost_currency         = 'unknown'
  cost_unit             = 'not_applicable'
  cost_source           = 'not_applicable'
  rework                = ($ReworkCount -gt 0)
  rework_count          = $ReworkCount
  accepted              = $acceptedVal
  outcome               = $Outcome
  first_pass_status     = $effFirstPass
  task_tier             = $TaskTier
  risk_level            = $RiskLevel
  reason_code           = $ReasonCode
  error_code            = $errCode
}

$dir = Split-Path $LedgerPath -Parent
if ($dir) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
[System.IO.File]::AppendAllText($LedgerPath, (($rec | ConvertTo-Json -Compress) + "`n"), (New-Object System.Text.UTF8Encoding($false)))
$rec | ConvertTo-Json -Compress
