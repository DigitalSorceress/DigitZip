# Changelog

What's new in DigitZip. The newest changes are at the top. There hasn't been a release yet: when there is, the "Unreleased" heading becomes its version number and date (the first will be 0.1.0).

## Unreleased

### Security

- **Passwords stay off the command line.** DigitZip used to pass archive passwords to 7-Zip as a command-line argument, which any app on the Mac can read while 7-Zip runs. It now sends them to 7-Zip privately, for extracting, browsing, testing, creating and changing archives.

### Added

- **Change archives from the archive window** (7z, zip and tar). "Examine Archive" is now **Open Archive**.
  - **Add** files and folders with the toolbar, File ▸ Add…, or by dragging them in from Finder (asks first, with "Don't ask again"; Settings ▸ General turns the question back on). Keep Both / Replace / Skip when a name is taken.
  - **Delete** (⌘⌫ or the Delete key), **Rename** (F2, or click a selected name), **New Folder** (⇧⌘N).
  - **Undo / Redo** for every change until the window closes.
  - **Read-only** lock in the toolbar for just looking. Other formats, and archives opened from inside another archive, are always read-only.
  - A warning before deleting or replacing files in a 7z with large solid blocks (it can take a minute or more), and a clear message when there isn't enough free disk space for the change.
  - Password-protected archives stay protected, and archives keep their Finder tags and permissions.
- **Install to /Applications**: `scripts/build.sh --install` now installs for all users in `/Applications`; `--install-user` installs to `~/Applications` as before. Installing removes other copies so Finder and Open With only see one DigitZip.
- **Double-click archives to open them in DigitZip.** Settings now has an **Archives** tab:
  - **When you double-click an archive:** Open in DigitZip, Extract to “name/” (like Archive Utility), or Extract Here. Also used for Finder's Open With ▸ DigitZip and archives dropped on DigitZip.
  - **Open these with DigitZip:** choose per format (zip, 7z, rar, tar, gz, bz2, xz, zst…) whether DigitZip or Archive Utility opens it, or switch them all at once.
  - DigitZip appears in Finder's Open With menu for every archive type it reads, and macOS now recognizes formats it didn't know before (rar, zst, lz, arj, lzh, wim, .001, rpm, deb, apk), which open in DigitZip.
- **App icon**: a black “D” with a zipper pull on a light tile. The DigitZip ▸ item in Finder's right-click menu shows the same D and pull. It's drawn in code by `scripts/make-icon.swift`, so it can be tweaked and regenerated.
- **Open Archive** (first called Examine Archive): a 7-Zip-style window for looking inside an archive, from DigitZip ▸ Open Archive, or by opening an archive with DigitZip.
  - One folder at a time, with a path bar, Up, Back and Forward, and Flat View.
  - Sortable columns. Right-click the header to show any column the archive type reports. Column layouts are remembered per archive type.
  - Open files in their default app, Quick Look them, drag them out to Finder, or extract the selection or everything to a folder you choose.
  - Open Inside: browse an archive inside the archive.
  - Test Archive, and a Properties / Get Info sheet with archive details and warnings.
  - Password prompts for encrypted file names and encrypted contents.
  - Menu bar and Dock icon while an archive window is open.
- **Settings ▸ Menu style**: 7-Zip wording (Properties, Copy To…, View) or macOS wording (Get Info, Extract To…, Quick Look).
- **Progress window** with Cancel / Cancel All. It appears only for jobs longer than about 0.6 s, and canceled jobs clean up after themselves.
- **Add to Archive…** dialog: name and folder, format (7z, zip, tar), compression level, split volumes, update and path modes, encryption, Advanced options. Remembers settings.
- **Add to “name.7z” / “name.zip”**: one-click archives with 7-Zip's naming that never overwrite.
- **About DigitZip** panel with credits and links.
- **Extract Here** and **Extract to “name/”** from Finder's right-click menu, with a password prompt, Keep Both / Replace / Skip for existing files, smart folder (no `name/name/`), and one-step `.tar.gz` / `.tgz` / `.tar.xz`.
