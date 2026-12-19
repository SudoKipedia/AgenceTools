# AgenceTools

Outil PowerShell d'ouverture d'agence, lancé depuis un poste Windows 11 hors domaine : validation de l'environnement, création des comptes AD et des enregistrements DNS, audit réseau et système avec rapport HTML.

## Prérequis

Dans PowerShell en administrateur, sur le poste d'administration.

Outils RSAT (modules ActiveDirectory et DnsServer) :

```powershell
Get-WindowsCapability -Name RSAT* -Online | Add-WindowsCapability -Online
```

WinRM et TrustedHosts, pour joindre le contrôleur de domaine depuis un poste hors domaine (démarrer WinRM avant de modifier TrustedHosts) :

```powershell
Start-Service WinRM
Set-Item WSMan:\localhost\Client\TrustedHosts -Value '192.168.33.10' -Force
```

## Configuration

Adapter `config.json` au labo (IP du contrôleur de domaine, domaine, seuil disque). Si le fichier `CredentialFile` n'existe pas, l'outil demande les identifiants d'un administrateur du domaine et propose de les enregistrer.

## Exécution

Depuis le dossier du dépôt, simulation puis lancement réel :

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\Main.ps1 -WhatIf
powershell -NoProfile -ExecutionPolicy Bypass -File .\Main.ps1
```

Le journal est écrit dans `Logs/` et le rapport d'audit dans `Reports/`. Le mot de passe temporaire de chaque compte créé est affiché une seule fois dans la console.
