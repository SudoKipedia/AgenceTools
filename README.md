# AgenceTools

Outil PowerShell d'ouverture d'une agence régionale, lancé depuis un poste d'administration Windows 11 **hors domaine** :

1. **Mission 1** : valide la configuration, les identifiants et la connectivité (AD et CimSession). Au premier problème, il affiche un message clair et s'arrête avec le code 1, avant toute modification.
2. **Mission 2** : crée les OU des départements et les comptes des employés (`Data/employes.csv`), puis les enregistrements DNS A des serveurs (`Data/serveurs.csv`).
3. **Mission 3** : audite chaque serveur (résolution DNS, ping, ports 5985 et 3389), relève à distance le disque C: et les services DNS et NTDS, puis écrit un rapport HTML horodaté.

Dernière vérification : **2026-12-20**, sur Windows 11 hors domaine (Windows PowerShell 5.1.26100), contrôleur de domaine Windows Server 2022 `dc01.quelquechose.lan` (192.168.33.10).

## Arborescence

```
Main.ps1                    Script principal : appelle les fonctions dans l'ordre
Modules/AgenceTools.psm1    Fonctions métier
config.json                 Configuration
Data/employes.csv           Employés à créer (Prenom, Nom, Departement, Titre)
Data/serveurs.csv           Serveurs de l'agence (Nom, IP)
```

Créés à l'exécution et exclus de Git : `Logs/` (journal) et `Reports/` (rapports d'audit).

## Prérequis sur le poste d'administration

Toutes les commandes ci-dessous se lancent dans une console **PowerShell ouverte en administrateur**.

### 1. Outils RSAT (modules ActiveDirectory et DnsServer)

```powershell
Get-WindowsCapability -Name RSAT* -Online | Add-WindowsCapability -Online
```

L'installation est longue. Vérification, qui doit lister `ActiveDirectory` et `DnsServer` :

```powershell
Get-Module -ListAvailable ActiveDirectory, DnsServer | Select-Object Name
```

Sur le poste de test, une première installation s'était arrêtée avant les outils DNS : relancer la même commande a installé ce qui manquait.

### 2. WinRM et TrustedHosts

Le poste étant hors domaine, Windows n'ouvre une session WinRM vers le contrôleur de domaine que si son adresse figure dans TrustedHosts. Démarrer d'abord le service WinRM : s'il est arrêté, toute lecture ou écriture dans `WSMan:\` déclenche une question qui bloque la console.

```powershell
Start-Service WinRM
Set-Item WSMan:\localhost\Client\TrustedHosts -Value '192.168.33.10' -Force
```

Vérification, qui doit répondre sans erreur :

```powershell
Test-WSMan -ComputerName 192.168.33.10
```

## Configuration

`config.json` contient les valeurs du labo de test. Les chemins relatifs partent du dossier de `config.json`, quel que soit le dossier courant.

| Clé | Valeur du labo | Rôle |
|---|---|---|
| `DomainControllerIP` | `192.168.33.10` | Contrôleur de domaine, aussi serveur DNS interrogé |
| `DomainName` | `quelquechose.lan` | Domaine, zone DNS et suffixe des UPN |
| `DomainDN` | `DC=quelquechose,DC=lan` | Racine où sont créées les OU |
| `CredentialFile` | `C:\Temp\AdminCreds.xml` | Identifiants chiffrés, hors du dépôt |
| `CsvEmployes` | `.\Data\employes.csv` | Employés à créer |
| `CsvServeurs` | `.\Data\serveurs.csv` | Serveurs à déclarer et auditer |
| `ReportDirectory` | `.\Reports` | Dossier des rapports, créé s'il manque |
| `DiskWarningThresholdGB` | `15` | Seuil d'espace libre sur C: sous lequel le statut passe à ALERTE |

**Identifiants** : si `CredentialFile` existe, il est lu avec `Import-Clixml`. Sinon, l'outil demande les identifiants d'un administrateur du domaine et propose de les enregistrer avec `Export-Clixml`. Le fichier est chiffré par DPAPI : seul le même utilisateur Windows, sur le même poste, peut le relire.

## Exécution

Depuis le dossier du dépôt, toujours une simulation d'abord : elle valide les prérequis, affiche ce qui serait créé sans rien modifier dans l'AD ni le DNS, et lance l'audit.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\Main.ps1 -WhatIf
```

Puis le lancement réel :

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\Main.ps1
```

`-ExecutionPolicy Bypass` ne s'applique qu'à ce lancement : la stratégie d'exécution du poste ne change pas.

## Résultats produits

- **Console** : déroulé de chaque étape, puis résumé de l'audit. Le mot de passe temporaire de chaque compte créé y est affiché **une seule fois**, pour être transmis à l'employé. Il n'est écrit nulle part ailleurs.
- **Journal** : `Logs/AgenceTools_AAAAMMJJ.log`, une ligne horodatée par action (sans aucun mot de passe).
- **Rapport** : `Reports/Audit_Agence_AAAAMMJJ_HHmm.html`, un serveur par ligne, problèmes (KO, ALERTE, ERREUR) surlignés.

L'audit dure environ deux minutes sur le labo : `Test-NetConnection` attend une quarantaine de secondes avant de déclarer KO chaque serveur injoignable.

## Comportement vérifié le 2026-12-20

| Cas | Résultat |
|---|---|
| `-WhatIf` | Prérequis validés, 3 OU, 4 comptes et 2 enregistrements annoncés sans rien créer, rapport écrit, code 0 |
| Lancement réel | OU `Finance`, `IT`, `RH` et comptes `claurent`, `lmichel`, `egarcia`, `hdavid` créés (UPN `pnom@quelquechose.lan`, changement de mot de passe exigé), enregistrements `srv-agence-app` et `srv-agence-data` créés, `dc01` déjà présent et ignoré, code 0 |
| Relance | Tout est signalé « déjà présent, ignoré », rien n'est créé en double, code 0 |
| Fichier de configuration introuvable | Message d'erreur explicite, arrêt avec le code 1 |

## Sécurité

- Aucun mot de passe dans le dépôt : les mots de passe temporaires sont tirés au hasard (générateur cryptographique), complexes, et changés par l'employé à sa première connexion.
- Le fichier d'identifiants reste hors du dépôt (`C:\Temp`). `.gitignore` exclut en plus tout `*.xml`, les journaux, les rapports et les CSV produits.
