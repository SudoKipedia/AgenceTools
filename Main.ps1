<#
.SYNOPSIS
    Outil d'automatisation de l'agence régionale : prérequis, provisionnement AD et DNS, audit.
.DESCRIPTION
    Script orchestrateur : il appelle dans l'ordre les fonctions du module AgenceTools.
    Mission 1 : valide la configuration, les identifiants et la connectivité. Au moindre échec, arrêt (code 1)
    avant toute modification.
    Mission 2 : crée les OU et les comptes des employés, puis les enregistrements DNS des serveurs.
    Mission 3 : audite le réseau et les serveurs, puis écrit un rapport HTML horodaté dans ReportDirectory.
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
# -WhatIf ne simule que le provisionnement (Mission 2) : sinon, lancé avec powershell -File, il
# s'appliquerait aussi au dossier de rapports, au rapport d'audit et à la fermeture des sessions
$simulation = [bool]$WhatIfPreference
$WhatIfPreference = $false
# Sous Windows PowerShell 5.1, $PSScriptRoot est vide dans les valeurs par défaut du bloc param
if (-not $ConfigPath) {
    $ConfigPath = Join-Path $PSScriptRoot 'config.json'
}
Import-Module (Join-Path $PSScriptRoot 'Modules\AgenceTools.psm1') -Force

$session = $null
try {
    # Mission 1 : validation de l'environnement, rien n'est modifié avant la fin de ce bloc
    try {
        $env:ADPS_LoadDefaultDrive = 0   # évite l'avertissement du lecteur AD: sur un poste hors domaine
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

    # Mission 2 : provisionnement, seule étape qui reçoit la simulation
    New-AgenceUsers -CsvPath $config.CsvEmployes -DomainDN $config.DomainDN -DomainName $config.DomainName `
        -Server $config.DomainControllerIP -Credential $credential -WhatIf:$simulation
    Add-AgenceDnsRecords -CimSession $session -CsvPath $config.CsvServeurs -ZoneName $config.DomainName -WhatIf:$simulation

    # Mission 3 : audit réseau et système, rapport HTML complet dans ReportDirectory, résumé dans la console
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
