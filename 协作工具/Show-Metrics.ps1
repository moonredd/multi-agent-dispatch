<#
.SYNOPSIS
  Summarize sanitized multi-agent metrics from metrics\ledger.jsonl (V3.0).
  - P0-1: Exact DeepSeek first-pass acceptance rate = first-pass passed / all DeepSeek tasks with clear first-pass outcome
          (includes final failures, rework-then-pass, escalated-to-Codex in denominator; excludes pending & cancelled_before_acceptance;
          supports parallel independent subtasks via subtask_id without mislabeling them as rework).
  - P0-2: Independent null-preserving usage aggregation; distinguishes known_subtotal vs complete_total when unknown records exist;
          preserves explicit DeepSeek cost currency/unit/source labels.
#>
[CmdletBinding()]
param(
  [string]$LedgerPath,
  [switch]$AsJson
)

$ErrorActionPreference = 'Stop'
if (-not $LedgerPath) { $LedgerPath = Join-Path $PSScriptRoot 'metrics\ledger.jsonl' }

if (-not (Test-Path -LiteralPath $LedgerPath -PathType Leaf)) {
  $empty = [ordered]@{ total_raw_records = 0; deduplicated_records = 0; total_tasks = 0; note = 'No ledger entries yet.' }
  $empty | ConvertTo-Json -Depth 4
  exit 0
}

function Sum-NullableLong([object[]]$vals) {
  $known = @($vals | Where-Object { $null -ne $_ })
  if ($known.Count -eq 0) { return $null }
  [long]$acc = 0
  foreach ($v in $known) { $acc += [long]$v }
  return $acc
}

function Sum-NullableDouble([object[]]$vals, [int]$digits = 6) {
  $known = @($vals | Where-Object { $null -ne $_ })
  if ($known.Count -eq 0) { return $null }
  [double]$acc = 0
  foreach ($v in $known) { $acc += [double]$v }
  return [math]::Round($acc, $digits)
}

function Get-Prop($row, [string]$name) {
  if ($null -eq $row) { return $null }
  $p = $row.PSObject.Properties[$name]
  if ($null -eq $p) { return $null }
  return $p.Value
}

function Get-CostAmount($row) {
  $ca = Get-Prop $row 'cost_amount'
  if ($null -ne $ca) { return [double]$ca }
  $cu = Get-Prop $row 'cost_usd'
  if ($null -ne $cu) { return [double]$cu }
  $c = Get-Prop $row 'cost'
  if ($null -ne $c) { return [double]$c }
  return $null
}

function Get-SubtaskId($row) {
  $s = Get-Prop $row 'subtask_id'
  if ([string]::IsNullOrWhiteSpace([string]$s)) { return 'default' }
  return [string]$s
}

# 1. Read and deduplicate events
$rawRows = @()
$dedupRows = @()
$seenKeys = New-Object System.Collections.Generic.HashSet[string]
$duplicateCount = 0

foreach ($ln in [System.IO.File]::ReadAllLines($LedgerPath, [System.Text.Encoding]::UTF8)) {
  if ([string]::IsNullOrWhiteSpace($ln)) { continue }
  try { $r = $ln | ConvertFrom-Json } catch { continue }
  $rawRows += $r
  $evId = Get-Prop $r 'event_id'
  $key = if (-not [string]::IsNullOrWhiteSpace([string]$evId)) {
    "id:$evId"
  } else {
    "cmp:$($r.ts)|$($r.task_id)|$(Get-SubtaskId $r)|$($r.attempt_id)|$($r.executor)|$($r.mode)"
  }
  if ($seenKeys.Add($key)) {
    $dedupRows += $r
  } else {
    $duplicateCount++
  }
}

# 2. Group tasks strictly as @(...)
$taskGroups = @($dedupRows | Group-Object -Property task_id)
$totalTasks = $taskGroups.Count
$deliveredTasks = 0
$rejectedTasks = 0
$cancelledBeforeAcceptanceTasks = 0
$pendingTasks = 0
$zeroCodexTasks = 0
$zeroDelegationTasks = 0
$reworkedTasks = 0

# P0-1 DeepSeek first-pass acceptance counters
$dsFirstPassPassed = 0
$dsFirstPassFailed = 0
$dsPendingAcceptance = 0
$dsCancelledBeforeAcceptance = 0

# V3.1 optional tier/risk breakdown counters
$byTaskTier = [ordered]@{}
$byRiskLevel = [ordered]@{}

