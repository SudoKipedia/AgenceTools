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

function Import-AgenceConfig {
    <#
    .SYNOPSIS
        Charge config.json, vérifie son contenu et renvoie la configuration avec des chemins absolus.
    .DESCRIPTION
        Vérifie que le fichier existe et contient un JSON valide, que les clés obligatoires sont renseignées,
        que l'IP et le seuil disque sont valides et que les CSV référencés existent et contiennent des lignes.
        Crée le dossier ReportDirectory s'il n'existe pas. Lève une erreur explicite au premier problème.
        Les chemins relatifs sont résolus depuis le dossier de config.json, quel que soit le dossier courant.
    .PARAMETER Path
        Chemin du fichier config.json.
    .EXAMPLE
        $config = Import-AgenceConfig -Path .\config.json
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$Path
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Fichier de configuration introuvable : $Path"
    }
    try {
        $config = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        throw "Fichier de configuration illisible ou JSON invalide ($Path) : $($_.Exception.Message)"
    }

    $cles = 'DomainControllerIP', 'DomainName', 'DomainDN', 'CredentialFile', 'CsvEmployes', 'CsvServeurs', 'ReportDirectory', 'DiskWarningThresholdGB'
    $manquantes = @($cles | Where-Object { [string]::IsNullOrWhiteSpace($config.$_) })
    if ($manquantes) {
        throw "Clés absentes ou vides dans $Path : $($manquantes -join ', ')"
    }
    if ($config.DomainControllerIP -notmatch '^\d{1,3}(\.\d{1,3}){3}$' -or -not ($config.DomainControllerIP -as [ipaddress])) {
        throw "DomainControllerIP n'est pas une adresse IPv4 valide : $($config.DomainControllerIP)"
    }
    if (($config.DiskWarningThresholdGB -as [int]) -le 0) {
        throw "DiskWarningThresholdGB doit être un nombre entier positif : $($config.DiskWarningThresholdGB)"
    }

    $racine = Split-Path -Path (Resolve-Path -LiteralPath $Path).ProviderPath -Parent
    foreach ($cle in 'CsvEmployes', 'CsvServeurs', 'ReportDirectory') {
        if (-not [System.IO.Path]::IsPathRooted($config.$cle)) {
            $config.$cle = [System.IO.Path]::GetFullPath((Join-Path $racine $config.$cle))
        }
    }
    foreach ($cle in 'CsvEmployes', 'CsvServeurs') {
        if (-not (Test-Path -LiteralPath $config.$cle -PathType Leaf)) {
            throw "Fichier CSV introuvable ($cle) : $($config.$cle)"
        }
        if (-not @(Import-Csv -LiteralPath $config.$cle).Count) {
            throw "Fichier CSV vide ($cle) : $($config.$cle)"
        }
    }

    if (-not (Test-Path -LiteralPath $config.ReportDirectory -PathType Container)) {
        try {
            New-Item -Path $config.ReportDirectory -ItemType Directory -ErrorAction Stop | Out-Null
        }
        catch {
            throw "Création du dossier de rapports impossible ($($config.ReportDirectory)) : $($_.Exception.Message)"
        }
        Write-AgenceLog "Dossier de rapports créé : $($config.ReportDirectory)"
    }

    Write-AgenceLog "Configuration validée : $Path" -Level Succes
    $config
}

