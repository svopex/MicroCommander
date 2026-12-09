# Changelog

## 0.10.0 – 2026-12-10

- Drive menu: a custom folder on a volume linked from the home folder (e.g. /Volumes/DataDisk/Backup with the link ~/DataDisk) is saved, shown and opened via the link (~/DataDisk/Backup), so “..” leads to the home folder; this also applies to folders added earlier.
- Edit Drive Menu: Edit… button and double-click on a row – a custom folder gets its name and path changed (with Browse…, its order, visibility and shortcut are kept), an FTP/SFTP server or shared folder opens its dialog with the item selected.

## 0.9.1 – 2026-12-09

- Fix: Pack (⌥F5) failed with “File or folder not found” for a folder containing a broken symbolic link. Symbolic links are now packed into ZIP, 7z and TAR as links (just like when copying), so neither a broken link nor a link to a parent folder stops packing; links in ZIP and 7z archives are restored as links when unpacking or copying from the archive.

## 0.9.0 – 2026-12-09

- 7z and RAR archives open like a folder (Enter, ⌥F6 unpack, search in archives): 7z with LZMA/LZMA2, PPMd, BZip2, Deflate and BCJ filters, RAR 1.5–4.x and RAR5 including solid and multi-volume archives. Password-protected archives (AES-256, AES-128 for RAR 3/4) are read after entering the password; an archive with encrypted file names asks for it before opening. .7z and .rar files get the same archive icon as ZIP in the panel.
- Pack (⌥F5) can create 7z (LZMA2, solid blocks) besides ZIP, with AES-256 encryption and optionally encrypted file names. ZIP stays the default; the format is switched by the Format popup or by the .zip/.7z extension in the path, and the dialog remains fully keyboard-operable.
- Pack (⌥F5) can also create TAR and TAR.GZ (no encryption, with Unix permissions); a standalone .gz file (without TAR inside) opens as an archive with the single unpacked file.
- The “C” encryption badge after the name now also appears on .7z and .rar files besides ZIP (green = AES, green lock = file names encrypted too; red = old RAR cipher or only partly encrypted; grey crossed-out = no password; orange “!” = unreadable), and a grey crossed-out one on .tar, .tar.gz and .gz files, which cannot be encrypted.

## 0.8.0 – 2026-12-09

- Settings › Panels: a “Panel font” button (as in Salamander) changes the font and size of names in the file list; its menu offers Default font / Custom font… (a dialog to choose the font, typeface and size 8–72 pt with a sample at the real size), the preview shows the size and font name. Text is vertically centered in the row, file icons and encryption badges grow with the font; row height, Detailed mode column widths and the cells of the Icons, Thumbnails and Tiles modes adapt to the font; the font is also saved to the settings file.
- Settings › Main Window: a “Window font” button (like Panel font) changes the font and size of the toolbar, bar between panels, folder line, info line, drive bar and drive menu, terminal and F-key bar; their icons and bars grow with the size.
- Settings: option changes (hidden files, bar, color scheme, font…) take effect in the panels immediately, OK confirms them and Cancel or closing the window reverts them; keyboard shortcuts and connections are saved only with OK.

## 0.7.0 – 2026-12-06

- Pack to ZIP (⌥F5): a “Show password” checkbox shows the entered password and its confirmation as plain text (enabled only with encryption).

## 0.6.0 – 2026-12-06

- A ZIP that cannot be read (damaged, incomplete, over 4 GB without ZIP64 records, split into parts…) shows an orange exclamation mark after its name with a description of the problem. Enter and ⌥F6 no longer silently hand it to Archive Utility: they show the problem and offer extraction with ditto into a new folder in the built-in terminal, where every extracted file is listed.
- A ZIP archive without a password shows a grey crossed-out “C” badge after its name; clicking it explains that anyone can read the content and recommends AES-256 encryption.
- Encrypted ZIP archives show a “C” badge after the name – for .zip files in a folder and for items inside an archive: red = weak ZipCrypto encryption or only some files encrypted, green = AES (128/192/256); unencrypted symbolic links (they contain only the link target) do not turn the badge red. Clicking the badge shows an explanation (for a partially encrypted archive with examples of unencrypted files); the info line names the encryption method. Encryption of .zip files is not checked on network volumes.

## 0.5.0 – 2026-12-04