$e2eDurations = @()
$undeliveredCodexWeightedVals = @()
$undeliveredCodexUnknownCalls = 0
$undeliveredDeepSeekCostVals = @()
$undeliveredDeepSeekUnknownCostCalls = 0
$undeliveredDeepSeekWeightedVals = @()

foreach ($g in $taskGroups) {
  $items = @($g.Group | Sort-Object -Property ts)
  $outcomeRows = @($items | Where-Object { $_.executor -eq 'outcome-update' -or $_.executor -eq 'antigravity-local' })
  $finalOutcome = if ($outcomeRows.Count -gt 0) { $outcomeRows[$outcomeRows.Count - 1] } else { $null }
  $firstPassRows = @($items | Where-Object { $_.executor -eq 'first-pass-check' })
  $firstPassEvent = if ($firstPassRows.Count -gt 0) { $firstPassRows[0] } else { $null }

  $state = 'pending'
  if ($null -ne $finalOutcome) {
    $outLabel = [string](Get-Prop $finalOutcome 'outcome')
    if ($outLabel -eq 'cancelled_before_acceptance') { $state = 'cancelled_before_acceptance' }
    elseif ($finalOutcome.accepted -eq $true) { $state = 'delivered' }
    elseif ($finalOutcome.accepted -eq $false) { $state = 'rejected' }
  }

  $tierVal = [string](Get-Prop $finalOutcome 'task_tier')
  if ([string]::IsNullOrWhiteSpace($tierVal) -or $tierVal -ieq 'unspecified') { $tierVal = 'unspecified' }
  else { $tierVal = $tierVal.Trim().ToUpperInvariant() }
  if (-not $byTaskTier.Contains($tierVal)) { $byTaskTier[$tierVal] = 0 }
  $byTaskTier[$tierVal]++

  $riskVal = [string](Get-Prop $finalOutcome 'risk_level')
  if ([string]::IsNullOrWhiteSpace($riskVal)) { $riskVal = 'unspecified' }
  else { $riskVal = $riskVal.Trim().ToLowerInvariant() }
  if (-not $byRiskLevel.Contains($riskVal)) { $byRiskLevel[$riskVal] = 0 }
  $byRiskLevel[$riskVal]++

  $codexItems = @($items | Where-Object { $_.executor -eq 'codex' })
  $dsItems    = @($items | Where-Object { $_.executor -like 'deepseek*' })

  if ($codexItems.Count -eq 0) { $zeroCodexTasks++ }
  if ($codexItems.Count -eq 0 -and $dsItems.Count -eq 0) { $zeroDelegationTasks++ }

  # Subtask-aware rework detection: parallel independent subtasks (distinct subtask_id with 1 attempt each) are NOT rework!
  $dsSubtaskGroups = @($dsItems | Group-Object -Property { Get-SubtaskId $_ })
  $dsSubtaskHasMultipleAttempts = (@($dsSubtaskGroups | Where-Object { $_.Count -gt 1 }).Count -gt 0)
  $explicitReworkFlag = (@($items | Where-Object {
    (Get-Prop $_ 'rework') -eq $true -or
    ($null -ne (Get-Prop $_ 'rework_count') -and [int](Get-Prop $_ 'rework_count') -gt 0)
  }).Count -gt 0)
  $hadRework = $explicitReworkFlag -or $dsSubtaskHasMultipleAttempts -or ($codexItems.Count -gt 1)
  if ($hadRework) { $reworkedTasks++ }

  # P0-1: DeepSeek first-pass acceptance classification
  if ($dsItems.Count -gt 0) {
    $explicitFp = 'unspecified'
    if ($null -ne $firstPassEvent) {
      $fpVal = [string](Get-Prop $firstPassEvent 'first_pass_status')
      if ($fpVal -and $fpVal -ne 'unspecified') { $explicitFp = $fpVal.Trim().ToLowerInvariant() }
    } elseif ($null -ne $finalOutcome) {
      $fpVal = [string](Get-Prop $finalOutcome 'first_pass_status')
      if ($fpVal -and $fpVal -ne 'unspecified') { $explicitFp = $fpVal.Trim().ToLowerInvariant() }
    }

    $escalatedToCodex = ($codexItems.Count -gt 0)
    $anyDsFailed = (@($dsItems | Where-Object {
      $_.ok -ne $true -or
      (Get-Prop $_ 'verification_status') -ne 'verified' -or
      (Get-Prop $_ 'hit_step_limit') -eq $true
    }).Count -gt 0)

    if ($explicitFp -eq 'failed') {
      $dsFirstPassFailed++
    } elseif ($explicitFp -eq 'cancelled_before_acceptance' -or $state -eq 'cancelled_before_acceptance') {
      $dsCancelledBeforeAcceptance++
    } elseif ($explicitFp -eq 'passed') {
      # Never let manual -FirstPassStatus passed mask an actual DeepSeek failure/timeout, rework, or Codex escalation
      if ($hadRework -or $escalatedToCodex -or $anyDsFailed) {
        $dsFirstPassFailed++
      } else {
        $dsFirstPassPassed++
      }
    } elseif ($state -eq 'pending') {
      $dsPendingAcceptance++
    } elseif ($state -eq 'rejected') {
      # Final failure MUST stay in denominator as first-pass failed
      $dsFirstPassFailed++
    } elseif ($state -eq 'delivered') {
      if ($hadRework -or $escalatedToCodex -or $anyDsFailed) {
        $dsFirstPassFailed++
      } else {
        $dsFirstPassPassed++
      }
    }
  }

  if ($state -eq 'delivered') {
    $deliveredTasks++
    $e2e = $null
    if ($items.Count -ge 2) {
      try {
        $t0 = [DateTimeOffset]::Parse([string]$items[0].ts)
        $t1 = [DateTimeOffset]::Parse([string]$finalOutcome.ts)
        $span = ($t1 - $t0).TotalSeconds
        if ($span -ge 0) { $e2e = [math]::Round($span, 1) }
      } catch { }
    }
    if ($null -eq $e2e -or $e2e -eq 0) {
      $sumDur = Sum-NullableDouble @($items | ForEach-Object { Get-Prop $_ 'duration_s' }) 1
      if ($null -ne $sumDur) { $e2e = $sumDur }
    }
    if ($null -ne $e2e) { $e2eDurations += $e2e }
  } elseif ($state -eq 'rejected') {
    $rejectedTasks++
  } elseif ($state -eq 'cancelled_before_acceptance') {
    $cancelledBeforeAcceptanceTasks++
  } else {
    $pendingTasks++
  }

  if ($state -ne 'delivered') {
    foreach ($ci in $codexItems) {
      $w = Get-Prop $ci 'weighted_tokens'
      if ($null -ne $w) { $undeliveredCodexWeightedVals += $w } else { $undeliveredCodexUnknownCalls++ }
    }
    foreach ($di in $dsItems) {
      $c = Get-CostAmount $di
      if ($null -ne $c) { $undeliveredDeepSeekCostVals += $c } else { $undeliveredDeepSeekUnknownCostCalls++ }
      $w = Get-Prop $di 'weighted_tokens'
      if ($null -ne $w) { $undeliveredDeepSeekWeightedVals += $w }
    }
  }
}

