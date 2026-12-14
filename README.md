# Epsilon Chess

<img src="Resources/AppIcon.png" alt="Epsilon Chess app icon" width="128">

A native macOS chess game that explains its moves. The computer chooses each move with a
look-ahead search and explains it with a seven-step procedure (threats, forks, pins,
attacks, defense, least valuable unit, verification): the side panel shows which step
decided the move, the line it expects, and where the search overruled the procedure.

[epsilonchess.org](https://epsilonchess.org) · Made by [Epsilon Records](https://epsilonrecords.com). macOS 14 or later.

## Download

Get the latest `EpsilonChess-<version>-macOS.zip` from
[Releases](https://github.com/epsilon-records/epsilon-chess/releases) and unzip it. The app
is not notarized yet: the first time, right-click **Epsilon Chess** and choose **Open**.

## Screenshots

**macOS**

![Epsilon Chess on macOS](docs/screenshots/macos-main.png)

**iPhone and iPad**

| iPhone | iPad |
|---|---|
| ![Epsilon Chess on iPhone](docs/screenshots/iphone-main.png) | ![Epsilon Chess on iPad](docs/screenshots/ipad-main.png) |

## Desktop experience

Epsilon Chess uses a straightforward SwiftUI interface with native macOS layout and
standard controls. The default board is **Classic 2D**, with a green board and classic
pieces. Optional **Isometric 3D** and **Cinematic 3D** views use SceneKit-rendered board
squares and three-dimensional pieces. Drag to orbit the camera; scroll or pinch to zoom.
The Settings window uses standard forms and saves changes as you make them.

## Website

The Epsilon Chess website is in `public/` and deploys to Netlify from the repository root. The canonical domain is [epsilonchess.org](https://epsilonchess.org). See [docs/WEBSITE.md](docs/WEBSITE.md) for deployment details. Validate with `node scripts/check-site.mjs`.
