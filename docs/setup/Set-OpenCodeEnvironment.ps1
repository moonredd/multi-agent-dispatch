param([switch]$WithKey)

# Copy this file to the OpenCode-DeepSeek root before using it.
$ErrorActionPreference = 'Stop'
foreach ($entry in @{
    XDG_CONFIG_HOME = 'config'
    XDG_DATA_HOME   = 'data'
    XDG_CACHE_HOME  = 'cache'
    XDG_STATE_HOME  = 'state'
    TEMP            = 'tmp'
    TMP             = 'tmp'
    OPENCODE_DB     = 'data\opencode\opencode.db'
}.GetEnumerator()) {
    [Environment]::SetEnvironmentVariable($entry.Key, (Join-Path $PSScriptRoot $entry.Value), 'Process')
}

if ($WithKey) {
    $keyPath = Join-Path $PSScriptRoot 'secrets\deepseek-key.dpapi'
    $secret = ConvertTo-SecureString -String (Get-Content -LiteralPath $keyPath -Raw).Trim()
    try {
        if ($secret.Length -eq 0) { throw 'Empty DeepSeek credential.' }
        $env:DEEPSEEK_API_KEY = [System.Net.NetworkCredential]::new('', $secret).Password
    } finally {
        $secret.Dispose()
    }
}