# 3. Separate Codex subscription reference vs DeepSeek API consumption (P0-2 partial vs complete totals)
$codexRows = @($dedupRows | Where-Object { $_.executor -eq 'codex' })
$dsRows    = @($dedupRows | Where-Object { $_.executor -like 'deepseek*' })
$allExtRows = @($codexRows + $dsRows)

$codexTriggers = [ordered]@{}
foreach ($tg in @($codexRows | Group-Object -Property trigger_reason)) {
  $codexTriggers[$tg.Name] = $tg.Count
}

$codexUnknownUsageCalls = @($codexRows | Where-Object { $null -eq (Get-Prop $_ 'weighted_tokens') }).Count
$codexKnownWeighted     = Sum-NullableLong @($codexRows | ForEach-Object { Get-Prop $_ 'weighted_tokens' })
$codexCompleteWeighted  = if ($codexRows.Count -gt 0 -and $codexUnknownUsageCalls -eq 0) { $codexKnownWeighted } else { $null }

$dsUnknownCostCalls     = @($dsRows | Where-Object { $null -eq (Get-CostAmount $_) }).Count
$dsUnknownTokenCalls    = @($dsRows | Where-Object { $null -eq (Get-Prop $_ 'weighted_tokens') }).Count
$dsKnownCostSubtotal    = Sum-NullableDouble @($dsRows | ForEach-Object { Get-CostAmount $_ }) 6
$dsCompleteCostTotal    = if ($dsRows.Count -gt 0 -and $dsUnknownCostCalls -eq 0) { $dsKnownCostSubtotal } else { $null }
$dsKnownWeighted        = Sum-NullableLong @($dsRows | ForEach-Object { Get-Prop $_ 'weighted_tokens' })
$dsCompleteWeighted     = if ($dsRows.Count -gt 0 -and $dsUnknownTokenCalls -eq 0) { $dsKnownWeighted } else { $null }

