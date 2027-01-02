<#
.SYNOPSIS
  Comprehensive zero-cost offline test suite (V3.0) for Invoke-Codex.ps1, OpenCode-Pro.ps1,
  Record-TaskOutcome.ps1, and Show-Metrics.ps1.
  Covers all P0-1, P0-2, P0-3, P1, P2 checks with 0 real Codex or DeepSeek API calls.
#>
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("ma-offline-v3-" + [guid]::NewGuid().ToString('N').Substring(0,8))
$orig = Join-Path $tmp "orig_repo"
$origSub = Join-Path $orig "sub"
$copy = Join-Path $tmp "isolated_copy"
$juncSame = Join-Path $tmp "junction_to_orig"
$juncSub = Join-Path $tmp "junction_to_sub"
$otherDir = Join-Path $tmp "other_proj"
$guardDir = Join-Path $tmp "codex-guard"
$ledger = Join-Path $tmp "ledger.jsonl"
$policyFile = Join-Path $tmp "allowed-roots.json"

New-Item -ItemType Directory $orig,$origSub,$copy,$otherDir,$guardDir -Force | Out-Null
cmd.exe /c "mklink /J `"$juncSame`" `"$orig`"" | Out-Null
cmd.exe /c "mklink /J `"$juncSub`" `"$origSub`"" | Out-Null

$utf8 = New-Object System.Text.UTF8Encoding($false)
[IO.File]::WriteAllText($policyFile, (@{ allowed_roots = @($tmp); forbidden_exact_roots = @($tmp) } | ConvertTo-Json -Depth 4), $utf8)

$script:passed = 0
function Pass([string]$msg) { $script:passed++; Write-Output "PASS: $msg" }
function Assert-Fail([string]$label, [scriptblock]$sb, [string]$expectedPattern = '') {
  $out = & $sb 2>&1 | Out-String
  if ($LASTEXITCODE -eq 0) { throw "Expected failure for [$label], got exit 0: $out" }
  if ($expectedPattern -and ($out -notmatch $expectedPattern)) {
    throw "Expected pattern [$expectedPattern] for [$label], got: $out"
  }
  Pass "rejected: $label"
}
function Run-Pass([string]$label, [scriptblock]$sb) {
  $out = & $sb 2>&1 | Out-String
  if ($LASTEXITCODE -ne 0) { throw "Expected pass for [$label], got exit $LASTEXITCODE`: $out" }
  return $out
}

