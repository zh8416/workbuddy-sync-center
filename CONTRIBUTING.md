# Contributing

Thanks for your interest in WB Sync Center.

## Reporting issues

Please include:

- Windows version and build number
- WorkBuddy version (if known)
- The exact step that failed and what you expected
- The relevant lines from the app's execution log (Settings → logs are in `%APPDATA%\WB-Sync-Center\logs`)
- Whether WorkBuddy was fully closed at the time

Do **not** paste snapshots, session contents, or personal paths into public issues.

## Development setup

```bash
npm install
npm run tauri dev      # development window
npm run tauri build    # production installer
```

Requirements: Node.js 22+, Rust (MSVC toolchain on Windows), WebView2, Windows SDK.
See `README.md` for the full runtime requirement table.

## Code layout

- `src/App.tsx` — React UI. Text shown to users goes through `t()` in `src/i18n.ts`; add both zh and en entries.
- `src-tauri/src/lib.rs` — Tauri commands, settings storage, progress events.
- `bridge.ps1` — PowerShell bridge. Output must stay pure ASCII: `@@LOG@@`, `@@PROGRESS@@`, `@@RESULT@@`.
- `embedded/lib/*.psm1` — the actual sync kernel. Keep new logic here, not in the UI.
- `embedded/setup-workbuddy-sync.ps1` — new-machine initialization (identity links and session junction).
- `.github/workflows/build.yml` — CI build with a Beijing-time version stamp.

## Conventions

- PowerShell files must be saved as **UTF-8 with BOM** (Windows PowerShell 5.1 requirement).
- No absolute personal paths in source. Use `<cloud>` placeholders and runtime-injected environment variables
  (`WB_CLOUD_DIR`, `WB_EMBEDDED_DIR`, `WB_SYNC_ROOT`, `WB_USER_DATA_DIR`).
- Sync logic must be read-only until the user explicitly triggers an action; the first-run probe never writes.
- New UI strings need an English entry in `src/i18n.ts`.
- Keep the installer unsigned; document SmartScreen behavior rather than bundling certificates.

## Pull requests

1. Fork and create a topic branch.
2. Keep changes focused; explain user-visible behavior in the PR description.
3. Run `npm run build` and `npm run tauri build` locally before opening the PR.
4. CI will build a timestamped installer and attach it to a draft release for verification.
