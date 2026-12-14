# Known limitations

## Signing, platforms, and updates

- **Upgrading from v0.5.1 or earlier.** Releases from v0.5.2 onward are signed with an Apple Developer ID and notarized by Apple, so macOS preserves privacy permissions across future updates. Updating from an ad-hoc release (v0.5.1 or earlier) to v0.5.2 or later changes the app's signing identity once, so macOS may ask one more time for **Screen Recording**, **Microphone**, **Speech Recognition**, **Location**, and **Local Network** permissions.
- **Intel Macs untested.** The universal disk image includes Intel code, but releases are tested only on Apple silicon.
- **Read-only or translocated app locations.** If OpenToolbox cannot write to its own folder or runs from a temporary location, the update window links to GitHub Releases instead of self-updating.
- **Updates apply on restart or quit.** While OpenToolbox stays running in the menu bar, a ready update waits until you choose **Restart to Update** or quit.

## System and hardware requirements

- **Summarize.** Requires macOS 26 or later on a Mac with Apple Intelligence enabled.
- **Transcribe.** Uses Apple's newer on-device speech engine on macOS 26+ and the older on-device speech recognizer on earlier versions, which determines the languages offered.
- **Record Audio.** Requires a connected microphone. If a previously chosen microphone is disconnected, it falls back to the system default when macOS has one, or asks you to choose another microphone.
- **Scan Document.** Works with scanners supported by macOS Image Capture and with a nearby iPhone or iPad through Continuity Camera (**File → Import from iPhone or iPad**).

## Recording and background jobs

- **Unsaved recordings.** Record Screen and Record Audio capture into a hidden folder inside OpenToolbox's **Unsaved Recordings** store in Application Support. If the output folder refuses a finished recording, OpenToolbox keeps it in **Unsaved Recordings** (shown in both recorders) so you can save or discard it later. If a crash or forced quit interrupts a recording in that store, the part already written appears as "Interrupted Recording" the next time the list is shown; empty interrupted recordings are removed. OpenToolbox falls back to a temporary folder only if the **Unsaved Recordings** folder cannot be used, and does not recover temporary-folder recordings after a crash or forced quit. If saving a finished temporary-folder recording fails, copy the file from the path shown in the recorder error (or in a macOS notification if the recorder was already closed and notifications are allowed for OpenToolbox).
- **Closing windows during active jobs.** Closing a window stops a Network Speed Test, Disk Speed Test, or duplicate scan running in that window. File batches already running finish while OpenToolbox stays open; with the menu bar icon off, closing the last window quits the app.

## PDF, Office, and image tools

- **Office and Markdown to PDF.** Word to PDF, PowerPoint to PDF, Excel to PDF, and PDF exports in Convert Documents render offline through macOS Quick Look (with `textutil` fallback for Word, RTF, and ODT) and WebKit. Complex layouts, fonts, animations, or multi-sheet pagination may differ from Microsoft Office or LibreOffice. Remote images and external resources in Markdown and HTML are blocked during offline rendering.
- **Web Page to PDF.** Pages load without browser cookies or logins, so pages behind a sign-in save as their sign-in page. Splitting a page into A4 or US Letter pages can cut across a line of text.
- **PDF Password.** Printing, copying, and editing restrictions depend on PDF viewers respecting them. Removing a password or restrictions requires the owner password (or the single password if one was used for both).
- **Compress PDF.** Uses Ghostscript (`-dSAFER`); password-protected PDFs must be unlocked first, and copies that are not smaller are not saved.
- **Watermark and Compress Images.** Animated GIFs and multipage TIFFs are refused, and Compress Images does not save copies that are not smaller. Watermarked PDFs keep vector graphics and searchable text, but do not preserve interactive links, form fields, comments, or outlines.

## Archives, media, and disk tools

