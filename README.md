# Minuterie d'alimentation

Petite application Windows pour programmer la **mise en veille**, la **veille prolongée** ou l'**arrêt** du PC, après un délai réglable ou à une heure précise.

Un seul script PowerShell (WinForms), rien à installer.

## Prérequis

- Windows 10 ou 11
- Windows PowerShell 5.1 (fourni avec Windows)

## Installation

```powershell
git clone https://github.com/AlexandreLouisnard/schedule-shutdown-sleep.git
cd schedule-shutdown-sleep
powershell -ExecutionPolicy Bypass -File .\CreerRaccourci.ps1
```

Le raccourci **Minuterie d'alimentation** apparaît dans le menu Démarrer. Options :

| Commande | Effet |
| --- | --- |
| `.\CreerRaccourci.ps1 -Bureau` | ajoute aussi un raccourci sur le bureau |
| `.\CreerRaccourci.ps1 -Ici` | ajoute aussi un raccourci dans le dossier du dépôt |
| `.\CreerRaccourci.ps1 -Supprimer` | retire tous ces raccourcis |

Le raccourci pointe vers le dossier du clone : si vous déplacez le dossier, relancez le script.

Lancement sans raccourci :

```powershell
powershell -ExecutionPolicy Bypass -File .\MinuterieAlimentation.ps1
```

## Utilisation

1. Choisissez l'action : **Veille**, **Veille prolongée** ou **Arrêt**.
2. Choisissez quand : **Dans** X h Y min, **À** une heure donnée (si elle est passée, c'est pour demain), ou un préréglage (15 min à 2 h).
3. Cliquez sur **Démarrer** (ou appuyez sur Entrée).

Pendant le compte à rebours :

- La fenêtre affiche ce qui est programmé (« Programmé : arrêt à 23:42 ») et le temps restant.
- **+15 min** repousse l'échéance, **Annuler** (ou Échap) arrête la minuterie.
- Fermer ou réduire la fenêtre ne l'annule pas : elle passe dans la zone de notification.
- Pour **voir ou annuler ce qui est programmé**, relancez simplement l'application (menu Démarrer) ou cliquez sur l'icône de notification : la fenêtre en cours réapparaît (une seule instance à la fois).
- Pour quitter complètement : clic droit sur l'icône de notification > **Quitter** (annule la minuterie, après confirmation).
- Une minute avant l'action, la fenêtre revient au premier plan avec un son pour vous laisser annuler.

## Bon à savoir

- **Le PC reste éveillé pendant le compte à rebours** : il ne se met pas en veille tout seul avant l'heure prévue (l'écran peut toujours s'éteindre).
- **Si l'heure prévue passe pendant que le PC dort** (capot fermé, etc.), l'action est annulée au réveil au lieu de se déclencher par surprise.
- **Arrêt** : l'option « Forcer la fermeture des applications » évite qu'une application bloque l'arrêt, mais les documents non enregistrés sont perdus. Elle est décochée par défaut.
- **Veille prolongée** : si elle est désactivée sur le PC, l'option est grisée et un lien **Activer (admin)…** exécute `powercfg /hibernate on` (crée le fichier `hiberfil.sys`, plusieurs Go).
- Les derniers réglages sont mémorisés dans `%APPDATA%\MinuterieAlimentation\settings.json`.

## Désinstallation

```powershell
powershell -ExecutionPolicy Bypass -File .\CreerRaccourci.ps1 -Supprimer
```

Puis supprimez le dossier du dépôt et, si besoin, `%APPDATA%\MinuterieAlimentation`.