$dsCurrencies = @($dsRows | ForEach-Object { Get-Prop $_ 'cost_currency' } | Where-Object { $_ -and $_ -ne 'unknown' } | Select-Object -Unique)
$dsCostSources = @($dsRows | ForEach-Object { Get-Prop $_ 'cost_source' } | Where-Object { $_ -and $_ -ne 'unknown' } | Select-Object -Unique)

$finalizedTasks = $deliveredTasks + $rejectedTasks
$dsFirstPassEvaluated = $dsFirstPassPassed + $dsFirstPassFailed
$timeoutCalls = @($allExtRows | Where-Object { (Get-Prop $_ 'error_code') -eq 'timeout' }).Count
$unverifiedCalls = @($allExtRows | Where-Object { (Get-Prop $_ 'verification_status') -eq 'unverified' }).Count

$e2eSummary = [ordered]@{ avg_s = $null; median_s = $null; min_s = $null; max_s = $null; sample_count = $e2eDurations.Count }
if ($e2eDurations.Count -gt 0) {
  $sorted = @($e2eDurations | Sort-Object)
  $mid = [math]::Floor($sorted.Count / 2)
  $median = if ($sorted.Count % 2 -eq 1) { $sorted[$mid] } else { [math]::Round(($sorted[$mid - 1] + $sorted[$mid]) / 2.0, 1) }
  $avg = [math]::Round((($sorted | Measure-Object -Average).Average), 1)
  $e2eSummary.avg_s    = $avg
  $e2eSummary.median_s = $median
  $e2eSummary.min_s    = $sorted[0]
  $e2eSummary.max_s    = $sorted[$sorted.Count - 1]
}

