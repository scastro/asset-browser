# Asset Browser

A desktop app for browsing all your game assets in one place: 3D models, images, sprite sheets and animations, across any number of folders.

![A package open in Asset Browser](docs/package.png)

It works out which folders are packages, draws a thumbnail for everything, and plays animations right in the grid. Nothing is imported or copied, and it is built to stay quick with hundreds of thousands of assets.

For Windows and macOS. Made with Godot 4.8, without add-ons.

## Features

**Browse**

- Finds packages inside your folders and inside zips. A zip that is already unpacked beside itself is not listed twice.
- Plays sprite sheets, numbered image files and 3D clips in the grid.
- Search and filters, for one package or for everything at once.
- Double-click an asset for a large view: turn, move and zoom a model, or zoom into a picture. The arrow keys go to the next one.

![The large view](docs/large-view.png)

**See models as they were meant**

- Models get the texture they ask for, even when it sits in another folder or has another format.
- Clips stored in separate files play on a character from the same package when the bones match.
- Files that hold several characters in one spot show them one at a time.

**Organize**

- Favorites and collections, for single assets or whole packages.
- Rename, merge and split packages when the app divided them wrong. Nothing moves on your disk, and you can undo it.
- Find files and folders with identical contents, and move the copies you choose to the Recycle Bin or Trash.

**Keep up with your folders**

- Checks for changes when it opens, and only reads again what changed.
- Remembers your assets while a drive is unplugged.
- Marks deleted files as missing until you remove them from the catalog.

### Your files are safe

The app only reads your asset folders. The one exception is deleting duplicates you ticked yourself: it asks first, always keeps one copy, and compares the contents again right before deleting.

## Formats

| | Shown | Listed only |
| --- | --- | --- |
| Models | GLB, glTF, FBX, OBJ | DAE, BLEND, MAX |
| Images | PNG, JPG, WebP, SVG, TGA, BMP | GIF, PSD, AI, EPS |
| Archives | ZIP | RAR, 7Z, Unity packages |

## Getting started

You need [Godot 4.8](https://godotengine.org/download).

1. Open the project in Godot and press F5.
2. Choose **Add folder** and pick a folder with assets.

On Windows, `run.bat` starts the app without opening the editor. It uses the `godot` on your PATH, or the one the `GODOT` variable points to. You can also set the variable in a file called `local.bat` beside it, which git ignores:

    set "GODOT=C:\path\to\Godot.exe"

### Build the app

Install the export templates (**Editor > Manage Export Templates**), then use **Project > Export**, or run `build.bat` on Windows.

- `build/windows/AssetBrowser.exe` is the whole app in one file. It is not signed, so Windows may warn about an unknown publisher.
- `build/mac/AssetBrowser.zip` holds the app for Intel and Apple Macs, macOS 11 or later. It is not notarized, so macOS blocks it the first time. Allow it under **System Settings > Privacy & Security**.

## Where data is kept

| System | Folder |
| --- | --- |
| Windows | `%APPDATA%\AssetBrowser\catalog` |
| macOS | `~/Library/Application Support/AssetBrowser/catalog` |

Deleting that folder resets the app completely. **Re-scan everything** rebuilds only what the app worked out, and keeps your folders, collections and corrections. The built app and the one started from Godot share this folder, so run one at a time.

The catalog is also written there as tab-separated text, so scripts and other tools can search it:

- `packages.tsv`: every package, with its counts and location.
- `assets.tsv`: every asset, with its type, formats, package and file.
- `collections.tsv`: what is in your favorites and collections.

## Code

| File | Job |
| --- | --- |
| `src/app.gd` | Main window, pages, search and filters |
| `src/scanner.gd` | Walks folders on a background thread and finds packages |
| `src/grouping.gd` | Turns files into cards: formats of one model, numbered sequences |
| `src/sheet_detector.gd` | Finds the frame grid and clips of a sprite sheet |
| `src/asset_loader.gd` | Opens images and models, fills in textures, borrows clips |
| `src/fbx_textures.gd` | Reads which textures an FBX asks for |
| `src/thumbnailer.gd` | Makes and stores thumbnails |
| `src/catalog.gd` | Saves everything, merges updates |
| `src/text_catalog.gd` | Writes the plain text copy of the catalog |
| `src/collections.gd` | Favorites and collections |
| `src/duplicate_finder.gd` | Finds identical files and folders on a background thread |
| `src/duplicate_remover.gd` | Checks once more and moves copies to the Recycle Bin or Trash |
| `src/duplicates_page.gd` | The Duplicates page |
| `src/pick_dialog.gd` | Choosing from a long list, used to merge and split |
| `src/viewer.gd` | The panel on the right, and the large view |

### Tests

Each test is a scene that makes its own files and prints PASS or FAIL:

    Godot --headless --path . res://tests/scanning.tscn

| Test | Checks |
| --- | --- |
| `updates` | The catalog follows new, changed and deleted packages, and unplugged drives |
| `scanning` | Interrupted scans, and how packages, models, animations and textures are recognized |
| `collections` | Collections survive re-scans and restarts |
| `thumbs` | A file that cannot be read for a moment is tried again |
| `duplicates` | Only real copies are found, and one always stays |
| `packages` | Renaming, merging, splitting and undoing |
| `viewer` | Clicking, dragging and scrolling in the viewer |

`large` times a made-up catalog of 240,000 assets. `walkthrough` opens a folder of your own and saves pictures of the main screens.

## Credits

The screenshots show the [KayKit Dungeon Remastered](https://kaylousberg.com) pack by Kay Lousberg (CC0).
