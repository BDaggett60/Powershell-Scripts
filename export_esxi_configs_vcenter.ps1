<#
.SYNOPSIS
    Prompts for one or more vCenter Servers (supporting Enhanced Linked Mode)
    and exports esxcli reports (.txt) and firmware backups (.tgz) per ESXi host.
#>

param(
    [string[]]$vCenterServers,
    [string]$BaseExportDir = "C:\ESXi_Configs",
    [switch]$AllLinked
)

$ErrorActionPreference = "Stop"

# 1. Prompt for vCenter(s) if not passed via parameter
if (-not $vCenterServers) {
    $vcInput = Read-Host "Enter vCenter hostname(s) (comma-separated for multiple)"
    if ([string]::IsNullOrWhiteSpace($vcInput)) {
        Write-Warning "No vCenter server entered. Exiting."
        return
    }
    $vCenterServers = $vcInput -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne "" }
}

# Ask about Enhanced Linked Mode if only one vCenter was typed and -AllLinked wasn't specified
if (-not $PSBoundParameters.ContainsKey('AllLinked') -and $vCenterServers.Count -eq 1) {
    $linkAnswer = Read-Host "Connect to all Enhanced Linked Mode vCenters automatically? (y/n)"
    if ($linkAnswer -match '^[Yy]') {
        $AllLinked = $true
    }
}

# 2. Prompt securely for vCenter credentials
$Credential = Get-Credential -Message "Enter vCenter Credentials"

# Connect to vCenter(s)
Write-Host "Connecting to vCenter(s): $($vCenterServers -join ', ')..." -ForegroundColor Cyan
if ($AllLinked) {
    $connections = Connect-VIServer -Server $vCenterServers -Credential $Credential -AllLinked -ErrorAction Stop
} else {
    $connections = Connect-VIServer -Server $vCenterServers -Credential $Credential -ErrorAction Stop
}

try {
    $timestamp = Get-Date -Format "yyyy-MM-dd_HHmm"

    # Loop through every connected vCenter session
    foreach ($conn in $connections) {
        Write-Host "`n==========================================" -ForegroundColor Cyan
        Write-Host "Querying vCenter: $($conn.Name)" -ForegroundColor Cyan
        Write-Host "==========================================" -ForegroundColor Cyan

        # Scope Get-VMHost strictly to the current vCenter connection (-Server $conn)
        $vmHosts = Get-VMHost -Server $conn | Where-Object { $_.ConnectionState -eq "Connected" } | Sort-Object Name

        if (-not $vmHosts) {
            Write-Warning "No connected ESXi hosts found in $($conn.Name)."
            continue
        }

        foreach ($vmHost in $vmHosts) {
            Write-Host "Processing $($vmHost.Name)..." -ForegroundColor Yellow

            try {
                # Create host-specific folder (sanitize invalid Windows folder characters)
                $safeHostName = $vmHost.Name -replace '[\\/:*?"<>|]', '_'
                $hostFolder   = Join-Path -Path $BaseExportDir -ChildPath $safeHostName

                if (-not (Test-Path -Path $hostFolder)) {
                    New-Item -ItemType Directory -Path $hostFolder -Force | Out-Null
                }

                # 1. Export human-readable esxcli report (.txt)
                $esxcli = Get-EsxCli -VMHost $vmHost -V2

                $output = [System.Collections.Generic.List[string]]::new()
                $output.Add("Export Timestamp: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')")
                $output.Add("vCenter Server: $($conn.Name)")
                $output.Add("ESXi Host: $($vmHost.Name)")
                $output.Add("ESXi Version/Build: $($vmHost.Version) (Build $($vmHost.Build))")
                $output.Add("=" * 60)

                $output.Add("`n=== HOST & VERSION ===")
                $output.Add(($esxcli.system.version.get.Invoke() | Format-List | Out-String -Width 4096))

                $output.Add("=== STANDARD VSWITCHES ===")
                $output.Add(($esxcli.network.vswitch.standard.list.Invoke() | Format-List | Out-String -Width 4096))

                $output.Add("=== VMKERNEL INTERFACES ===")
                $output.Add(($esxcli.network.ip.interface.list.Invoke() | Format-Table -AutoSize | Out-String -Width 4096))

                $output.Add("=== DNS & NTP ===")
                $output.Add(($esxcli.network.ip.dns.server.list.Invoke() | Format-Table -AutoSize | Out-String -Width 4096))
                $output.Add(($esxcli.system.ntp.get.Invoke() | Format-List | Out-String -Width 4096))

                $output.Add("=== STORAGE ADAPTERS ===")
                $output.Add(($esxcli.storage.core.adapter.list.Invoke() | Format-Table -AutoSize | Out-String -Width 4096))

                $output.Add("=== ADVANCED SETTINGS (NON-DEFAULT) ===")
                $output.Add(($esxcli.system.settings.advanced.list.Invoke(@{delta=$true}) | Format-Table -AutoSize | Out-String -Width 4096))

                $txtFile = Join-Path -Path $hostFolder -ChildPath "$safeHostName`_$timestamp.txt"
                $output -join "`r`n" | Out-File -FilePath $txtFile -Encoding UTF8 -Force
                Write-Host "  -> Saved readable report: $txtFile" -ForegroundColor Green

                # 2. Export restorable ESXi firmware backup bundle (.tgz)
                $fwResult = Get-VMHostFirmware -VMHost $vmHost -BackupConfiguration -DestinationPath $hostFolder
                Write-Host "  -> Saved restorable bundle: $($fwResult.Data)" -ForegroundColor Green
            }
            catch {
                Write-Warning "Failed to back up $($vmHost.Name): $($_.Exception.Message)"
            }
        }
    }
}
finally {
    if ($connections) {
        Disconnect-VIServer -Server $connections -Confirm:$false | Out-Null
        Write-Host "`nDisconnected from all vCenter servers." -ForegroundColor Cyan
    }
}