$summary = [ordered]@{
  total_raw_records                     = $rawRows.Count
  deduplicated_records                  = $dedupRows.Count
  duplicate_events_dropped              = $duplicateCount
  total_tasks                           = $totalTasks
  delivered_tasks                       = $deliveredTasks
  rejected_or_aborted_tasks             = $rejectedTasks
  cancelled_before_acceptance_tasks     = $cancelledBeforeAcceptanceTasks
  pending_tasks                         = $pendingTasks
  zero_codex_tasks                      = $zeroCodexTasks
  zero_codex_task_rate                  = $(if ($totalTasks -gt 0) { [math]::Round($zeroCodexTasks / [double]$totalTasks, 4) } else { $null })
  zero_delegation_tasks                 = $zeroDelegationTasks
  reworked_tasks                        = $reworkedTasks
  rework_rate                           = $(if ($finalizedTasks -gt 0) { [math]::Round($reworkedTasks / [double]$finalizedTasks, 4) } else { $null })
  final_acceptance_rate                 = $(if ($finalizedTasks -gt 0) { [math]::Round($deliveredTasks / [double]$finalizedTasks, 4) } else { $null })
  timeout_rate                          = $(if ($allExtRows.Count -gt 0) { [math]::Round($timeoutCalls / [double]$allExtRows.Count, 4) } else { $null })
  unverified_model_count                = $unverifiedCalls
  deepseek_first_pass                   = [ordered]@{
    passed                              = $dsFirstPassPassed
    failed                              = $dsFirstPassFailed
    evaluated                           = $dsFirstPassEvaluated
    pending_acceptance                  = $dsPendingAcceptance
    cancelled_before_acceptance         = $dsCancelledBeforeAcceptance
    acceptance_rate                     = $(if ($dsFirstPassEvaluated -gt 0) { [math]::Round($dsFirstPassPassed / [double]$dsFirstPassEvaluated, 4) } else { $null })
  }
  end_to_end_delivery_duration_s        = $e2eSummary
  codex_subscription_reference          = [ordered]@{
    calls                               = $codexRows.Count
    failures                            = @($codexRows | Where-Object { $_.ok -ne $true }).Count
    unknown_usage_calls                 = $codexUnknownUsageCalls
    usage_completeness                  = $(if ($codexRows.Count -eq 0) { 'no_calls' } elseif ($codexUnknownUsageCalls -eq 0) { 'complete' } else { 'partial_unknown_records_present' })
    uncached_input_tokens               = Sum-NullableLong @($codexRows | ForEach-Object { Get-Prop $_ 'uncached_input_tokens' })
    cached_input_tokens                 = Sum-NullableLong @($codexRows | ForEach-Object { Get-Prop $_ 'cached_input_tokens' })
    output_tokens                       = Sum-NullableLong @($codexRows | ForEach-Object { Get-Prop $_ 'output_tokens' })
    known_weighted_subtotal             = $codexKnownWeighted
    complete_weighted_total             = $codexCompleteWeighted
    weighted_per_delivered_task         = $(if ($deliveredTasks -gt 0 -and $null -ne $codexCompleteWeighted) { [math]::Round($codexCompleteWeighted / [double]$deliveredTasks, 1) } else { $null })
    tool_turns                          = Sum-NullableLong @($codexRows | ForEach-Object { Get-Prop $_ 'tool_turns' })
    total_duration_s                    = Sum-NullableDouble @($codexRows | ForEach-Object { Get-Prop $_ 'duration_s' }) 1
    trigger_reasons                     = $codexTriggers
    reference_note                      = 'Weighted tokens (uncached + 0.1*cached + 4*output) are a ChatGPT subscription reference indicator only, not official billing.'
  }
  deepseek_api_usage                    = [ordered]@{
    calls                               = $dsRows.Count
    failures                            = @($dsRows | Where-Object { $_.ok -ne $true }).Count
    unverified_calls                    = @($dsRows | Where-Object { (Get-Prop $_ 'verification_status') -eq 'unverified' }).Count
    length_truncated_calls              = @($dsRows | Where-Object { $lt = Get-Prop $_ 'length_truncations'; $null -ne $lt -and [int]$lt -gt 0 }).Count
    step_limit_calls                    = @($dsRows | Where-Object { (Get-Prop $_ 'hit_step_limit') -eq $true }).Count
    unknown_token_calls                 = $dsUnknownTokenCalls
    unknown_cost_calls                  = $dsUnknownCostCalls
    cost_completeness                   = $(if ($dsRows.Count -eq 0) { 'no_calls' } elseif ($dsUnknownCostCalls -eq 0) { 'complete' } else { 'partial_unknown_records_present' })
    uncached_input_tokens               = Sum-NullableLong @($dsRows | ForEach-Object { Get-Prop $_ 'uncached_input_tokens' })
    cached_input_tokens                 = Sum-NullableLong @($dsRows | ForEach-Object { Get-Prop $_ 'cached_input_tokens' })
    output_tokens                       = Sum-NullableLong @($dsRows | ForEach-Object { Get-Prop $_ 'output_tokens' })
    known_weighted_subtotal             = $dsKnownWeighted
    complete_weighted_total             = $dsCompleteWeighted
    known_cost_subtotal                 = $dsKnownCostSubtotal
    complete_cost_total                 = $dsCompleteCostTotal
    cost_per_delivered_task             = $(if ($deliveredTasks -gt 0 -and $null -ne $dsCompleteCostTotal) { [math]::Round($dsCompleteCostTotal / [double]$deliveredTasks, 6) } else { $null })
    cost_currency                       = $(if ($dsCurrencies.Count -gt 0) { ($dsCurrencies -join ',') } else { 'unknown' })
    cost_unit                           = 'opencode_reported_cost'
    cost_sources                        = $dsCostSources
    cost_note                           = 'OpenCode reports a numeric cost without explicit currency confirmation; do not treat as verified USD billed amount unless reconciled.'
    tool_turns                          = Sum-NullableLong @($dsRows | ForEach-Object { Get-Prop $_ 'tool_turns' })
    total_duration_s                    = Sum-NullableDouble @($dsRows | ForEach-Object { Get-Prop $_ 'duration_s' }) 1
  }
  undelivered_consumption               = [ordered]@{
    codex_known_weighted_subtotal       = Sum-NullableLong $undeliveredCodexWeightedVals
    codex_unknown_usage_calls           = $undeliveredCodexUnknownCalls
    deepseek_known_weighted_subtotal    = Sum-NullableLong $undeliveredDeepSeekWeightedVals
    deepseek_known_cost_subtotal        = Sum-NullableDouble $undeliveredDeepSeekCostVals 6
    deepseek_unknown_cost_calls         = $undeliveredDeepSeekUnknownCostCalls
  }
  by_task_tier                          = $byTaskTier
  by_risk_level                         = $byRiskLevel
}

$summary | ConvertTo-Json -Depth 6
