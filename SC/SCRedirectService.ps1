param(
    [int]$ExpireHours = 24,
    [string]$TargetUrl = "https://screenconnest download url"
)

$DataFile   = "C:\RedirectService\links.json"
$PublicBase = "http://YOUR-SERVER-IP-OR-DOMAIN:8088" #domainandport

# Generate a cryptographically random 12-character alphanumeric token
$chars = "abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789"
$bytes = New-Object byte[] 12
[System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
$token = -join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] })

# Load existing links or initialize empty dictionary
$links = @{}
if (Test-Path $DataFile) {
    $raw = Get-Content $DataFile -Raw
    if (-not [string]::IsNullOrWhiteSpace($raw)) {
        $parsed = $raw | ConvertFrom-Json
        foreach ($prop in $parsed.PSObject.Properties) {
            $links[$prop.Name] = $prop.Value
        }
    }
}

# Purge already-expired entries
$nowUtc = (Get-Date).ToUniversalTime()
$activeLinks = @{}
foreach ($key in $links.Keys) {
    if ([DateTime]::Parse($links[$key].expiresAt).ToUniversalTime() -gt $nowUtc) {
        $activeLinks[$key] = $links[$key]
    }
}

# Add new link
$expiresAt = $nowUtc.AddHours($ExpireHours)
$activeLinks[$token] = @{
    target    = $TargetUrl
    expiresAt = $expiresAt.ToString("o")
}

# Save JSON without escaping '&' to '\u0026'
$jsonOutput = $activeLinks | ConvertTo-Json -Depth 4
$jsonOutput = [System.Text.RegularExpressions.Regex]::Unescape($jsonOutput)
$jsonOutput | Set-Content -Path $DataFile -Encoding UTF8

Write-Output "Expiring redirect created:"
Write-Output "Link    : $PublicBase/$token"
Write-Output "Target  : $TargetUrl"
Write-Output "Expires : $($expiresAt.ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss')) (Local)"