- **Zip & Unzip.** Creates ZIP, 7z, and TAR archives, with optional password encryption for ZIP and 7z only, and cannot create RAR archives. It extracts ZIP, 7z, RAR, TAR, GZ, BZ2, XZ, and ISO archives, and refuses archives containing symlinks, hardlinks, or special files rather than publishing them.
- **Exclude Mac metadata.** Applies only when creating ZIP, 7z, and TAR archives in **Zip & Unzip → Compress** or through Finder compression actions, and is off by default. The mirrored checkbox in **Settings → Quick Access in Finder** appears only while at least one Finder compression action is enabled. Matching checks file and folder names recursively and case-sensitively for `.DS_Store`, `__MACOSX`, and names starting with `._`. Other hidden files are kept. Because matching is by name only, any folder or unrelated file with a matching name is also omitted, and compression stops if every selected item matches an excluded name. The option never scrubs file contents, modifies original files, or changes extraction.
- **Finder archive actions.** Require the installed `OpenToolbox.app` bundle and the on-demand `7zz` engine. Enabled actions register as standard Finder services rather than Quick Action extensions, so macOS shows them either at the bottom of Finder's right-click menu or in the **Services** submenu with no Quick Actions toggle needed in System Settings. Each workflow in `~/Library/Services/` stores the path of the app copy that enabled it, so after moving `OpenToolbox.app` to another folder, turn each enabled action off and back on in **Settings → Quick Access in Finder**. Turning off **Zip & Unzip** or removing `7zz` moves OpenToolbox's installed workflows to the Trash, but leaves any default-app changes made under **Open archives on double-click** intact until you change them back there, in **Default Apps**, or in Finder's **Get Info** window.
- **Finder action destinations and external volumes.** Finder actions default to **Save beside originals**, which requires write permission to the parent folder, refuses symlinked parent folders, and relies on same-volume staging with exclusive atomic renames so existing files are never overwritten. Selections spanning multiple folders, such as Finder search results, cannot save beside originals and use OpenToolbox's output folder instead. On read-only folders, symlinked parent folders, or external and network volumes without write permission or support for same-volume staging and exclusive renames, saving beside originals can fail. Setting OpenToolbox's output folder on such a volume can fail for the same reason. When that happens, turn off **Save beside originals** in the archive window and run the action again to save into a local output folder on your Mac instead.
- **Download Video.** Uses on-demand `yt-dlp` and `ffmpeg`; upstream site changes may require a newer `yt-dlp` build.
- **Disk Speed Test.** Creates and removes an uncached test file from the target folder before writing test data so it does not stay behind once the test starts. If removing that file fails, the test stops before writing and shows its path so you can delete it.

## Mac utilities, packages, and property lists

- **User-space permissions only.** Mac utilities run without administrator prompts. Launch Agents can enable and disable only your user agents in `~/Library/LaunchAgents`; `/Library/LaunchAgents` and `/Library/LaunchDaemons` are read-only. Ports & File Locks lists only processes and open files visible to your account, and can quit only processes you own.
- **File Metadata & Cleanup.** Folder cleanup refuses system folders, symlinks, and your home folder root. AppleDouble (`._*`) cleanup merges and deletes a sidecar only when its companion file exists, has no conflicting extended attributes, and neither file changes during the merge; other sidecars remain on disk.
- **Package Inspector.** Reads installer metadata and Bill of Materials (`Bom`) files without running scripts or extracting payloads. Components with unreadable, non-regular, or oversized `Bom` files (over 64 MiB) display an unavailable file list instead of payload paths.
- **Plist Viewer.** Property lists cannot store JSON `null` values. JSON inputs containing `null` remain viewable and exportable as JSON, while XML and Binary Plist export is disabled so values are not dropped.
- **Local Network & DNS.** DNS resolver and proxy inspection runs locally. Bonjour discovery runs only when you click **Scan Local Network** and requires macOS Local Network permission.
- **App Inspector.** Architecture, code signature, and entitlement inspection runs offline. Gatekeeper assessment runs only when you click **Check Gatekeeper**, which may contact Apple's notarization and revocation services through `spctl`.
