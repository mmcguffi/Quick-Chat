# Install Quick Chat from this fork

Build from [mmcguffi/Quick-Chat](https://github.com/mmcguffi/Quick-Chat). Upstream release ZIPs have upstream behavior. The commands below work on macOS 14 or later with Git and Swift 6 or later. Xcode 16 or later is recommended. The Command Line Tools can build for the current Mac.

## Check and build

```sh
sw_vers -productVersion
xcode-select -p
swift --version
```

On a fresh install, clone the fork into an available local directory. Use an existing checkout of this fork if one is already available. Check local changes before updating it.

```sh
git clone https://github.com/mmcguffi/Quick-Chat.git
cd Quick-Chat
make
codesign --verify --deep --strict "build/Quick Chat.app"
```

Build and verify the new bundle before quitting a running installation.

### Command Line Tools fallback

If the active Swift 6 toolchain reports an invalid SwiftPM manifest or a PackageDescription linker error, try compiling directly from the same checkout:

```sh
DIRECT_BUILD=1 make
codesign --verify --deep --strict "build/Quick Chat.app"
```

If that build reports two `SwiftBridging` module definitions in the active Command Line Tools, use a temporary compiler overlay for the duplicate legacy module map. Verify the error names both `usr/include/swift/module.modulemap` and `usr/include/swift/bridging.modulemap` first. The overlay leaves the developer tools on disk intact.

```sh
overlay_dir=$(mktemp -d)
python3 - "$overlay_dir" "$(xcode-select -p)" <<'PY'
import json
from pathlib import Path
import sys

overlay_dir = Path(sys.argv[1]).resolve()
swift_include = Path(sys.argv[2]).resolve() / "usr/include/swift"
legacy = swift_include / "module.modulemap"
current = swift_include / "bridging.modulemap"
for module_map in (legacy, current):
    if "module SwiftBridging" not in module_map.read_text():
        raise SystemExit(f"Expected a duplicate SwiftBridging map in {module_map}")
empty = overlay_dir / "empty.modulemap"
empty.touch()
overlay = {
    "version": 0,
    "roots": [{
        "type": "file",
        "name": str(legacy),
        "external-contents": str(empty),
    }],
}
(overlay_dir / "swift-overlay.json").write_text(json.dumps(overlay))
PY
DIRECT_BUILD=1 SWIFT_VFS_OVERLAY="$overlay_dir/swift-overlay.json" make
codesign --verify --deep --strict "build/Quick Chat.app"
```

If the selected tools are missing or still fail, use a working Xcode 16 or later toolchain. Report the exact build error if it remains blocked.

## Install and launch

1. Check `/Applications/Quick Chat.app` and `~/Applications/Quick Chat.app` for an existing install. Reuse its location. Otherwise use `/Applications` if writable or `~/Applications`.
2. For an update, tell the user quitting Quick Chat clears its in-memory sign-in and any open Temporary Chat. Quit using the menu bar, or terminate only the Quick Chat process for the install you are updating. Move the previous bundle to a timestamped backup before copying the new bundle. Restore the backup if the copy or launch fails.
3. Copy the verified local build with `ditto`. For a fresh install in `/Applications`:

   ```sh
   ditto "build/Quick Chat.app" "/Applications/Quick Chat.app"
   codesign --verify --deep --strict "/Applications/Quick Chat.app"
   ```

4. Enable **Quick Chat** from its menu-bar icon. For a command-line setup, set the preference before launching:

   ```sh
   defaults write dev.shuaibird.quickchat feature.miniChat.enabled -bool true
   open "/Applications/Quick Chat.app"
   ```

   Use the actual destination path in these commands. A fresh preferences domain uses **⇧⌘Space**. If a previous setup has a saved shortcut, set the desired binding with **Change Shortcut…** in the menu. Locally built bundles are signed by the build script and generally launch without quarantine changes.

## Verify

1. Press **⇧⌘Space** from another app and check that the floating panel opens.
2. Press **⇧⌘N** with the panel focused and check that it requests `https://chatgpt.com/?temporary-chat=true`. If the user is signed in, verify the **Temporary chat** heading. Leave account sign-in to the user.
3. Press **Esc** to hide the panel. Reopen it with **⇧⌘Space** and confirm the session is still open.
4. Check the menu bar for the Quick Chat icon. If the global shortcut does not work, check whether macOS or another app already owns that binding. The app reports failed registration on launch.

To start Quick Chat automatically, add the installed bundle under **System Settings → General → Login Items → Open at Login** when requested.
