<#
.SYNOPSIS
    Outil d'automatisation de l'agence régionale : prérequis, provisionnement AD et DNS, audit.
.DESCRIPTION
    Script orchestrateur : il appelle dans l'ordre les fonctions du module AgenceTools.
    Mission 1 : valide la configuration, les identifiants et la connectivité. Au moindre échec, arrêt (code 1)
    avant toute modification.
.PARAMETER ConfigPath
    Chemin du fichier de configuration. Par défaut, config.json à côté de ce script.
.EXAMPLE
    .\Main.ps1
    Lance l'outil avec config.json.
#>
[CmdletBinding()]
param(
    [ValidateNotNullOrEmpty()]
    [string]$ConfigPath = (Join-Path $PSScriptRoot 'config.json')
)

$ErrorActionPreference = 'Stop'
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
