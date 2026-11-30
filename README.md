# DigitZip

7-Zip-style archive tools in the macOS Finder's right-click menu: **Open Archive** (a 7-Zip-style window for browsing and changing what's inside), **Extract Here**, **Extract to “name/”**, quick **Add to “name.7z” / “name.zip”**, and a full **Add to Archive…** dialog. It's powered by the official [7-Zip](https://www.7-zip.org) engine, and aims to feel familiar to people coming to the Mac from Windows and 7-Zip.

Created and maintained by [DigitalSorceress](https://digitalsorceress.com). DigitZip is an independent project, not affiliated with or endorsed by 7-Zip.

## The menu

Right-click files, folders or archives in Finder and open **DigitZip ▸**:

```
DigitZip ▸   Open Archive                  ← archives only
             ──────────────
             Extract Here                  ← archives only
             Extract to "Holiday Photos/"  ← archives only
             ──────────────
             Add to Archive…               ← options dialog
             Add to "Holiday Photos.7z"    ← quick, no dialog
             Add to "Holiday Photos.zip"   ← quick, no dialog
             ──────────────
             About DigitZip
```

## Open Archive

Opens a window showing what's inside an archive, like 7-Zip's File Manager. 7z, zip and tar archives can also be changed (see [Changing an archive](#changing-an-archive)).

- **One folder at a time,** as in 7-Zip. Double-click or press Enter to go into a folder. Press Backspace or ⌘↑ to go up, `\` to go to the top, ⌘[ / ⌘] for Back and Forward, or click any part of the path bar.
- **Columns:** Name, Size, Packed Size, Modified and Encrypted by default. Right-click the column header to show others the archive type reports, such as CRC, Method, Attributes, Host OS, Created or Comment. Columns can be resized and reordered, and the list scrolls sideways when they don't fit. The layout is remembered for each archive type.
- **Sorting:** click a column header, or use View ▸ Sort By (Name, Type, Date, Size, Unsorted). Folders stay on top.
- **Flat View** lists every file in the archive at once, with a Folder column.
- **Open** (Enter or double-click) opens a file in its default app. On an archive inside the archive, it opens that one in a new window (**Open Inside**).
- **View / Quick Look** (Space or ⌘Y) previews the selected files.
- **Drag** files or folders out to Finder.
- **Extract** (toolbar) or **Copy To… / Extract To…** (⇧⌘E) extracts the selection, or everything if nothing is selected, to a folder you choose. Items keep their path relative to the folder you're looking at. **Extract All…** can put everything in a new folder named after the archive. Existing files get the same Keep Both / Replace / Skip choice as Extract Here; Replace moves the old item to the Trash.
- **Test Archive** (⌘T) checks the archive for errors and shows the result.
- **Properties / Get Info** (⌘I) shows details for the selection, or the whole archive, including the archive type, physical size and any warnings (such as data after the end of the archive).
- **Passwords:** archives with encrypted file names ask for the password before showing anything. Archives with only encrypted contents open normally and ask when you first open or extract a file. The password is remembered until the window closes.
- `.tar.gz` and similar show the files inside directly.
- Files opened, previewed or dragged out are extracted to a private temporary folder, which is deleted when the window closes.
- While an archive window is open, DigitZip shows in the Dock and has a menu bar.

### Changing an archive

7z, zip and tar archives can be changed in place. Other formats (rar, iso, `.tar.gz` and the like, split archives, and archives opened from inside another archive) are read-only, and the window's subtitle says so.

- **Add** (toolbar or File ▸ Add…) adds files and folders to the folder you're looking at. You can also drag them in from Finder; DigitZip asks first, with a **Don't ask again** option (turn the question back on in **Settings ▸ General**). If a name is already taken: **Keep Both** (adds “name 2”), **Replace** (a folder with the same name is added to, not emptied), or **Skip**. `.DS_Store` and `._` files are left out.
- **Delete** (⌘⌫, the Delete key on a Windows keyboard, or the toolbar) asks first. Deleting a folder deletes everything in it.
- **Rename** (F2, or click the name of a selected item): edit the name in the list. Renaming a folder renames everything in it.
- **New Folder** (⇧⌘N) creates “New Folder” and lets you name it.
- **Undo / Redo** (⌘Z / ⇧⌘Z) step back through the changes made in the window, until it closes. DigitZip keeps each previous version of the archive until then, which uses extra disk space for large archives.
- **Read-only** (the lock in the toolbar, or File ▸ Read-only) prevents changes, for when you just want to look. New windows remember the last setting.
- Password-protected archives stay that way: new files are encrypted with the archive's password (DigitZip asks for it if needed), and a 7z with encrypted file names keeps them encrypted.
- The archive keeps its Finder tags and permissions. If another app changes it while the window is open, the window shows the new contents when you come back to it.
- Every change rewrites the archive, so changes to a large archive take a while. A progress bar in the status bar shows how far along it is. Deleting or replacing files in a 7z with large solid blocks (7-Zip's default settings make blocks of up to 2–4 GB) means recompressing them, which can take a minute or more; DigitZip warns before the first one in a window. Renaming and adding are quick either way. If the disk doesn't have room for a new copy of the archive, it says so instead of starting. Closing the window during a change asks first; stopping leaves the archive as it was.

## Double-clicking archives

DigitZip appears in Finder's **Open With** menu for every archive type it reads. Formats macOS doesn't otherwise know (rar, zst, lz, arj, lzh, wim, split `.001`, rpm, deb, apk) open in DigitZip when double-clicked.

To have DigitZip open zip, 7z, tar, gz and the other formats Archive Utility normally handles, open DigitZip and go to **Settings ▸ Archives ▸ Open these with DigitZip**. Tick the formats you want, or click **Use DigitZip for All**. **Restore Archive Utility** switches them back. macOS asks you to confirm each file type, so switching everything means about a dozen confirmations. Types DigitZip already opens are skipped. iso disk images and jar files keep their usual apps.

**When you double-click an archive** chooses what happens:
- **Open in DigitZip** (the default): the archive window described above.
- **Extract to “name/”**: like Archive Utility, with DigitZip's smart folder.
- **Extract Here.**

This also applies to Open With ▸ DigitZip and to archives dropped on the DigitZip app.

**Settings ▸ General ▸ Menu style** chooses the wording of the menus:
- **7-Zip (Windows)**, the default: Properties, Copy To…, View. The right-click menu shows shortcuts and grays out items that don't apply.
- **macOS:** Get Info, Extract To…, Quick Look. The right-click menu hides shortcuts and items that don't apply.

Keyboard shortcuts are the same in both.

## Extracting

- **Extract Here** extracts next to the archive. If items already exist, it asks: Keep Both / Replace / Skip Existing / Cancel.
- **Extract to “name/”** creates a new folder. If `name/` already exists, it uses `name 2/` and never overwrites.
  - **Smart folder:** if the archive contains exactly one folder, that folder's contents go straight into `name/`, with no `name/name/` doubling. If it contains loose files, they're gathered into `name/`.
- If several archives are selected, each one is extracted.
- Password-protected archives prompt for the password and retry if it's wrong.
- `.tar.gz`, `.tgz`, `.tar.xz` and similar unpack in one step, straight to the files.
- macOS metadata junk (`__MACOSX/`, `._*`) is skipped.
- Supported formats include zip, 7z, rar, tar, gz, bz2, xz, zst, cab, iso, and split archives (`.001`, `.part1.rar`).

## Creating archives

### Quick: Add to “name.7z” / “name.zip”

One click, no questions, using 7-Zip's default settings.

- **Naming follows 7-Zip:** one file gives `report.zip` (extension dropped), one folder gives `Holiday Photos.zip`, and several items are named after the folder they're in.
- It never overwrites. If the name is taken, you get `name 2.zip`.
- `.DS_Store` and `._*` files are left out.
- It isn't offered when a single archive is selected, since that would read as "add into this archive". Use **Add to Archive…** for that.

### Add to Archive…

A Mac version of 7-Zip's “Add to Archive” dialog.

- **Archive name and folder.** The folder is an editable path (`~` works) with a **…** browse button. If you type a folder that doesn't exist, it offers to create it.
- **Format:** 7z, zip or tar. Changing the format updates the name's extension.
- **Compression level:** Store, Fastest, Fast, Normal, Maximum or Ultra.
- **Split into volumes:** type a size like `100M`, or pick a preset (CD, DVD, FAT, Blu-ray). This produces `name.7z.001`, `.002`, and so on.
- **Update mode:** add and replace, update and add, freshen, or synchronize. These apply when the archive already exists, and the button then says **Update**.
- **Path mode:** relative, full or absolute paths.
- **Options:**
  - Leave out macOS junk, on by default.
  - Move originals to Trash afterward. This is 7-Zip's “delete files after compression”, but you can undo it.
- **Encryption:** password with confirmation, and a show-password option.
  - 7z uses AES-256 and can encrypt file names, too.
  - For zip you choose between ZipCrypto and AES-256. ZipCrypto opens anywhere but is weak. AES-256 is strong, but macOS Archive Utility and Windows Explorer can't open it.
- **Advanced ▸** (collapsed by default): compression method, dictionary size, word size, solid block size, CPU threads, and extra 7-Zip parameters. Options that don't apply to the chosen format are grayed out.
- Your settings are remembered between uses. Passwords are not.

## Progress and canceling

Jobs that take more than a moment show a small floating window. It shows the file being worked on, a progress bar, and **Cancel**. When several jobs are queued, it shows "2 of 5" and the button becomes **Cancel All**. Quick jobs never flash the window.

What canceling leaves behind:
- **Extract to “name/”:** nothing. The temporary folder is removed.
- **Extract Here:** files already extracted stay, as in 7-Zip.
- **New archive (quick Add to, or Add to Archive…):** nothing. No partial archive or volumes are left.
- **Updating an existing archive:** the archive is left exactly as it was before.

## Installing and building

Requirements: macOS 14 or later, Xcode, and `brew install xcodegen sevenzip`.

```sh
scripts/build.sh            # generate the Xcode project and build into ./build
scripts/build.sh --install       # also install to /Applications (all users) and launch it
scripts/build.sh --install-user  # or install to ~/Applications (just you) instead
```

Installing removes any other copy, so there's only ever one DigitZip: a copy in the other Applications folder goes to the Trash, and the copy in `./build` is unregistered so Open With and the Finder menu don't pick it up. `/Applications` needs an admin account. Your settings and default-app choices carry over.

Or run `xcodegen generate` and open `DigitZip.xcodeproj` in Xcode. Edit `project.yml`, not the generated project.

**Signing:** copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` (git-ignored) and choose one option:
- your Apple Development team ID, or
- a code-signing certificate you created yourself in Keychain Access. `build.sh` signs with `codesign` directly, because Xcode rejects self-made certificates.

Either works for running DigitZip on your own Mac.

**Turn on the extension:** go to **System Settings → General → Login Items & Extensions**, find the Finder section, and turn on **DigitZip**. Opening DigitZip.app shows whether it's on, and has a button that takes you there.

### Troubleshooting

- **The DigitZip menu is missing or outdated:** relaunch Finder. Option-right-click Finder in the Dock and choose **Relaunch**, or run `killall Finder`.
- **No “Extracted…” notifications:** go to **System Settings → Notifications → DigitZip** and turn on **Allow Notifications**.
- **"DigitZip would like to access files in…":** the first time you use it in Desktop, Documents or Downloads, macOS asks for permission once. Click Allow.
- **Logs:** `log show --last 10m --info --predicate 'subsystem == "com.digitalsorceress.DigitZip"'`

## How it works

```
Finder right-click → DigitZipFinder (Finder Sync extension, sandboxed: only draws the menu)
                          │  digitzip://extract | compress | add-dialog | examine | about
                          ▼
                     DigitZip.app (background app; Dock icon only while an archive window is open)
                          → job queue → bundled 7zz → notification
                          → archive browser (Open Archive)
```

- **App/**: the background app. It runs extract and compress jobs one at a time, shows the Add to Archive dialog and the archive browser, and asks about passwords and existing files.
- **FinderExtension/**: the Finder Sync extension that builds the **DigitZip ▸** menu.
- **Shared/**: archive-type rules, naming, and the request URL format, used by both.
- **project.yml**: the XcodeGen spec.

The app quits by itself about 30 seconds after its last job or window. Work in progress is written to hidden temporary files and renamed when complete, so half-finished archives or folders never appear. Passwords are sent to 7-Zip privately, never as command-line arguments (which any app on the Mac can read while 7-Zip runs).

See [CHANGELOG.md](CHANGELOG.md) for what's changed.

## AI transparency

DigitZip is developed with AI assistance. Most of the code, documentation and the app icon were written by [Claude](https://www.anthropic.com/claude) (Anthropic's AI model, via Claude Code) working with me: I set the direction, design and feature decisions, and tested each feature on my own Mac before it was committed. Commits written with Claude's help carry a `Co-Authored-By: Claude` line, so you can see which ones in the history.

7-Zip itself (the `7zz` engine DigitZip bundles) is the unmodified work of Igor Pavlov and was not written or changed with AI.

## License

DigitZip's source code is available under the [PolyForm Noncommercial License 1.0.0](LICENSE.md). You're free to use, study, change and share it for any noncommercial purpose: personal use, hobby projects, research, education, and use by charities, schools, public research and government organizations. Selling DigitZip, or using it commercially, is not permitted. Because it restricts commercial use, this is a source-available license, not an OSI-approved open-source one.

### 7-Zip

DigitZip bundles the unmodified `7zz` binary from [7-Zip](https://www.7-zip.org) by Igor Pavlov. 7-Zip is not covered by DigitZip's license: it is licensed under the [GNU LGPL with the unRAR restriction](https://www.7-zip.org/license.txt) (the RAR code may be used to extract RAR archives but not to create a RAR compressor). Its source code is available from [7-zip.org](https://www.7-zip.org/download.html).