try {
  # ===== 1. P0 Directory Isolation & P0-3 TaskId enforcement on Invoke-Codex.ps1 =====
  Assert-Fail "P0-3 codex missing TaskId in global mode" { powershell -NoProfile -File "$root\Invoke-Codex.ps1" -Directory $orig -Task "x" -AllowedRootsFile $policyFile -DryRun }
  $null = Run-Pass "P0-3 codex StandaloneManual allows omitted TaskId" { powershell -NoProfile -File "$root\Invoke-Codex.ps1" -Directory $orig -Task "x" -StandaloneManual -AllowedRootsFile $policyFile -DryRun }
  Pass "P0-3 codex StandaloneManual allows omitted TaskId"

  Assert-Fail "codex drive root C:\" { powershell -NoProfile -File "$root\Invoke-Codex.ps1" -Directory "C:\" -TaskId "t1" -Task "x" -AllowedRootsFile $policyFile -DryRun }
  Assert-Fail "codex drive root F:\" { powershell -NoProfile -File "$root\Invoke-Codex.ps1" -Directory "F:\" -TaskId "t1" -Task "x" -AllowedRootsFile $policyFile -DryRun }
  Assert-Fail "codex drive root G:\" { powershell -NoProfile -File "$root\Invoke-Codex.ps1" -Directory "G:\" -TaskId "t1" -Task "x" -AllowedRootsFile $policyFile -DryRun }
  Assert-Fail "codex user home" { powershell -NoProfile -File "$root\Invoke-Codex.ps1" -Directory $env:USERPROFILE -TaskId "t1" -Task "x" -AllowedRootsFile $policyFile -DryRun }
  Assert-Fail "codex C:\Windows" { powershell -NoProfile -File "$root\Invoke-Codex.ps1" -Directory "C:\Windows" -TaskId "t1" -Task "x" -AllowedRootsFile $policyFile -DryRun }
  Assert-Fail "codex .codex" { powershell -NoProfile -File "$root\Invoke-Codex.ps1" -Directory "$env:USERPROFILE\.codex" -TaskId "t1" -Task "x" -AllowedRootsFile $policyFile -DryRun }
  Assert-Fail "codex .gemini" { powershell -NoProfile -File "$root\Invoke-Codex.ps1" -Directory "$env:USERPROFILE\.gemini" -TaskId "t1" -Task "x" -AllowedRootsFile $policyFile -DryRun }
  Assert-Fail "codex collection parent F:\Codex\Projects" { powershell -NoProfile -File "$root\Invoke-Codex.ps1" -Directory "F:\Codex\Projects" -TaskId "t1" -Task "x" -DryRun }
  Assert-Fail "codex production allowed-roots blocks unauthorized temp dir" { powershell -NoProfile -File "$root\Invoke-Codex.ps1" -Directory $orig -TaskId "t1" -Task "x" -DryRun }
  Assert-Fail "codex Implement junction -> orig_repo rejected" { powershell -NoProfile -File "$root\Invoke-Codex.ps1" -Mode Implement -Directory $juncSame -OriginalDirectory $orig -ConfirmIsolatedCopy -TaskId "t1" -Task "x" -AllowedRootsFile $policyFile -DryRun }
  Assert-Fail "codex Implement junction -> orig_repo\sub rejected" { powershell -NoProfile -File "$root\Invoke-Codex.ps1" -Mode Implement -Directory $juncSub -OriginalDirectory $orig -ConfirmIsolatedCopy -TaskId "t1" -Task "x" -AllowedRootsFile $policyFile -DryRun }
  Assert-Fail "codex sensitive prose TaskId rejected" { powershell -NoProfile -File "$root\Invoke-Codex.ps1" -Directory $orig -Task "x" -TaskId "secret prompt text" -AllowedRootsFile $policyFile -DryRun }

  if (Test-Path -LiteralPath "G:\Codex\Projects\DG-202602_Quadruped" -PathType Container) {
    $null = Run-Pass "codex cross-drive G: project allowed" { powershell -NoProfile -File "$root\Invoke-Codex.ps1" -Mode Review -Directory "G:\Codex\Projects\DG-202602_Quadruped" -TaskId "t-g-1" -Task "x" -DryRun }
    Pass "codex production allowed-roots allows cross-drive G:\Codex\Projects\DG-202602_Quadruped"
  }

  # ===== 2. P1 Codex single-call guard + P0-2 partial usage null check =====
  $spawnMarker = Join-Path $tmp "codex_spawn_count.txt"
  $fakeCodex = Join-Path $tmp "fake_codex.cmd"
  Set-Content -LiteralPath $fakeCodex -Value "@echo off`r`necho SPAWNED>>`"$spawnMarker`"`r`necho {`"type`":`"thread.started`",`"thread_id`":`"th_1`"}`r`necho {`"type`":`"item.completed`",`"item`":{`"type`":`"agent_message`",`"text`":`"ok`"}}`r`necho {`"type`":`"turn.completed`",`"usage`":{`"input_tokens`":1000,`"cached_input_tokens`":400,`"output_tokens`":50,`"reasoning_output_tokens`":0}}`r`n" -Encoding ASCII

  $env:CODEX_EXE = $fakeCodex
  $c1 = (Run-Pass "codex 1st fast-path call" { powershell -NoProfile -File "$root\Invoke-Codex.ps1" -Mode Review -Directory $orig -Task "review" -TaskId "task-guard-1" -TriggerReason fast-path-high-risk -AllowedRootsFile $policyFile -CodexGuardDir $guardDir -LedgerPath $ledger }) | ConvertFrom-Json
  if ($c1.run_dir -and (Test-Path $c1.run_dir)) { Remove-Item (Split-Path $c1.run_dir -Parent) -Recurse -Force -ErrorAction SilentlyContinue }
  Pass "codex 1st fast-path call succeeded"

  $beforeSpawns = @(Get-Content $spawnMarker).Count
  Assert-Fail "codex duplicate call blocked" { powershell -NoProfile -File "$root\Invoke-Codex.ps1" -Mode Review -Directory $orig -Task "retry" -TaskId "task-guard-1" -AllowedRootsFile $policyFile -CodexGuardDir $guardDir -LedgerPath $ledger } 'codex_quota_limit_reached'
  if (@(Get-Content $spawnMarker).Count -ne $beforeSpawns) { throw "Guard failed: fake_codex spawned!" }
  Pass "codex duplicate call blocked with 0 extra spawns"

  Assert-Fail "codex AllowAdditionalCall without UserApprovalNote blocked" { powershell -NoProfile -File "$root\Invoke-Codex.ps1" -Mode Review -Directory $orig -Task "retry" -TaskId "task-guard-1" -AllowAdditionalCall -AllowedRootsFile $policyFile -CodexGuardDir $guardDir -LedgerPath $ledger } 'codex_quota_limit_reached'

  $c2 = (Run-Pass "codex 2nd call with approval" { powershell -NoProfile -File "$root\Invoke-Codex.ps1" -Mode Review -Directory $orig -Task "retry" -TaskId "task-guard-1" -AllowAdditionalCall -UserApprovalNote "user-approved-2nd" -AllowedRootsFile $policyFile -CodexGuardDir $guardDir -LedgerPath $ledger }) | ConvertFrom-Json
  if ($c2.attempt_id -ne '2') { throw "Expected attempt_id=2" }
  if ($c2.run_dir -and (Test-Path $c2.run_dir)) { Remove-Item (Split-Path $c2.run_dir -Parent) -Recurse -Force -ErrorAction SilentlyContinue }
  Pass "codex 2nd call allowed with explicit approval (attempt_id=2)"

  # P0-2: Codex partial usage (input_tokens present, cached_input_tokens omitted) -> cached/uncached/weighted MUST be null!
  $fakeCodexPartial = Join-Path $tmp "fake_codex_partial.cmd"
  Set-Content -LiteralPath $fakeCodexPartial -Value "@echo off`r`necho {`"type`":`"thread.started`",`"thread_id`":`"th_p`"}`r`necho {`"type`":`"item.completed`",`"item`":{`"type`":`"agent_message`",`"text`":`"ok`"}}`r`necho {`"type`":`"turn.completed`",`"usage`":{`"input_tokens`":1000,`"output_tokens`":50}}`r`n" -Encoding ASCII
  $env:CODEX_EXE = $fakeCodexPartial
  $cp = (Run-Pass "codex partial usage" { powershell -NoProfile -File "$root\Invoke-Codex.ps1" -Mode Review -Directory $orig -Task "review" -TaskId "task-codex-partial" -AllowedRootsFile $policyFile -CodexGuardDir $guardDir -LedgerPath $ledger }) | ConvertFrom-Json
  if ($cp.run_dir -and (Test-Path $cp.run_dir)) { Remove-Item (Split-Path $cp.run_dir -Parent) -Recurse -Force -ErrorAction SilentlyContinue }
  if ($cp.usage.total_input_tokens -ne 1000 -or $null -ne $cp.usage.cached_input_tokens -or $null -ne $cp.usage.uncached_input_tokens -or $null -ne $cp.usage.weighted_tokens) {
    throw "P0-2 Codex partial usage coerced missing field to 0: $($cp.usage | ConvertTo-Json -Compress)"
  }
  Pass "P0-2 codex partial usage keeps missing cached/uncached/weighted as null"

  # Timeout test
  $sleeper = Join-Path $tmp "fake_sleep.cmd"
  Set-Content -LiteralPath $sleeper -Value "@echo off`r`nping -n 25 127.0.0.1 >nul`r`n" -Encoding ASCII
  $env:CODEX_EXE = $sleeper
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $toOut = powershell -NoProfile -File "$root\Invoke-Codex.ps1" -Mode Review -Directory $orig -Task "x" -TaskId "task-codex-to" -TimeoutSec 2 -AllowedRootsFile $policyFile -CodexGuardDir $guardDir -LedgerPath $ledger 2>&1 | Out-String
  $sw.Stop()
  Remove-Item Env:\CODEX_EXE -ErrorAction SilentlyContinue
  $toObj = $toOut | ConvertFrom-Json
  if ($toObj.run_dir -and (Test-Path $toObj.run_dir)) { Remove-Item (Split-Path $toObj.run_dir -Parent) -Recurse -Force -ErrorAction SilentlyContinue }
  if ($sw.Elapsed.TotalSeconds -gt 12 -or $toObj.error_code -ne 'timeout' -or $null -ne $toObj.usage.weighted_tokens) {
    throw "Codex timeout check failed: $toOut"
  }
  Pass "codex timeout bounded ($([math]::Round($sw.Elapsed.TotalSeconds,1))s), error_code=timeout, usage=null"

  # ===== 3. P0/P0-2/P1/P2 OpenCode-Pro.ps1 tests =====
  Assert-Fail "OpenCode-Pro drive root F:\" { powershell -NoProfile -File "$root\OpenCode-Pro.ps1" -WorkingDirectory "F:\" -Task "x" -AllowedRootsFile $policyFile -DryRun }
  Assert-Fail "OpenCode-Pro user home" { powershell -NoProfile -File "$root\OpenCode-Pro.ps1" -WorkingDirectory $env:USERPROFILE -Task "x" -AllowedRootsFile $policyFile -DryRun }
  Assert-Fail "OpenCode-Pro .gemini" { powershell -NoProfile -File "$root\OpenCode-Pro.ps1" -WorkingDirectory "$env:USERPROFILE\.gemini" -Task "x" -AllowedRootsFile $policyFile -DryRun }
  Assert-Fail "OpenCode-Pro collection F:\Codex\Projects" { powershell -NoProfile -File "$root\OpenCode-Pro.ps1" -WorkingDirectory "F:\Codex\Projects" -Task "x" -DryRun }
  Assert-Fail "OpenCode-Pro production allowed-roots blocks unauthorized temp dir" { powershell -NoProfile -File "$root\OpenCode-Pro.ps1" -WorkingDirectory $orig -Task "x" -DryRun }
  Assert-Fail "OpenCode-Pro rejects flash" { powershell -NoProfile -File "$root\OpenCode-Pro.ps1" -WorkingDirectory $orig -Model deepseek/deepseek-flash -Task "x" -AllowedRootsFile $policyFile -DryRun }
  $ocDry = (Run-Pass "OpenCode-Pro default timeout 300s" { powershell -NoProfile -File "$root\OpenCode-Pro.ps1" -WorkingDirectory $orig -Task "x" -AllowedRootsFile $policyFile -DryRun }) | ConvertFrom-Json
  if ($ocDry.timeout_sec -ne 300) { throw "Expected OpenCode-Pro default timeout_sec=300, got $($ocDry.timeout_sec)" }
  Pass "OpenCode-Pro default timeout_sec=300 verified"

  # OpenCode-Pro timeout
  $env:OPENCODE_EXE = $sleeper
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $ocToOut = powershell -NoProfile -File "$root\OpenCode-Pro.ps1" -WorkingDirectory $orig -Task "x" -TaskId "task-oc-to" -TimeoutSec 2 -AllowedRootsFile $policyFile -LedgerPath $ledger 2>&1 | Out-String
  $sw.Stop()
  $ocToObj = $ocToOut | ConvertFrom-Json
  if ($sw.Elapsed.TotalSeconds -gt 12 -or $ocToObj.error_code -ne 'timeout' -or $null -ne $ocToObj.usage.cost_amount) {
    throw "OpenCode-Pro timeout check failed: $ocToOut"
  }
  Pass "OpenCode-Pro timeout bounded ($([math]::Round($sw.Elapsed.TotalSeconds,1))s), error_code=timeout, cost=null"

  # P0-2 OpenCode-Pro partial usage (tokens present, cost missing!) -> cost_amount MUST be null (never 0!)
  $mockOcPartial = Join-Path $tmp "mock_oc_partial.cmd"
  $mockExpJson = Join-Path $tmp "mock_export.json"
  $mockOcPartialBody = @"
@echo off
if "%1"=="session" (
  if exist "$mockExpJson" (
    type "$mockExpJson"
    exit /b 0
  )
  exit /b 1
)
echo {"type":"text","sessionID":"ses_partial_oc","part":{"type":"text","text":"done"}}
echo {"type":"step_finish","sessionID":"ses_partial_oc","part":{"type":"step-finish","tokens":{"input":500,"output":50,"reasoning":0,"cache":{"read":0,"write":0}}}}
exit /b 0
"@
  Set-Content -LiteralPath $mockOcPartial -Value $mockOcPartialBody -Encoding ASCII
  $env:OPENCODE_EXE = $mockOcPartial
  $partExp = @{ info = @{ model = @{ providerID = "deepseek"; id = "deepseek-v4-pro" }; location = @{ directory = $orig } }; messages = @(@{ type = "assistant"; model = @{ providerID = "deepseek"; id = "deepseek-v4-pro" } }) } | ConvertTo-Json -Depth 5 -Compress
  [IO.File]::WriteAllText($mockExpJson, $partExp, $utf8)
  $pOc = (Run-Pass "OpenCode-Pro partial usage" { powershell -NoProfile -File "$root\OpenCode-Pro.ps1" -WorkingDirectory $orig -Task "x" -TaskId "task-oc-partial" -AllowedRootsFile $policyFile -LedgerPath $ledger }) | ConvertFrom-Json
  if ($pOc.ok -ne $true -or $pOc.usage.uncached_input_tokens -ne 500 -or $pOc.usage.cached_input_tokens -ne 0 -or $null -ne $pOc.usage.cost_amount -or $pOc.usage.cost_currency -ne 'unknown') {
    throw "P0-2 OpenCode-Pro partial usage coerced missing cost to 0: $($pOc.usage | ConvertTo-Json -Compress)"
  }
  Pass "P0-2 OpenCode-Pro missing cost stays null while known 0 cache stays 0"

  # Unverified & directory mismatch
  Remove-Item $mockExpJson -Force -ErrorAction SilentlyContinue
  $uOut = powershell -NoProfile -File "$root\OpenCode-Pro.ps1" -WorkingDirectory $orig -Task "x" -TaskId "task-oc-unver" -AllowedRootsFile $policyFile -LedgerPath $ledger 2>&1 | Out-String
  $uObj = $uOut | ConvertFrom-Json
  if ($uObj.ok -ne $false -or $uObj.verification_status -ne 'unverified' -or $uObj.auto_accept_allowed -ne $false -or $uObj.auto_retry_allowed -ne $false) {
    throw "OpenCode-Pro unverified check failed: $uOut"
  }
  Pass "OpenCode-Pro actual_model=unknown -> unverified, blocks auto-accept & auto-retry"

  $badExp = @{ info = @{ model = @{ providerID = "deepseek"; id = "deepseek-v4-pro" }; location = @{ directory = $otherDir } }; messages = @(@{ type = "assistant"; model = @{ providerID = "deepseek"; id = "deepseek-v4-pro" } }) } | ConvertTo-Json -Depth 5 -Compress
  [IO.File]::WriteAllText($mockExpJson, $badExp, $utf8)
  $mOut = powershell -NoProfile -File "$root\OpenCode-Pro.ps1" -WorkingDirectory $orig -Task "x" -TaskId "task-oc-dirmis" -AllowedRootsFile $policyFile -LedgerPath $ledger 2>&1 | Out-String
  $mObj = $mOut | ConvertFrom-Json
  if ($mObj.ok -ne $false -or $mObj.verification_status -ne 'failed' -or $mObj.error_code -ne 'directory_mismatch') {
    throw "OpenCode-Pro dir mismatch check failed: $mOut"
  }
  Pass "OpenCode-Pro session_directory mismatch -> failed"
  Remove-Item Env:\OPENCODE_EXE -ErrorAction SilentlyContinue

  # ===== 4. P0-1 Exact Codex Repro + All 6 DeepSeek First-Pass Scenarios + P0-2 Partial Cost Totals =====
  # 4a. Exact Codex repro: 1 first-pass passed + 1 first-pass failed => 50% (0.5)!
  $reproLedger = Join-Path $tmp "repro_p01.jsonl"
  $rPass = [ordered]@{ event_id="ev-r1"; ts="2026-12-17T06:00:00Z"; task_id="r-pass"; subtask_id="default"; attempt_id="1"; project_hash="aabbccdd1122"; executor="deepseek-v4-pro"; mode="delegate"; trigger_reason="delegated"; ok=$true; verification_status="verified"; requested_model="deepseek/deepseek-v4-pro"; actual_model="deepseek/deepseek-v4-pro"; uncached_input_tokens=500; cached_input_tokens=100; output_tokens=50; weighted_tokens=710; tool_turns=1; duration_s=4.0; cost_amount=0.004; cost_currency="unconfirmed_provider_unit"; cost_unit="opencode_reported_cost"; cost_source="opencode_session_export"; rework=$false; accepted=$null; error_code="none" }
  $rFail = [ordered]@{ event_id="ev-r2"; ts="2026-12-17T06:01:00Z"; task_id="r-fail"; subtask_id="default"; attempt_id="1"; project_hash="aabbccdd1122"; executor="deepseek-v4-pro"; mode="delegate"; trigger_reason="delegated"; ok=$true; verification_status="verified"; requested_model="deepseek/deepseek-v4-pro"; actual_model="deepseek/deepseek-v4-pro"; uncached_input_tokens=500; cached_input_tokens=100; output_tokens=50; weighted_tokens=710; tool_turns=1; duration_s=4.0; cost_amount=$null; cost_currency="unknown"; cost_unit="opencode_reported_cost"; cost_source="unknown"; rework=$false; accepted=$null; error_code="none" }
  [IO.File]::AppendAllText($reproLedger, (($rPass | ConvertTo-Json -Compress) + "`n" + ($rFail | ConvertTo-Json -Compress) + "`n"), $utf8)
  $null = Run-Pass "repro pass accepted" { powershell -NoProfile -File "$root\Record-TaskOutcome.ps1" -TaskId "r-pass" -ProjectDirectory $orig -RecordType outcome-update -Outcome accepted -ReasonCode verified_ok -LedgerPath $reproLedger }
  $null = Run-Pass "repro fail rejected" { powershell -NoProfile -File "$root\Record-TaskOutcome.ps1" -TaskId "r-fail" -ProjectDirectory $orig -RecordType outcome-update -Outcome rejected -ReasonCode tests_failed -LedgerPath $reproLedger }
  $mRepro = (Run-Pass "Show-Metrics P0-1 repro" { powershell -NoProfile -File "$root\Show-Metrics.ps1" -LedgerPath $reproLedger -AsJson }) | ConvertFrom-Json
  if ($mRepro.deepseek_first_pass.passed -ne 1 -or $mRepro.deepseek_first_pass.failed -ne 1 -or $mRepro.deepseek_first_pass.evaluated -ne 2 -or $mRepro.deepseek_first_pass.acceptance_rate -ne 0.5) {
    throw "P0-1 repro failed (expected 0.5): $($mRepro.deepseek_first_pass | ConvertTo-Json -Compress)"
  }
  if ($mRepro.deepseek_api_usage.known_cost_subtotal -ne 0.004 -or $null -ne $mRepro.deepseek_api_usage.complete_cost_total -or $mRepro.deepseek_api_usage.cost_completeness -ne 'partial_unknown_records_present') {
    throw "P0-2 partial vs complete cost check failed: $($mRepro.deepseek_api_usage | ConvertTo-Json -Compress)"
  }
  Pass "P0-1 repro exact 50% (1 passed, 1 failed) & P0-2 partial cost subtotal=0.004 vs complete=null"

  # 4b. Full 7-task matrix: first-pass pass, first-pass fail, rework pass, escalate-to-Codex pass, pending, cancelled_before_acceptance, parallel independent subtasks
  $matLedger = Join-Path $tmp "matrix_p01.jsonl"
  function Add-Row($obj) { [IO.File]::AppendAllText($matLedger, (($obj | ConvertTo-Json -Compress) + "`n"), $utf8) }
  function Mk-Ds([string]$ev,[string]$ts,[string]$tid,[string]$sub,[string]$att,[bool]$rew,[object]$cost) {
    return [ordered]@{ event_id=$ev; ts=$ts; task_id=$tid; subtask_id=$sub; attempt_id=$att; project_hash="aabbccdd1122"; executor="deepseek-v4-pro"; mode="delegate"; trigger_reason="delegated"; ok=$true; verification_status="verified"; requested_model="deepseek/deepseek-v4-pro"; actual_model="deepseek/deepseek-v4-pro"; uncached_input_tokens=300; cached_input_tokens=100; output_tokens=40; weighted_tokens=470; tool_turns=1; duration_s=3.0; cost_amount=$cost; cost_currency="unconfirmed_provider_unit"; cost_unit="opencode_reported_cost"; cost_source="opencode_session_export"; rework=$rew; accepted=$null; error_code="none" }
  }
  # 1. First-pass success (+ duplicate event_id to verify dedup)
  Add-Row (Mk-Ds "m-1" "2026-12-17T06:00:00Z" "t-fp-pass" "default" "1" $false 0.002)
  Add-Row (Mk-Ds "m-1" "2026-12-17T06:00:00Z" "t-fp-pass" "default" "1" $false 0.002)
  $null = Run-Pass "m1" { powershell -NoProfile -File "$root\Record-TaskOutcome.ps1" -TaskId "t-fp-pass" -ProjectDirectory $orig -Outcome accepted -ReasonCode verified_ok -LedgerPath $matLedger }
  # 2. First-pass fail (final rejected)
  Add-Row (Mk-Ds "m-2" "2026-12-17T06:01:00Z" "t-fp-fail" "default" "1" $false 0.002)
  $null = Run-Pass "m2" { powershell -NoProfile -File "$root\Record-TaskOutcome.ps1" -TaskId "t-fp-fail" -ProjectDirectory $orig -Outcome rejected -ReasonCode tests_failed -LedgerPath $matLedger }
  # 3. Rework success -> NOT first-pass
  Add-Row (Mk-Ds "m-3a" "2026-12-17T06:02:00Z" "t-rework-pass" "default" "1" $false 0.002)
  Add-Row (Mk-Ds "m-3b" "2026-12-17T06:02:10Z" "t-rework-pass" "default" "2" $true 0.002)
  $null = Run-Pass "m3" { powershell -NoProfile -File "$root\Record-TaskOutcome.ps1" -TaskId "t-rework-pass" -ProjectDirectory $orig -Outcome accepted -ReworkCount 1 -ReasonCode verified_ok -LedgerPath $matLedger }
  # 4. Escalated to Codex success -> NOT first-pass
  Add-Row (Mk-Ds "m-4a" "2026-12-17T06:03:00Z" "t-escalate-pass" "default" "1" $false 0.002)
  Add-Row ([ordered]@{ event_id="m-4b"; ts="2026-12-17T06:03:15Z"; task_id="t-escalate-pass"; subtask_id="default"; attempt_id="1"; project_hash="aabbccdd1122"; executor="codex"; mode="Diagnose"; trigger_reason="post-deepseek-rework"; ok=$true; verification_status="completed"; requested_model="gpt-6.3-astra"; actual_model="unknown"; uncached_input_tokens=1000; cached_input_tokens=5000; output_tokens=100; weighted_tokens=1900; tool_turns=1; duration_s=10.0; cost_amount=$null; rework=$false; accepted=$null; error_code="none" })
  $null = Run-Pass "m4" { powershell -NoProfile -File "$root\Record-TaskOutcome.ps1" -TaskId "t-escalate-pass" -ProjectDirectory $orig -Outcome accepted -ReasonCode verified_ok -LedgerPath $matLedger }
  # 5. Pending acceptance -> excluded from denominator, tracked separately
  Add-Row (Mk-Ds "m-5" "2026-12-17T06:04:00Z" "t-pending" "default" "1" $false 0.002)
  # 6. Cancelled before acceptance -> excluded from denominator, tracked separately
  Add-Row (Mk-Ds "m-6" "2026-12-17T06:05:00Z" "t-cancelled" "default" "1" $false 0.002)
  $null = Run-Pass "m6" { powershell -NoProfile -File "$root\Record-TaskOutcome.ps1" -TaskId "t-cancelled" -ProjectDirectory $orig -Outcome cancelled_before_acceptance -ReasonCode user_cancelled -LedgerPath $matLedger }
  # 7. Parallel independent subtasks (subA + subB, 1 attempt each) -> NOT rework, counts as first-pass passed!
  Add-Row (Mk-Ds "m-7a" "2026-12-17T06:06:00Z" "t-parallel-ok" "subA" "1" $false 0.002)
  Add-Row (Mk-Ds "m-7b" "2026-12-17T06:06:01Z" "t-parallel-ok" "subB" "1" $false 0.002)
  $null = Run-Pass "m7" { powershell -NoProfile -File "$root\Record-TaskOutcome.ps1" -TaskId "t-parallel-ok" -ProjectDirectory $orig -Outcome accepted -ReasonCode verified_ok -LedgerPath $matLedger }

  $mMat = (Run-Pass "Show-Metrics 7-task matrix" { powershell -NoProfile -File "$root\Show-Metrics.ps1" -LedgerPath $matLedger -AsJson }) | ConvertFrom-Json
  if ($mMat.total_tasks -ne 7 -or $mMat.duplicate_events_dropped -ne 1) { throw "Matrix task/dedup mismatch" }
  if ($mMat.deepseek_first_pass.passed -ne 2 -or $mMat.deepseek_first_pass.failed -ne 3 -or $mMat.deepseek_first_pass.evaluated -ne 5 -or $mMat.deepseek_first_pass.acceptance_rate -ne 0.4) {
    throw "P0-1 7-task matrix first-pass mismatch: $($mMat.deepseek_first_pass | ConvertTo-Json -Compress)"
  }
  if ($mMat.deepseek_first_pass.pending_acceptance -ne 1 -or $mMat.deepseek_first_pass.cancelled_before_acceptance -ne 1) {
    throw "P0-1 pending/cancelled tracking mismatch: $($mMat.deepseek_first_pass | ConvertTo-Json -Compress)"
  }
  if ($mMat.reworked_tasks -ne 1) {
    throw "Parallel subtasks misclassified as rework! Expected reworked_tasks=1 (only t-rework-pass), got $($mMat.reworked_tasks)"
  }
  Pass "P0-1 full 7-task matrix verified (passed=2, failed=3, rate=0.4, pending=1, cancelled=1, parallel!=rework)"

  # 4c. Empty DeepSeek sample -> acceptance_rate MUST be null
  $localOnlyLedger = Join-Path $tmp "local_only.jsonl"
  $null = Run-Pass "local only" { powershell -NoProfile -File "$root\Record-TaskOutcome.ps1" -TaskId "loc-1" -ProjectDirectory $orig -RecordType antigravity-local -Outcome accepted -DurationSec 2.0 -ReasonCode verified_ok -LedgerPath $localOnlyLedger }
  $mLoc = (Run-Pass "Show-Metrics local only" { powershell -NoProfile -File "$root\Show-Metrics.ps1" -LedgerPath $localOnlyLedger -AsJson }) | ConvertFrom-Json
  if ($null -ne $mLoc.deepseek_first_pass.acceptance_rate) { throw "Expected null first-pass rate when 0 DeepSeek samples" }
  Pass "P0-1 zero DeepSeek samples returns null acceptance_rate"

  # 4d. V3.1 TaskTier & RiskLevel optional tagging + case normalization + grouped metrics
  $tierLedger = Join-Path $tmp "tier_v31.jsonl"
  $null = Run-Pass "V3.1 S/low" { powershell -NoProfile -File "$root\Record-TaskOutcome.ps1" -TaskId "v31-s" -ProjectDirectory $orig -RecordType antigravity-local -Outcome accepted -TaskTier S -RiskLevel low -ReasonCode verified_ok -LedgerPath $tierLedger }
  $recMixed = (Run-Pass "V3.1 mixed-case High/m" { powershell -NoProfile -File "$root\Record-TaskOutcome.ps1" -TaskId "v31-sh" -ProjectDirectory $orig -RecordType outcome-update -Outcome accepted -TaskTier m -RiskLevel High -ReasonCode verified_ok -LedgerPath $tierLedger }) | ConvertFrom-Json
  if ($recMixed.risk_level -ne 'high' -or $recMixed.task_tier -ne 'M') {
    throw "Record-TaskOutcome did not normalize RiskLevel/TaskTier case: $($recMixed | ConvertTo-Json -Compress)"
  }
  $null = Run-Pass "V3.1 XL/high" { powershell -NoProfile -File "$root\Record-TaskOutcome.ps1" -TaskId "v31-xl" -ProjectDirectory $orig -RecordType outcome-update -Outcome accepted -TaskTier XL -RiskLevel high -ReasonCode verified_ok -LedgerPath $tierLedger }
  # Legacy mixed-case historical row directly in ledger must also normalize & merge cleanly
  $legacyRow = [ordered]@{ event_id="ev-legacy-hi"; ts="2026-12-30T10:00:00Z"; task_id="v31-legacy"; subtask_id="default"; attempt_id="final"; project_hash="aabbccdd1122"; executor="antigravity-local"; mode="antigravity-local"; trigger_reason="local-direct"; ok=$true; verification_status="verified"; accepted=$true; outcome="accepted"; task_tier="s"; risk_level="High"; error_code="none" }
  [IO.File]::AppendAllText($tierLedger, (($legacyRow | ConvertTo-Json -Compress) + "`n"), $utf8)
  $mTier = (Run-Pass "Show-Metrics V3.1 tiers" { powershell -NoProfile -File "$root\Show-Metrics.ps1" -LedgerPath $tierLedger -AsJson }) | ConvertFrom-Json
  $riskKeys = @($mTier.by_risk_level.PSObject.Properties.Name)
  if ($mTier.by_task_tier.S -ne 2 -or $mTier.by_task_tier.M -ne 1 -or $mTier.by_task_tier.XL -ne 1 -or $mTier.by_risk_level.low -ne 1 -or $mTier.by_risk_level.high -ne 3 -or ($riskKeys -ccontains 'High')) {
    throw "V3.1 tier/risk normalization mismatch: $($mTier | ConvertTo-Json -Depth 4)"
  }
  Pass "V3.1 TaskTier/RiskLevel case normalization & legacy merge verified (S=2, M=1, XL=1, low=1, high=3)"

  # 4e. Stage-B hardening: manual -FirstPassStatus passed MUST NOT mask an actual DeepSeek timeout/failure
  $fpGuardLedger = Join-Path $tmp "fp_guard.jsonl"
  $dsTimeoutRow = [ordered]@{ event_id="ev-to-1"; ts="2026-12-31T10:00:00Z"; task_id="t-to-masked"; subtask_id="default"; attempt_id="1"; project_hash="aabbccdd1122"; executor="deepseek-v4-pro"; mode="delegate"; trigger_reason="delegated"; ok=$false; verification_status="verified"; requested_model="deepseek/deepseek-v4-pro"; actual_model="deepseek/deepseek-v4-pro"; uncached_input_tokens=500; cached_input_tokens=100; output_tokens=1000; weighted_tokens=4510; tool_turns=0; duration_s=180.1; cost_amount=0.05; cost_currency="unconfirmed_provider_unit"; cost_unit="opencode_reported_cost"; cost_source="opencode_session_export"; rework=$false; accepted=$null; error_code="timeout" }
  [IO.File]::AppendAllText($fpGuardLedger, (($dsTimeoutRow | ConvertTo-Json -Compress) + "`n"), $utf8)
  $null = Run-Pass "t-to-masked outcome with manual FirstPassStatus=passed" { powershell -NoProfile -File "$root\Record-TaskOutcome.ps1" -TaskId "t-to-masked" -ProjectDirectory $orig -RecordType outcome-update -Outcome accepted -FirstPassStatus passed -TaskTier L -RiskLevel high -ReasonCode verified_ok -LedgerPath $fpGuardLedger }
  $mFpGuard = (Run-Pass "Show-Metrics fp guard" { powershell -NoProfile -File "$root\Show-Metrics.ps1" -LedgerPath $fpGuardLedger -AsJson }) | ConvertFrom-Json
  if ($mFpGuard.deepseek_first_pass.passed -ne 0 -or $mFpGuard.deepseek_first_pass.failed -ne 1 -or $mFpGuard.deepseek_first_pass.acceptance_rate -ne 0) {
    throw "Manual FirstPassStatus=passed masked DeepSeek timeout failure: $($mFpGuard.deepseek_first_pass | ConvertTo-Json -Compress)"
  }
  Pass "DeepSeek timeout cannot be masked by manual -FirstPassStatus passed (failed=1, rate=0)"

  # 4f. V3.1.2 truncation observability: hit_step_limit=true cannot be masked as clean first-pass & counts tracked
  $truncLedger = Join-Path $tmp "trunc_guard.jsonl"
  $dsTruncRow = [ordered]@{ event_id="ev-tr-1"; ts="2027-01-02T10:00:00Z"; task_id="t-step-trunc"; subtask_id="default"; attempt_id="1"; project_hash="aabbccdd1122"; executor="deepseek-v4-pro"; mode="delegate"; trigger_reason="delegated"; ok=$true; verification_status="verified"; requested_model="deepseek/deepseek-v4-pro"; actual_model="deepseek/deepseek-v4-pro"; uncached_input_tokens=500; cached_input_tokens=100; output_tokens=5000; weighted_tokens=20510; tool_turns=16; assistant_turns=20; length_truncations=2; hit_step_limit=$true; duration_s=140.0; cost_amount=0.06; cost_currency="unconfirmed_provider_unit"; cost_unit="opencode_reported_cost"; cost_source="opencode_session_export"; rework=$false; accepted=$null; error_code="none" }
  [IO.File]::AppendAllText($truncLedger, (($dsTruncRow | ConvertTo-Json -Compress) + "`n"), $utf8)
  $null = Run-Pass "t-step-trunc outcome with manual FirstPassStatus=passed" { powershell -NoProfile -File "$root\Record-TaskOutcome.ps1" -TaskId "t-step-trunc" -ProjectDirectory $orig -RecordType outcome-update -Outcome accepted -FirstPassStatus passed -TaskTier XL -RiskLevel high -ReasonCode verified_ok -LedgerPath $truncLedger }
  $mTrunc = (Run-Pass "Show-Metrics trunc guard" { powershell -NoProfile -File "$root\Show-Metrics.ps1" -LedgerPath $truncLedger -AsJson }) | ConvertFrom-Json
  if ($mTrunc.deepseek_api_usage.length_truncated_calls -ne 1 -or $mTrunc.deepseek_api_usage.step_limit_calls -ne 1 -or $mTrunc.deepseek_first_pass.passed -ne 0 -or $mTrunc.deepseek_first_pass.failed -ne 1) {
    throw "Step-limit truncation tracking/guard failed: $($mTrunc | ConvertTo-Json -Depth 5)"
  }
  Pass "V3.1.2 length_truncated_calls & step_limit_calls tracked and hit_step_limit blocks false first-pass pass"

  # 4g. Isolated Pro opencode.json check (no flash, 16384 max_tokens, 20 steps, 180s HTTP timeout)
  $proCfgPath = Join-Path $root 'deepseek-mcp\opencode-config\opencode\opencode.json'
  if (-not (Test-Path -LiteralPath $proCfgPath -PathType Leaf)) { throw "Missing isolated Pro opencode.json" }
  $proCfgRaw = Get-Content -LiteralPath $proCfgPath -Raw -Encoding UTF8
  if ($proCfgRaw -match 'deepseek-flash') { throw "Isolated Pro opencode.json must not reference deepseek-flash" }
  $proCfg = $proCfgRaw | ConvertFrom-Json
  if ($proCfg.providers.deepseek.body.max_tokens -ne 16384 -or $proCfg.agents.build.steps -ne 20 -or $proCfg.providers.deepseek.settings.timeout -ne 180000) {
    throw "Isolated Pro opencode.json parameter mismatch: $proCfgRaw"
  }
  Pass "Isolated Pro opencode.json verified (max_tokens=16384, steps=20, timeout=180000, 0 flash)"

  # ===== 5. V3.1 Plugin Rules, Skill & Code Consistency Checks =====
  $plgRoot = Join-Path $env:USERPROFILE '.gemini\config\plugins\multi-agent-dispatch'
  $pj = Get-Content (Join-Path $plgRoot 'plugin.json') -Raw -Encoding UTF8 | ConvertFrom-Json
  if ($pj.version -ne '3.1.0') { throw "Expected plugin.json version 3.1.0, got $($pj.version)" }

  $alwaysRulePath = Join-Path $plgRoot 'rules\multi-agent-dispatch.md'
  $tiersRulePath  = Join-Path $plgRoot 'rules\dispatch-tiers.md'
  $skillPath      = Join-Path $plgRoot 'skills\opencode-deepseek\SKILL.md'
  $alwaysBytes    = (Get-Item $alwaysRulePath).Length
  if ($alwaysBytes -gt 6500) { throw "always_on rule bloated ($alwaysBytes bytes > 6500)" }

  $alwaysText = Get-Content $alwaysRulePath -Raw -Encoding UTF8
  $tiersText  = Get-Content $tiersRulePath -Raw -Encoding UTF8
  $skillText  = Get-Content $skillPath -Raw -Encoding UTF8
  $serverText = Get-Content (Join-Path $root 'deepseek-mcp\server.mjs') -Raw -Encoding UTF8

  foreach ($tok in @('trigger: always_on', 'deepseek/deepseek-v4-pro', 'multi-agent-dispatch_opencode_delegate', 'task_id', 'attempt_id', 'dispatch-tiers.md', 'S/M/L/XL', 'Invoke-Codex.ps1')) {
    if ($alwaysText -notmatch [regex]::Escape($tok)) { throw "always_on rule missing required token: $tok" }
  }
  foreach ($tok in @('trigger: model_decision', '低风险任务', '中风险任务', '高风险任务', 'S 级', 'M 级', 'L 级', 'XL 级', 'deepseek/deepseek-v4-pro')) {
    if ($tiersText -notmatch [regex]::Escape($tok)) { throw "dispatch-tiers.md missing required token: $tok" }
  }
  foreach ($tok in @('V3.1', 'deepseek/deepseek-v4-pro', 'multi-agent-dispatch_opencode_delegate', 'task_id', 'attempt_id', 'OpenCode-Pro.ps1')) {
    if ($skillText -notmatch [regex]::Escape($tok)) { throw "SKILL.md missing required token: $tok" }
  }
  foreach ($tok in @('task_id:', 'attempt_id:', 'subtask_id:')) {
    if ($serverText -notmatch [regex]::Escape($tok)) { throw "server.mjs schema missing token: $tok" }
  }
  if ((@(Get-ChildItem "$env:USERPROFILE\.gemini\config" -Recurse -Filter *.bak -ErrorAction SilentlyContinue)).Count -ne 0) {
    throw "Found stray .bak files inside ~/.gemini/config"
  }
  Pass "V3.1 rule/skill/schema consistency & lean always_on size ($alwaysBytes bytes) verified"

  # Sanitization check across all test ledgers
  foreach ($lf in @($ledger, $reproLedger, $matLedger, $localOnlyLedger, $tierLedger)) {
    $rawL = Get-Content $lf -Raw -Encoding UTF8
    if ($rawL -match '"project_name"|orig_repo|"error_summary"') { throw "Sanitization leak in $lf" }
  }
  Pass "Sanitization verified across all V3.1 test ledgers"

  Write-Output "`nALL $($script:passed) POWERSHELL V3.1 OFFLINE TESTS PASSED (0 real Codex/DeepSeek calls)."
} finally {
  Remove-Item Env:\CODEX_EXE -ErrorAction SilentlyContinue
  Remove-Item Env:\OPENCODE_EXE -ErrorAction SilentlyContinue
  if (Test-Path -LiteralPath $juncSame) { cmd.exe /c "rmdir `"$juncSame`"" | Out-Null }
  if (Test-Path -LiteralPath $juncSub) { cmd.exe /c "rmdir `"$juncSub`"" | Out-Null }
  Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
