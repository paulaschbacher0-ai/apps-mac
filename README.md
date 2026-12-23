# Mes apps Mac

Trois apps natives (Swift et SwiftUI) qui refont une partie de l'interface de macOS, dans un même style noir et verre.

| App | Ce qu'elle fait |
| --- | --- |
| **Dynamic Island** | Une île autour de l'encoche : musique, volume app par app, minuteur, dépôt de fichiers, batteries de l'iPhone et des AirPods, questions à Claude à l'écrit ou à l'oral |
| **Mon Dock** | Un Dock avec loupe, pastilles de notifications et aperçu des fenêtres au survol des apps ouvertes |
| **Mon Centre** | Un centre de contrôle transparent : luminosité, son, réseaux Wi-Fi, appareils Bluetooth, mode sombre, Night Shift, capture de zone, verrouillage |

## Il te faut

- Un Mac Apple Silicon. Dynamic Island vise macOS 15 ou plus, Mon Dock et Mon Centre macOS 26 ou plus. Le tout n'a été essayé que sur macOS 27.
- Les outils de développement d'Apple, sans Xcode : `xcode-select --install`
- Pour les questions à Claude seulement : [Claude Code](https://claude.com/claude-code) installé et connecté à ton compte.

## Installer

Chaque app se compile séparément, puis s'installe dans `~/Applications` et se lance :

```sh
zsh DynamicIsland/build.sh
zsh MonDock/build.sh
zsh MonCentre/build.sh
```

Ajoute `--no-run` pour compiler sans installer. Pour lancer une app au démarrage du Mac, utilise l'option prévue dans son menu.

## Raccourcis

| Raccourci | Action |
| --- | --- |
| ⌃⌥V | Poser une question à Claude à voix haute |
| ⌃⌥E | Écrire une question à Claude |
| ⌃⌥C | Ouvrir ou fermer Mon Centre |
| ⌥ + clic sur l'icône du centre de contrôle | Ouvrir celui d'Apple |

## Autorisations

macOS les demande au premier usage. Sans elles, seule la fonction concernée est absente.

| Autorisation | App | Pourquoi |
| --- | --- | --- |
| Accessibilité | Mon Dock, Mon Centre | Pastilles et choix d'une fenêtre ; ouvrir Mon Centre depuis l'icône d'Apple |
| Enregistrement de l'écran | Mon Dock, Mon Centre | Aperçus des fenêtres ; capture de zone |
| Localisation | Mon Centre | macOS l'exige pour donner le nom des réseaux Wi-Fi ; la position n'est pas lue |
| Bluetooth | Dynamic Island, Mon Centre | Batteries, liste et connexion des appareils |
| Audio, micro, reconnaissance vocale | Dynamic Island | Volume par app et questions à voix haute |

Avec la signature simple utilisée par défaut, macOS redemande ces accords après chaque compilation. Pour l'éviter, crée dans Trousseaux d'accès un certificat de signature de code nommé `Mes apps Mac (local)` : les scripts l'utilisent s'il existe.

## Bon à savoir

- Mon Dock masque le Dock d'Apple et le remet en quittant, même après un plantage. En cas de souci : `sh MonDock/retablir.sh`
- Certains réglages (luminosité, Night Shift, mode sombre…) passent par des fonctions non documentées de macOS. Une mise à jour du système peut en faire disparaître.