function Get-AgenceCredential {
    <#
    .SYNOPSIS
        Renvoie les identifiants d'administration : depuis le fichier chiffré s'il existe, sinon en les demandant.
    .DESCRIPTION
        Si le fichier existe, il est lu avec Import-Clixml. Sinon, Get-Credential demande les identifiants,
        puis l'outil propose de les enregistrer avec Export-Clixml. Le fichier est chiffré par DPAPI :
        seul le même utilisateur Windows, sur le même poste, peut le relire.
    .PARAMETER Path
        Chemin du fichier XML d'identifiants (clé CredentialFile de config.json).
    .PARAMETER UserName
        Compte proposé par défaut dans la fenêtre de saisie.
    .EXAMPLE
        $cred = Get-AgenceCredential -Path C:\Temp\AdminCreds.xml -UserName 'quelquechose.lan\Administrateur'
    #>
    [CmdletBinding()]
    [OutputType([pscredential])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$Path,

        [ValidateNotNullOrEmpty()]
        [string]$UserName = 'Administrateur'
    )

    if (Test-Path -LiteralPath $Path -PathType Leaf) {
        try {
            $credential = Import-Clixml -LiteralPath $Path -ErrorAction Stop
        }
        catch {
            throw "Lecture de $Path impossible (fichier créé par un autre utilisateur ou un autre poste ?) : $($_.Exception.Message)"
        }
        if ($credential -isnot [pscredential]) {
            throw "$Path ne contient pas d'identifiants PowerShell."
        }
        Write-AgenceLog "Identifiants chargés depuis $Path" -Level Succes
        return $credential
    }

    Write-AgenceLog "Fichier d'identifiants absent ($Path) : saisie demandée"
    try {
        $credential = Get-Credential -UserName $UserName -Message "Identifiants d'un administrateur du domaine" -ErrorAction Stop
    }
    catch {
        throw "Saisie des identifiants annulée : $($_.Exception.Message)"
    }
    if (-not $credential) {
        throw 'Saisie des identifiants annulée.'
    }

    if ($PSCmdlet.ShouldContinue("Enregistrer ces identifiants dans $Path ? Ils seront chiffrés et lisibles par vous seul, sur ce poste.", 'Sauvegarde des identifiants')) {
        try {
            New-Item -Path (Split-Path -Path $Path -Parent) -ItemType Directory -Force -ErrorAction Stop | Out-Null
            $credential | Export-Clixml -LiteralPath $Path -ErrorAction Stop
            Write-AgenceLog "Identifiants enregistrés dans $Path" -Level Succes
        }
        catch {
            Write-AgenceLog "Enregistrement des identifiants impossible, ils seront redemandés au prochain lancement : $($_.Exception.Message)" -Level Alerte
        }
    }
    $credential
}

function Connect-AgenceInfra {
    <#
    .SYNOPSIS
        Vérifie l'accès Active Directory puis ouvre une CimSession vers le contrôleur de domaine.
    .DESCRIPTION
        Interroge le domaine avec Get-ADDomain, puis ouvre une CimSession (WinRM) réutilisée pour le DNS.
        Lève une erreur explicite si l'un des deux échoue. L'appelant doit fermer la session (Remove-CimSession).
    .PARAMETER Server
        Adresse IP ou nom du contrôleur de domaine.
    .PARAMETER Credential
        Identifiants d'un administrateur du domaine.
    .EXAMPLE
        $session = Connect-AgenceInfra -Server 192.168.33.10 -Credential $cred
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$Server,

        [Parameter(Mandatory = $true)]
        [pscredential]$Credential
    )

    try {
        $domaine = Get-ADDomain -Server $Server -Credential $Credential -ErrorAction Stop
        Write-AgenceLog "Accès Active Directory validé : domaine $($domaine.DNSRoot)" -Level Succes
    }
    catch {
        throw "Active Directory inaccessible sur $Server : $($_.Exception.Message)"
    }

    try {
        $session = New-CimSession -ComputerName $Server -Credential $Credential -ErrorAction Stop
        Write-AgenceLog "CimSession ouverte vers $Server" -Level Succes
        $session
    }
    catch {
        throw "Ouverture de la CimSession vers $Server impossible (WinRM, TrustedHosts ?) : $($_.Exception.Message)"
    }
}

