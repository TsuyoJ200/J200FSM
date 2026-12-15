# Building J200FSM 1.1.1

For normal use, [download the Mac app](https://github.com/TsuyoJ200/J200FSM/releases/download/manuals-v1/J200FSM.dmg). Xcode is only needed to build the app yourself.

## Run from source

1. Download the repository as a ZIP and extract it, or clone it with Git.
2. On a Mac with Xcode installed, open `Source/J200FSM.xcodeproj`.
3. Select the **J200FSM** scheme and **My Mac**, then press **Command-R**.

The deployment target is macOS 13. The Debug configuration includes diagnostic controls and Web Inspector. Debug and Release share saved preferences and manual locations for the same Mac account.

## Manuals

If `Library.catalog` contains only `Unconfigured`, you can still open local manuals. To enable **Download Library**, install the published app in Applications and run `bash ImportCatalog.sh` from this folder before building. Alternatively, copy `Contents/Resources/Library.catalog` from the published app bundle into this directory, replacing the placeholder.

The manuals are separate release assets. The app verifies each part against the SHA-256 checksums in `Library.catalog` before extraction. Use **Library → Add Manual Folders** to link existing local folders. Downloaded manuals are stored in `~/Library/Application Support/LC200-FSM/Manuals/`.

## Build a disk image

Open Terminal in this directory and run `bash Build.command`. The script builds the Release configuration, checks its resources, and creates an ad hoc signed DMG. It does not notarize or publish the app.

## Tests

Run `bash TestFolders.sh` to test manual discovery and `bash Test.sh` to test archive handling with simulated downloads. Both use temporary sample files. Neither test requires the real manuals.

This is an independent project. Toyota and Land Cruiser names and logos belong to their respective owners.
