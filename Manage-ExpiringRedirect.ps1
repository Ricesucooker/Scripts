# .\Manage-ExpiringRedirect.ps1 -Action Create -ExpireHours 4
# .\Manage-ExpiringRedirect.ps1 -Action Remove -TokenToRemove "aB9xK2mP7qL4"

param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("Create", "Remove")]
    [string]$Action,

    # Required when Action is "Create"
    [int]$ExpireHours = 24,

    # Required when Action is "Remove" (passed automatically by Task Scheduler)
    [string]$TokenToRemove
)

# ================= CONFIGURATION =================
$WebConfigPath = "C:\Program Files (x86)\ScreenConnect\web.config"
$BackupDir     = "C:\Scripts\webconfig_backups"
$Domain        = "https://example.com"
$TargetUrl     = "/installer"
# =================================================

function Backup-WebConfig {
    if (-not (Test-Path $BackupDir)) {
        New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
    }
    $timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
    $backupFile = Join-Path $BackupDir "web.config.$timestamp.bak"
    Copy-Item -Path $WebConfigPath -Destination $backupFile -Force
}

function New-RandomToken {
    param([int]$Length = 12)
    $chars = "abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789"
    $bytes = New-Object byte[] $Length
    [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    $result = -join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] })
    return $result
}

# Lock file to prevent concurrent edits from corrupting web.config
$LockFile = "$WebConfigPath.lock"
$mutex = New-Object System.Threading.Mutex($false, "Global\ScreenConnectWebConfigMutex")

try {
    # Wait up to 15 seconds if another instance is editing web.config
    if (-not $mutex.WaitOne(15000)) {
        throw "Timed out waiting for web.config lock."
    }

    if (-not (Test-Path $WebConfigPath)) {
        throw "web.config not found at: $WebConfigPath"
    }

    Backup-WebConfig

    [xml]$xml = Get-Content -Path $WebConfigPath -Raw

    # Ensure <configuration>/<system.webServer>/<rewrite>/<rules> exists
    $configNode = $xml.SelectSingleNode("configuration")
    if (-not $configNode) { throw "Invalid web.config: missing <configuration> root." }

    $webServerNode = $configNode.SelectSingleNode("system.webServer")
    if (-not $webServerNode) {
        $webServerNode = $xml.CreateElement("system.webServer")
        $configNode.AppendChild($webServerNode) | Out-Null
    }

    $rewriteNode = $webServerNode.SelectSingleNode("rewrite")
    if (-not $rewriteNode) {
        $rewriteNode = $xml.CreateElement("rewrite")
        $webServerNode.AppendChild($rewriteNode) | Out-Null
    }

    $rulesNode = $rewriteNode.SelectSingleNode("rules")
    if (-not $rulesNode) {
        $rulesNode = $xml.CreateElement("rules")
        $rewriteNode.AppendChild($rulesNode) | Out-Null
    }

    if ($Action -eq "Create") {
        $token = New-RandomToken -Length 12
        $ruleName = "ExpireRedirect_$token"

        # Build <rule name="ExpireRedirect_..." stopProcessing="true">
        $rule = $xml.CreateElement("rule")
        $rule.SetAttribute("name", $ruleName)
        $rule.SetAttribute("stopProcessing", "true")

        # <match url="^token/?$" />
        $match = $xml.CreateElement("match")
        $match.SetAttribute("url", "^$token/?$")
        $rule.AppendChild($match) | Out-Null

        # <action type="Redirect" url="/installer" redirectType="Found" /> (302)
        $actionNode = $xml.CreateElement("action")
        $actionNode.SetAttribute("type", "Redirect")
        $actionNode.SetAttribute("url", $TargetUrl)
        $actionNode.SetAttribute("redirectType", "Found")
        $rule.AppendChild($actionNode) | Out-Null

        # Insert at the top of <rules> so ScreenConnect catch-all rules don't intercept it first
        if ($rulesNode.HasChildNodes) {
            $rulesNode.InsertBefore($rule, $rulesNode.FirstChild) | Out-Null
        } else {
            $rulesNode.AppendChild($rule) | Out-Null
        }

        # Save formatted UTF-8 XML
        $xml.Save($WebConfigPath)

        # Register a one-time Windows Scheduled Task to remove this rule after X hours
        $expireTime = (Get-Date).AddHours($ExpireHours)
        $taskName = "ScreenConnect_RemoveRedirect_$token"
        $scriptPath = $MyInvocation.MyCommand.Path

        $taskAction = New-ScheduledTaskAction -Execute "PowerShell.exe" `
            -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$scriptPath`" -Action Remove -TokenToRemove `"$token`""

        $taskTrigger = New-ScheduledTaskTrigger -Once -At $expireTime
        $taskPrincipal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
        $taskSettings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable

        Register-ScheduledTask -TaskName $taskName `
            -Action $taskAction `
            -Trigger $taskTrigger `
            -Principal $taskPrincipal `
            -Settings $taskSettings `
            -Force | Out-Null

        Write-Output "Redirect created successfully:"
        Write-Output "URL     : $Domain/$token"
        Write-Output "Target  : $TargetUrl"
        Write-Output "Expires : $($expireTime.ToString('yyyy-MM-dd HH:mm:ss'))"
    }
    elseif ($Action -eq "Remove") {
        if ([string]::IsNullOrWhiteSpace($TokenToRemove)) {
            throw "You must supply -TokenToRemove when using -Action Remove."
        }

        $ruleName = "ExpireRedirect_$TokenToRemove"
        $targetRule = $rulesNode.SelectSingleNode("rule[@name='$ruleName']")

        if ($targetRule) {
            $rulesNode.RemoveChild($targetRule) | Out-Null
            $xml.Save($WebConfigPath)
            Write-Output "Removed redirect rule for token: $TokenToRemove"
        } else {
            Write-Output "Rule '$ruleName' not found (already removed)."
        }

        # Clean up the scheduled task itself
        $taskName = "ScreenConnect_RemoveRedirect_$TokenToRemove"
        if (Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue) {
            Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
        }
    }
}
finally {
    $mutex.ReleaseMutex()
    $mutex.Dispose()
}