function New-AgencePassword {
    <#
    .SYNOPSIS
        Génère un mot de passe temporaire aléatoire conforme à la complexité Active Directory.
    .DESCRIPTION
        Tire les caractères avec le générateur cryptographique de .NET. Le mot de passe contient au moins
        une majuscule, une minuscule, un chiffre et un caractère spécial. Les caractères ambigus
        (I, l, O, 0, 1) sont exclus pour faciliter la transmission à l'employé.
    .PARAMETER Length
        Longueur du mot de passe, de 12 à 64 caractères.
    .EXAMPLE
        $motDePasse = New-AgencePassword -Length 16
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [ValidateRange(12, 64)]
        [int]$Length = 16
    )

    $familles = 'ABCDEFGHJKLMNPQRSTUVWXYZ', 'abcdefghijkmnopqrstuvwxyz', '23456789', '!#$%*+-=?@_'
    $tous = -join $familles
    $octets = New-Object byte[] $Length
    $generateur = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $generateur.GetBytes($octets)
    }
    finally {
        $generateur.Dispose()
    }

    # Les 4 premiers caractères garantissent une famille chacun, puis l'ordre est mélangé
    $caracteres = for ($i = 0; $i -lt $Length; $i++) {
        $jeu = if ($i -lt $familles.Count) { $familles[$i] } else { $tous }
        $jeu[$octets[$i] % $jeu.Length]
    }
    -join ($caracteres | Sort-Object { Get-Random })
}

