# gallery-dl PowerShell WPF Wrapper

Simple Windows PowerShell GUI front-end for [gallery-dl](https://github.com/mikf/gallery-dl).

## Features

- Destination folder picker
- Optional browser cookie loading with browser and profile selection
- List of URLs (add, paste, drag & drop, remove, clear)
- Per-URL pending, passed, and failed statuses, with failed items highlighted
- URL list filtering by status (all, failed, passed, or pending)
- Dark-styled lists and dropdowns with clear hover and selection states
- Optional estimated total media-item input for the progress bar
- Per-media-item progress bar, `HH:mm:ss` ETA, and log output (stdout / stderr separated by tag)
- Archived gallery metadata for each URL downloaded
- Copy log to clipboard
- Successful downloads start a 15-second auto-close countdown in the GUI, which can be cancelled

## Requirements

- Windows PowerShell 5.1 or PowerShell 7+
- gallery-dl installed (e.g. `pip install gallery-dl`) and on PATH, or in a typical Python Scripts folder.
- FFmpeg is discovered automatically for gallery-dl's yt-dlp downloader when available.

## Run

Right-click `GalleryDlGui.ps1` and choose "Run with PowerShell" or from a PowerShell terminal:

```powershell
pwsh -File .\GalleryDlGui.ps1
```

Browser cookie loading can be enabled and configured when starting the wrapper by
passing both `-Browser` and `-BrowserProfile`:

```powershell
.\gallery-dl-main.ps1 -Browser chrome -BrowserProfile Default
```

The matching browser and profile are selected automatically in the UI and the
**Load cookies from browser** option is enabled. The same values can be selected
manually in the browser controls. Supported browser choices and profiles are
populated from detected local browser data; explicitly supplied values are also
retained in the controls so they can be passed to gallery-dl.

If only `-Browser` is supplied, the first detected profile for that browser is
selected automatically. If only `-BrowserProfile` is supplied, the wrapper uses
it when exactly one detected browser has a matching profile; otherwise, select
the browser and profile in the UI.

When all downloads complete successfully, the wrapper plays `notification.wav`.
The main window then displays a 15-second countdown before closing. Click
**Cancel countdown** to keep the window open.
Adjust its playback volume from 0 (muted) to 100 (full volume), for example:

```powershell
.\gallery-dl-main.ps1 -NotificationVolume 35
```

You can provide the total number of media items when starting the wrapper. The
value is placed in the **Total media items** field and can still be adjusted
before downloading:

```powershell
.\gallery-dl-main.ps1 -TotalCount 125
```

The progress bar counts completed media items, not source URLs. gallery-dl discovers
the total while processing each URL. If **Total media items** is blank, the number
of URLs is used as the initial estimate. If the total is known or can be estimated,
enter it before downloading. The value is only an estimate: if gallery-dl discovers
more items, the progress bar maximum expands automatically. Once at least one item
has completed, the UI displays the estimated remaining time as `HH:mm:ss`; it is
based on the observed completion rate and is unavailable until progress begins.
Output and errors are appended to the log as gallery-dl emits them.
Each URL in the list starts as **Pending** and changes to **Passed** or
**Failed** when processing finishes. Failed URLs are highlighted in red. Use
the status dropdown beside the URL controls to show all URLs or only failed,
passed, or pending ones; filtering the list does not change which URLs the
**Download** button processes.

The destination is the output root. The included configuration organizes Facebook
sets below that root as `facebook\<username>\set_<id>`, so files may not appear
directly in the selected folder. A successful process with no downloaded items is
reported as a warning, rather than as a completed download.

Every URL is processed with gallery-dl's `--write-info-json` option. The wrapper
also enables gallery-dl's per-file metadata output, including private metadata
fields, and copies both gallery-level and individual-media metadata into an
`archive` folder beside the script. Each archive file contains all metadata
fields provided by gallery-dl. Media metadata is combined with its related
gallery metadata when available, so gallery fields such as
`first_photo_id` are retained when an individual item has no ID. Archive names
include the uploader ID, extractor, media/post/set/tweet ID, and a fresh unique
ID. It uses `user_pfbid` for Facebook, `owner_id` for Instagram, and `author.id`
for Twitter when those fields are available.
For example:

```text
archive\upfbid_123456 - (facebook)789012-GfmsUid_a1B2c3D4eF.info.json
archive\userId_100057253302227 - (facebook)1467428448508918-GfmsUid_k4L5m6N7oP.info.json
archive\ownerId_123456 - (instagram)789012-GfmsUid_f6G7h8J9kL.info.json
archive\authorId_123456 - (twitter)789012-GfmsUid_m1N2p3Q4rS.info.json
```

Gallery-level `info.json` and per-media `.json` metadata files generated under
the selected destination are left in place. The uniquely named archive copies
prevent later URLs or media items from overwriting archived metadata.

The wrapper also handles Windows paths ending in a backslash when launching
gallery-dl, so a selected folder such as `C:\Users\you\Downloads\` is valid.

When FFmpeg is found, its executable path is passed through to gallery-dl's
yt-dlp downloader as `--ffmpeg-location`. This enables format merging for
video downloads. If FFmpeg cannot be found, downloads still run, but
gallery-dl features that require FFmpeg may fail.

## Roadmap / Ideas

- Parallel downloads with a configurable concurrency limit
- Per-item status & retry
- Settings persistence (last destination path, window size)
- Dark / light theme toggle
- Drag in text files containing URLs

## License

MIT (add a LICENSE file if distributing)