- Drive menu: a volume whose root is the target of a symbolic link in the home folder (e.g. ~/DataDisk → /Volumes/DataDisk) opens via the link path – “..” then leads to the home folder; the link path is shown in the menu and in Edit Drive Menu.

## 0.4.0 – 2026-12-04

- F3 viewer: text search – F7 or ⌘F opens the find bar, ⌘G / ⇧⌘G jumps to the next / previous match, Escape closes the bar.

## 0.3.0 – 2026-11-30

- Settings › Save to File… / Load from File… also transfers FTP/SFTP servers, network shared folders and the drive menu (custom folders, order, hidden items, ⌘0–⌘9 shortcuts); Keychain passwords only when checked while saving (the file is then readable only by its owner). Reset All keeps connections and the drive menu.

## 0.2.0 – 2026-11-30

- Windows network (⇧F11, drive menu › Network…): saved SMB shared folders with the password in the Keychain, mounted under /Volumes like in Finder, listed in the drive menu and in Edit Drive Menu; F12 disconnects a network volume (one in use after a prompt, forcibly), and shares mounted by the app are disconnected when it quits.
- Drive menu: after the ninth item the keys continue with A, B, C…, and all item names are aligned.
- The FTP/SFTP Servers and Network dialogs can be fully operated from the keyboard: Tab (Shift+Tab backwards) moves through the list, buttons, radio buttons, pop-up and checkboxes, Enter presses the focused button.

## 0.1.0 – 2026-11-30

- First numbered version: version and build number in the About window and this changelog (About › Changelog).
- The drive menu highlights the row under the mouse.
- FTP/SFTP servers dialog: wider list, bigger +/−/duplicate buttons, no empty space on the right; a long server address is shortened in the middle and shown in full in a tooltip.

## Development before versioning

### 2026-11-26

- F5/F6 with a “directory/new-name” target for a single item copies or moves it under the new name instead of creating a directory.

### 2026-11-24

- Pack to ZIP (⌥F5): own keyboard-friendly dialog instead of the system save dialog, move into archive, submit with Enter from the password fields.
- System dialogs (open, save) use the same language as the application.

### 2026-11-22

- Brief mode: each column is as wide as its longest name, names are no longer truncated.

### 2026-11-20

- English in the application and on the website, with a language choice in Settings.
- About: author, e-mail contact and a Report a bug on GitHub button.
- Website: theme switcher, a section for Salamander users and FAQ.

### 2026-11-19

- Project website (GitHub Pages); the About window links to the website and source code.

### 2026-11-18

- The directory line shows available space including purgeable space, with space free right now in parentheses.

### 2026-11-17

- Toolbar icon for the full-window terminal (⌘F12); ⌘F12 returns focus to the panels.
- ⌃[ / ⌃] hand focus to the terminal, ⌃↩ always inserts the full path.
- Drag and drop into a subdirectory, also within the same panel.

### 2026-11-16

- The terminal switches to full window after sending a command and after clicking a tab; mouse selection is copied to the clipboard.
- Own Permissions dialog (⌃P) including the execute bit, Duplicate command (⌘D) and more detailed progress dialogs.

### 2026-11-14

- Built-in terminal (SwiftTerm) instead of the command line, terminal tabs (⌘T) and multiple main windows (⌘N).
- File clipboard (⌘C / ⌘X / ⌘V) and drag and drop between panels and from other applications following macOS conventions.
- Automatic panel refresh after the directory changes from outside.
- Show in Finder (⇧F3); Occupied Space shows directory sizes progressively.
- All messages and prompts in the application's own style; a more detailed About window.
- Fixed panel and terminal keys can be changed in Settings › Keyboard.

### 2026-11-13

- First version: dual-pane file manager with a Rust core (local disk, ZIP/TAR/TAR.GZ, FTP, SFTP) and a Swift/AppKit UI.
- FTP/SFTP server management and a drive menu with custom folders, free ordering and ⌘0–⌘9 shortcuts.
- Find Files and Folders window (⌃F) with search in file contents and in archives.
- Settings in the style of Salamander's Configuration: keyboard shortcuts, color schemes, saving to a file.
- Change Attributes (⌘F2), Drive Information (⌘F1), Properties (⌥↩), in-place rename, delete to Trash (F8) and permanently (⇧F8).
- Dragging files from the panel to other applications and the application icon.
