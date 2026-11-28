#Requires -Version 5.1
<#
.SYNOPSIS
    Crée le raccourci « Minuterie d'alimentation » (dans le menu Démarrer par défaut).
    Le raccourci pointe vers MinuterieAlimentation.ps1 situé à côté de ce script.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\CreerRaccourci.ps1              # menu Démarrer
    powershell -ExecutionPolicy Bypass -File .\CreerRaccourci.ps1 -Bureau      # + bureau
    powershell -ExecutionPolicy Bypass -File .\CreerRaccourci.ps1 -Ici         # + dossier du dépôt
    powershell -ExecutionPolicy Bypass -File .\CreerRaccourci.ps1 -Supprimer   # retire tous les raccourcis
#>
param(
    [switch]$Bureau,     # ajoute aussi un raccourci sur le bureau
    [switch]$Ici,        # ajoute aussi un raccourci dans le dossier du dépôt
    [switch]$Supprimer   # supprime les raccourcis (menu Démarrer, bureau et dépôt)
)

$ErrorActionPreference = 'Stop'

$name   = "Minuterie d'alimentation.lnk"
$app    = Join-Path $PSScriptRoot 'MinuterieAlimentation.ps1'
$psExe  = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

$startMenu = [Environment]::GetFolderPath('Programs')
$desktop   = [Environment]::GetFolderPath('Desktop')

if ($Supprimer) {
    foreach ($dir in $startMenu, $desktop, $PSScriptRoot) {
        $path = Join-Path $dir $name
        if (Test-Path -LiteralPath $path) {
            Remove-Item -LiteralPath $path
            "Supprimé : $path"
        }
    }
    return
}

if (-not (Test-Path -LiteralPath $app)) { throw "Introuvable : $app" }

$targets = @($startMenu)
if ($Bureau) { $targets += $desktop }
if ($Ici)    { $targets += $PSScriptRoot }

$shell = New-Object -ComObject WScript.Shell
foreach ($dir in $targets) {
    $path = Join-Path $dir $name
    $lnk = $shell.CreateShortcut($path)
    $lnk.TargetPath       = $psExe
    $lnk.Arguments        = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$app`""
    $lnk.WorkingDirectory = $PSScriptRoot
    $lnk.IconLocation     = "$env:SystemRoot\System32\shell32.dll,27"
    $lnk.WindowStyle      = 7   # démarrage réduit : pas de flash de console
    $lnk.Description      = "Programmer la mise en veille, la veille prolongée ou l'arrêt du PC"
    $lnk.Save()
    "Créé : $path"
}
