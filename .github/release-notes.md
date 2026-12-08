## Which file do I need?

| Your computer | Download |
| --- | --- |
| Mac | `Wren-…dmg` |
| Windows | `Wren-…-windows-x64-setup.exe` (or the `.zip` to run without installing) |
| Linux, Intel/AMD | `Wren-…-linux-x64.AppImage`, `.deb` (Ubuntu, Debian) or `.tar.gz` |
| Linux, ARM | `Wren-…-linux-arm64.AppImage`, `.deb` or `.tar.gz` |

The `-mac.zip` file is the same Mac app, for people who prefer a zip. Wren does
not update itself yet: download the new version from this page.

The apps are not signed with paid certificates, so your system asks before the
first open:

- **Mac:** open the app once and close the warning. Then go to
  System Settings → Privacy & Security and click **Open Anyway**.
  Or run this once in Terminal:
  `xattr -dr com.apple.quarantine /Applications/Wren.app`
- **Windows:** on the blue "Windows protected your PC" box, click
  **More info**, then **Run anyway**.
- **Linux (AppImage):** make the file runnable first:
  `chmod +x Wren-*.AppImage`