function New-AgenceUsers {
    <#
    .SYNOPSIS
        Crée les OU des départements et les comptes des employés listés dans employes.csv.
    .DESCRIPTION
        Vérifie les colonnes Prenom, Nom, Departement et Titre, crée une OU par département à la racine du
        domaine, puis un compte par employé : SamAccountName au format pnom en minuscules, mot de passe
        temporaire aléatoire affiché une seule fois dans la console (jamais journalisé), changement exigé à
        la première connexion. Une OU ou un compte déjà présent est journalisé puis ignoré.
        Prend en charge -WhatIf pour simuler sans rien créer.
    .PARAMETER CsvPath
        Chemin du fichier CSV des employés.
    .PARAMETER DomainDN
        Nom distinctif du domaine, par exemple DC=quelquechose,DC=lan.
    .PARAMETER DomainName
        Nom DNS du domaine, utilisé pour le UserPrincipalName.
    .PARAMETER Server
        Adresse IP ou nom du contrôleur de domaine.
    .PARAMETER Credential
        Identifiants d'un administrateur du domaine.
    .EXAMPLE
        New-AgenceUsers -CsvPath .\Data\employes.csv -DomainDN 'DC=quelquechose,DC=lan' -DomainName quelquechose.lan -Server 192.168.33.10 -Credential $cred -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
        [string]$CsvPath,

        [Parameter(Mandatory = $true)]
        [ValidatePattern('^(DC=[\w-]+,)*DC=[\w-]+$')]
        [string]$DomainDN,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$DomainName,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$Server,

        [Parameter(Mandatory = $true)]
        [pscredential]$Credential
    )

    $ad = @{ Server = $Server; Credential = $Credential; ErrorAction = 'Stop' }
    $employes = @(Import-Csv -LiteralPath $CsvPath)
    if (-not $employes) {
        throw "Aucun employé dans $CsvPath"
    }
    $manquantes = @('Prenom', 'Nom', 'Departement', 'Titre' | Where-Object { $_ -notin $employes[0].PSObject.Properties.Name })
    if ($manquantes) {
        throw "Colonnes absentes de $CsvPath : $($manquantes -join ', ')"
    }

    foreach ($departement in $employes.Departement | Where-Object { $_ } | Sort-Object -Unique) {
        try {
            if (Get-ADOrganizationalUnit -Filter "Name -eq '$departement'" -SearchBase $DomainDN -SearchScope OneLevel @ad) {
                Write-AgenceLog "OU $departement déjà présente, ignorée"
            }
            elseif ($PSCmdlet.ShouldProcess("OU=$departement,$DomainDN", "Créer l'unité d'organisation")) {
                New-ADOrganizationalUnit -Name $departement -Path $DomainDN @ad
                Write-AgenceLog "OU $departement créée" -Level Succes
            }
        }
        catch {
            Write-AgenceLog "Échec sur l'OU $departement : $($_.Exception.Message)" -Level Erreur
        }
    }

    foreach ($employe in $employes) {
        if ([string]::IsNullOrWhiteSpace($employe.Prenom) -or [string]::IsNullOrWhiteSpace($employe.Nom) -or [string]::IsNullOrWhiteSpace($employe.Departement)) {
            Write-AgenceLog "Ligne ignorée, Prenom, Nom ou Departement vide : $($employe.Prenom) $($employe.Nom)" -Level Alerte
            continue
        }
        $sam = ($employe.Prenom.Substring(0, 1) + $employe.Nom).ToLower()
        try {
            if (Get-ADUser -Filter "SamAccountName -eq '$sam'" @ad) {
                Write-AgenceLog "Utilisateur $sam déjà présent, ignoré"
                continue
            }
            if ($PSCmdlet.ShouldProcess($sam, "Créer l'utilisateur dans OU=$($employe.Departement)")) {
                $motDePasse = New-AgencePassword
                New-ADUser -Name "$($employe.Prenom) $($employe.Nom)" `
                    -GivenName $employe.Prenom `
                    -Surname $employe.Nom `
                    -SamAccountName $sam `
                    -UserPrincipalName "$sam@$DomainName" `
                    -Title $employe.Titre `
                    -Department $employe.Departement `
                    -Path "OU=$($employe.Departement),$DomainDN" `
                    -AccountPassword (ConvertTo-SecureString -String $motDePasse -AsPlainText -Force) `
                    -ChangePasswordAtLogon $true `
                    -Enabled $true `
                    @ad
                Write-AgenceLog "Utilisateur $sam créé dans OU=$($employe.Departement)" -Level Succes
                # Affiché une seule fois pour être transmis à l'employé ; volontairement absent du journal
                Write-Host "    Mot de passe temporaire de $sam : $motDePasse" -ForegroundColor Cyan
            }
        }
        catch {
            Write-AgenceLog "Échec de la création de $sam : $($_.Exception.Message)" -Level Erreur
        }
    }
}

function Add-AgenceDnsRecords {
    <#
    .SYNOPSIS
        Crée dans la zone DNS les enregistrements A des serveurs listés dans serveurs.csv.
    .DESCRIPTION
        Vérifie les colonnes Nom et IP, lit les enregistrements A existants de la zone via la CimSession,
        puis crée ceux qui manquent. Un enregistrement déjà présent est journalisé puis ignoré ;
        une ligne dont l'IP est invalide est signalée et ignorée. Prend en charge -WhatIf.
    .PARAMETER CimSession
        Session CIM ouverte vers le serveur DNS (contrôleur de domaine).
    .PARAMETER CsvPath
        Chemin du fichier CSV des serveurs.
    .PARAMETER ZoneName
        Zone DNS cible, par exemple quelquechose.lan.
    .EXAMPLE
        Add-AgenceDnsRecords -CimSession $session -CsvPath .\Data\serveurs.csv -ZoneName quelquechose.lan -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [CimSession]$CimSession,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
        [string]$CsvPath,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$ZoneName
    )

    $serveurs = @(Import-Csv -LiteralPath $CsvPath)
    if (-not $serveurs) {
        throw "Aucun serveur dans $CsvPath"
    }
    $manquantes = @('Nom', 'IP' | Where-Object { $_ -notin $serveurs[0].PSObject.Properties.Name })
    if ($manquantes) {
        throw "Colonnes absentes de $CsvPath : $($manquantes -join ', ')"
    }

    try {
        $existants = @(Get-DnsServerResourceRecord -ZoneName $ZoneName -RRType A -CimSession $CimSession -ErrorAction Stop)
    }
    catch {
        throw "Lecture de la zone DNS $ZoneName impossible : $($_.Exception.Message)"
    }

    foreach ($serveur in $serveurs) {
        $fqdn = "$($serveur.Nom).$ZoneName"
        if ($serveur.Nom -notmatch '^[a-zA-Z0-9-]+$' -or $serveur.IP -notmatch '^\d{1,3}(\.\d{1,3}){3}$' -or -not ($serveur.IP -as [ipaddress])) {
            Write-AgenceLog "Ligne ignorée, nom ou IP invalide : $($serveur.Nom) / $($serveur.IP)" -Level Alerte
            continue
        }
        $existant = $existants | Where-Object { $_.HostName -eq $serveur.Nom } | Select-Object -First 1
        if ($existant) {
            Write-AgenceLog "Enregistrement A $fqdn déjà présent ($($existant.RecordData.IPv4Address)), ignoré"
            continue
        }
        if ($PSCmdlet.ShouldProcess("$fqdn -> $($serveur.IP)", "Créer l'enregistrement A")) {
            try {
                Add-DnsServerResourceRecordA -Name $serveur.Nom -ZoneName $ZoneName -IPv4Address $serveur.IP -CimSession $CimSession -ErrorAction Stop
                Write-AgenceLog "Enregistrement A $fqdn -> $($serveur.IP) créé" -Level Succes
            }
            catch {
                Write-AgenceLog "Échec de la création de $fqdn : $($_.Exception.Message)" -Level Erreur
            }
        }
    }
}

function Invoke-AgenceAudit {
    <#
    .SYNOPSIS
        Audite les serveurs de serveurs.csv : réseau (DNS, ping, ports 5985 et 3389), puis disque et services à distance.
    .DESCRIPTION
        Pour chaque serveur, interroge explicitement le serveur DNS indiqué, teste le ping et l'ouverture
        des ports 5985 et 3389. Sur les serveurs joignables en WinRM, ouvre une CimSession (fermée dans un
        bloc finally) pour relever l'espace libre sur C: (statut ALERTE sous le seuil) et l'état des
        services DNS et NTDS. Exporte un rapport HTML horodaté (Audit_Agence_AAAAMMJJ_HHmm.html) dans
        ReportDirectory, problèmes surlignés, et renvoie un objet de résultat par serveur.
    .PARAMETER CsvPath
        Chemin du fichier CSV des serveurs (colonnes Nom et IP).
    .PARAMETER DnsServer
        Adresse du serveur DNS à interroger (le contrôleur de domaine).
    .PARAMETER ZoneName
        Zone DNS des serveurs, par exemple quelquechose.lan.
    .PARAMETER Credential
        Identifiants utilisés pour l'audit à distance.
    .PARAMETER DiskWarningThresholdGB
        Seuil d'espace libre sur C:, en Go, sous lequel le statut disque passe à ALERTE.
    .PARAMETER ReportDirectory
        Dossier existant où écrire le rapport HTML.
    .EXAMPLE
        Invoke-AgenceAudit -CsvPath .\Data\serveurs.csv -DnsServer 192.168.33.10 -ZoneName quelquechose.lan -Credential $cred -DiskWarningThresholdGB 15 -ReportDirectory .\Reports
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
        [string]$CsvPath,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$DnsServer,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$ZoneName,

        [Parameter(Mandatory = $true)]
        [pscredential]$Credential,

        [Parameter(Mandatory = $true)]
        [ValidateRange(1, 100000)]
        [int]$DiskWarningThresholdGB,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-Path -LiteralPath $_ -PathType Container })]
        [string]$ReportDirectory
    )

    $resultats = foreach ($serveur in Import-Csv -LiteralPath $CsvPath) {
        $fqdn = "$($serveur.Nom).$ZoneName"
        Write-AgenceLog "Audit de $fqdn ($($serveur.IP))"

        try {
            $ipDns = (Resolve-DnsName -Name $fqdn -Server $DnsServer -Type A -DnsOnly -ErrorAction Stop |
                Where-Object { $_.IPAddress } | Select-Object -First 1).IPAddress
        }
        catch {
            $ipDns = $null
        }
        $ping = Test-Connection -ComputerName $serveur.IP -Count 1 -Quiet
        $winrm = Test-NetConnection -ComputerName $serveur.IP -Port 5985 -InformationLevel Quiet -WarningAction SilentlyContinue
        $rdp = Test-NetConnection -ComputerName $serveur.IP -Port 3389 -InformationLevel Quiet -WarningAction SilentlyContinue

        # Audit système : seulement si WinRM répond, sinon colonnes marquées "Non audité"
        $libreGo = $statutDisque = $serviceDns = $serviceNtds = 'Non audité'
        if ($winrm) {
            $session = $null
            try {
                $session = New-CimSession -ComputerName $serveur.IP -Credential $Credential -ErrorAction Stop
                $disque = Get-CimInstance -CimSession $session -ClassName Win32_LogicalDisk -Filter "DeviceID='C:'" -ErrorAction Stop
                $libreGo = [math]::Round($disque.FreeSpace / 1GB, 1)
                $statutDisque = if ($libreGo -lt $DiskWarningThresholdGB) { 'ALERTE' } else { 'OK' }
                $services = Get-CimInstance -CimSession $session -ClassName Win32_Service -Filter "Name='DNS' OR Name='NTDS'" -ErrorAction Stop
                $serviceDns = ($services | Where-Object { $_.Name -eq 'DNS' }).State
                $serviceNtds = ($services | Where-Object { $_.Name -eq 'NTDS' }).State
                if (-not $serviceDns) { $serviceDns = 'Absent' }
                if (-not $serviceNtds) { $serviceNtds = 'Absent' }
                if ($statutDisque -eq 'ALERTE') {
                    Write-AgenceLog "$fqdn : $libreGo Go libres sur C:, sous le seuil de $DiskWarningThresholdGB Go" -Level Alerte
                }
            }
            catch {
                $statutDisque = 'ERREUR'
                Write-AgenceLog "Audit système de $fqdn impossible : $($_.Exception.Message)" -Level Erreur
            }
            finally {
                if ($session) {
                    Remove-CimSession -CimSession $session
                }
            }
        }

        [PSCustomObject]@{
            'Serveur'        = $fqdn
            'IP'             = $serveur.IP
            'DNS'            = if ($ipDns) { 'OK' } else { 'KO' }
            'IP DNS'         = $ipDns
            'Ping'           = if ($ping) { 'OK' } else { 'KO' }
            'WinRM (5985)'   = if ($winrm) { 'OK' } else { 'KO' }
            'RDP (3389)'     = if ($rdp) { 'OK' } else { 'KO' }
            'C: libre (Go)'  = $libreGo
            'Statut disque'  = $statutDisque
            'Service DNS'    = $serviceDns
            'Service NTDS'   = $serviceNtds
        }
    }

    $fichier = Join-Path $ReportDirectory "Audit_Agence_$((Get-Date).ToString('yyyyMMdd_HHmm')).html"
    $entete = @"
<title>Audit agence</title>
<style>
  body { font-family: Segoe UI, Arial, sans-serif; margin: 20px; }
  table { border-collapse: collapse; }
  th, td { border: 1px solid #ccc; padding: 6px 10px; text-align: left; }
  th { background: #2c3e50; color: #fff; }
  .probleme { background: #f8d7da; color: #721c24; font-weight: bold; }
</style>
"@
    $titre = "<h1>Audit de l'agence ($ZoneName)</h1><p>$(Get-Date -Format 'dd/MM/yyyy HH:mm'), seuil disque : $DiskWarningThresholdGB Go</p>"
    try {
        $html = $resultats | ConvertTo-Html -Head $entete -PreContent $titre
        $html -replace '<td>(KO|ALERTE|ERREUR|Absent|Stopped)</td>', '<td class="probleme">$1</td>' |
            Out-File -LiteralPath $fichier -Encoding UTF8 -ErrorAction Stop
        Write-AgenceLog "Rapport d'audit généré : $fichier" -Level Succes
    }
    catch {
        Write-AgenceLog "Écriture du rapport impossible ($fichier) : $($_.Exception.Message)" -Level Erreur
    }
    $resultats
}

Export-ModuleMember -Function Write-AgenceLog, Import-AgenceConfig, Get-AgenceCredential, Connect-AgenceInfra, New-AgenceUsers, Add-AgenceDnsRecords, Invoke-AgenceAudit
