## Which file do I need?

| Your computer | Download |
| --- | --- |
| Mac | `Wren-…dmg` |
| Windows | `Wren-…-windows-x64-setup.exe` (or the `.zip` to run without installing) |
| Linux, Intel/AMD | `Wren-…-linux-x64.AppImage`, `.deb` (Ubuntu, Debian) or `.tar.gz` |
| Linux, ARM | `Wren-…-linux-arm64.AppImage`, `.deb` or `.tar.gz` |

The `-mac.zip` file is the same Mac app, for people who prefer a zip.

Wren updates itself: the Mac app, the Windows installer copy and the Linux
AppImage download each new version and ask you to restart. The `.deb`,
`.tar.gz` and Windows `.zip` copies show a link here instead.
`wren-update.json` is what they read: the version, and each file's SHA-256,
signed with the Wren key.

**Coming from 0.2.0 or older on a Mac?** Download the `.dmg` by hand this once
and drag Wren over the old one. The app has a new certificate, so the old copy
cannot fetch it by itself. macOS asks once more for the microphone, the camera
and Wren's saved keys. After that, updates work by themselves again.

The first time you open it:

- **Mac:** nothing special. Wren is signed with an Apple certificate and
  checked by Apple.
- **Windows:** Wren has no paid Windows certificate, so Windows asks. On the
  blue "Windows protected your PC" box, click **More info**, then
  **Run anyway**.
- **Linux (AppImage):** make the file runnable first:
  `chmod +x Wren-*.AppImage`
