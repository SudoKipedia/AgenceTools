<#
.SYNOPSIS
    AgenceTools : fonctions métier de l'outil d'automatisation de l'agence régionale.
.DESCRIPTION
    Validation de l'environnement, authentification, provisionnement Active Directory et DNS,
    audit réseau et système. Main.ps1 se contente d'appeler ces fonctions dans l'ordre.
#>

# Journal du jour, dans le dossier Logs à la racine du dépôt (exclu de Git)
$script:LogFile = Join-Path (Join-Path (Split-Path -Path $PSScriptRoot -Parent) 'Logs') "AgenceTools_$((Get-Date).ToString('yyyyMMdd')).log"

function Write-AgenceLog {
    <#
    .SYNOPSIS
        Affiche un message horodaté dans la console et l'ajoute au journal Logs\AgenceTools_AAAAMMJJ.log.
    .PARAMETER Message
        Texte à journaliser.
    .PARAMETER Level
        Niveau du message : Info, Succes, Alerte ou Erreur. Il fixe la couleur dans la console.
    .EXAMPLE
        Write-AgenceLog -Message "Utilisateur claurent créé" -Level Succes
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$Message,

        [ValidateSet('Info', 'Succes', 'Alerte', 'Erreur')]
        [string]$Level = 'Info'
    )

    $couleurs = @{ Info = 'Gray'; Succes = 'Green'; Alerte = 'Yellow'; Erreur = 'Red' }
    $ligne = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level.ToUpper(), $Message
    Write-Host $ligne -ForegroundColor $couleurs[$Level]

    # -WhatIf:$false : le journal doit être écrit même quand l'appelant est lancé en simulation
    try {
        $dossier = Split-Path -Path $script:LogFile -Parent
        if (-not (Test-Path -LiteralPath $dossier)) {
            New-Item -Path $dossier -ItemType Directory -WhatIf:$false -ErrorAction Stop | Out-Null
        }
        Add-Content -LiteralPath $script:LogFile -Value $ligne -Encoding UTF8 -WhatIf:$false -ErrorAction Stop
    }
    catch {
        Write-Warning "Écriture du journal impossible : $($_.Exception.Message)"
    }
}

Export-ModuleMember -Function Write-AgenceLog
