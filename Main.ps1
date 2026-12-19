<#
.SYNOPSIS
    Outil d'automatisation de l'agence régionale : prérequis, provisionnement AD et DNS, audit.
.PARAMETER ConfigPath
    Chemin du fichier de configuration. Par défaut, config.json à côté de ce script.
.EXAMPLE
    .\Main.ps1 -WhatIf
    Simulation : affiche ce qui serait créé, sans rien modifier dans l'AD.
.EXAMPLE
    .\Main.ps1
    Lance l'outil avec config.json.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [ValidateNotNullOrEmpty()]
    [string]$ConfigPath
)

$ErrorActionPreference = 'Stop'
# -WhatIf ne s'applique qu'au provisionnement (Mission 2)
$simulation = [bool]$WhatIfPreference
$WhatIfPreference = $false
# $PSScriptRoot est vide dans le bloc param sous PowerShell 5.1
if (-not $ConfigPath) {
    $ConfigPath = Join-Path $PSScriptRoot 'config.json'
}
try {
    Import-Module (Join-Path $PSScriptRoot 'Modules\AgenceTools.psm1') -Force -ErrorAction Stop
}
catch {
    Write-Host "Module AgenceTools introuvable ou invalide : $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

$session = $null
try {
    # Mission 1 : prérequis, avant toute modification
    try {
        $env:ADPS_LoadDefaultDrive = 0   # pas de lecteur AD: sur un poste hors domaine
        try {
            Import-Module ActiveDirectory, DnsServer -ErrorAction Stop
        }
        catch {
            throw "Outils RSAT manquants (modules ActiveDirectory et DnsServer, voir README) : $($_.Exception.Message)"
        }
        $config = Import-AgenceConfig -Path $ConfigPath
        $credential = Get-AgenceCredential -Path $config.CredentialFile -UserName "$($config.DomainName)\Administrateur"
        $session = Connect-AgenceInfra -Server $config.DomainControllerIP -Credential $credential
    }
    catch {
        Write-AgenceLog "Prérequis non satisfait, arrêt du script : $($_.Exception.Message)" -Level Erreur
        exit 1
    }

    # Mission 2 : provisionnement
    New-AgenceUsers -CsvPath $config.CsvEmployes -DomainDN $config.DomainDN -DomainName $config.DomainName `
        -Server $config.DomainControllerIP -Credential $credential -WhatIf:$simulation
    Add-AgenceDnsRecords -CimSession $session -CsvPath $config.CsvServeurs -ZoneName $config.DomainName -WhatIf:$simulation

    # Mission 3 : audit
    Invoke-AgenceAudit -CsvPath $config.CsvServeurs -DnsServer $config.DomainControllerIP -ZoneName $config.DomainName `
        -Credential $credential -DiskWarningThresholdGB $config.DiskWarningThresholdGB -ReportDirectory $config.ReportDirectory |
        Format-Table Serveur, DNS, Ping, 'WinRM (5985)', 'RDP (3389)', 'Statut disque', 'Service DNS', 'Service NTDS' -AutoSize
}
catch {
    Write-AgenceLog "Erreur inattendue, arrêt du script : $($_.Exception.Message)" -Level Erreur
    exit 1
}
finally {
    if ($session) {
        Remove-CimSession -CimSession $session
        Write-AgenceLog 'CimSession fermée'
    }
}
