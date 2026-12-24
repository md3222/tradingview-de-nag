# macOS

Tested 2026-12-24 against the official `TradingView.app` 3.5.1 (build 8500), Electron 45.2.1, universal binary, on macOS 15.4.1.

## Layout

The official macOS app is a normal Electron bundle:

```
/Applications/TradingView.app/
  Contents/
    Info.plist
    Frameworks/Electron Framework.framework/...
    MacOS/TradingView
    Resources/
      app.asar            <- patched in place
      app.asar.unpacked/  <- native .node modules (keytar, tvdbridge, classic_level, notificationstate)
```

`tv-free.sh` defaults to `/Applications/TradingView.app/Contents/Resources/app.asar`. You can pass either the bundle or the asar:

```bash
./tv-free.sh --app=/path/to/TradingView.app
./tv-free.sh --app=/path/to/app.asar
```

## Usage

```bash
./tv-free.sh                  # patch app.asar + /etc/hosts ad sinkhole
./tv-free.sh --no-ads         # app patch only
./tv-free.sh --status         # version, patch state, backup, hosts, fuse, agent
./tv-free.sh --revert         # restore latest app.asar backup + remove hosts block
./tv-free.sh --revert --no-ads  # restore app.asar only, keep hosts
./tv-free.sh --install-agent  # optional: auto re-patch after app updates
./tv-free.sh --uninstall-agent
```

Restart TradingView after patching or reverting.

- **No sudo for the app patch** when you own the bundle (typical Homebrew cask or drag-install). The script checks write access and only uses `sudo` when the bundle is root-owned. `sudo` is still needed for the optional `/etc/hosts` sinkhole; use `--no-ads` to skip it.
- **Idempotent**: if `app.asar` already has the patch, the app-rewrite steps are skipped.
- **Backup**: the original is saved as `Contents/Resources/app.asar.bak.<timestamp>`. `--revert` restores the newest one.

## What the macOS patch does

Same payload as Linux:

- `preload/platform-preload.js` gets a bootstrap executed via `webFrame.executeJavaScript`:
  - `localStorage["forcefeaturetoggle.tvd_paid_only_access"] = "false"`
  - `localStorage["forcefeaturetoggle.drawings_per_chart_limit"] = "false"`
  - `wallInterceptor("paywall")` hides `customIntervals`, `customSecondIntervals`, `secondsIntervals`, `tickIntervals`, `desktopPaidOnlyAccess`
  - raises the client-side plan caps: `MULTIPLE_CHARTS.limit = 16`, `DRAWINGS_ON_CHART.limit = 100000` (marker `__tvLimitGuardInstalled`)
  - starts the read-only trial watcher
- `index.js` gets a `tvd:set-notification` handler that shows a native Electron notification for the trial watcher (`__tvTrialNotify`).

macOS-specific handling:

- **ASAR integrity fuse preflight**: the Electron Framework binary is scanned for its fuse wire. If `EnableEmbeddedAsarIntegrityValidation` is enabled, the script aborts before touching the app. The tested 3.5.1 build has it disabled, same as the Linux/Windows builds.
- **Native modules**: discovered from `app.asar.unpacked` and verified to stay marked `unpacked: true` in the repacked header (adds `build/notificationstate.node`, which is present on macOS in addition to the three Linux ones).
- **Quarantine**: after patching, `com.apple.quarantine` is cleared from the app bundle so Gatekeeper does not re-assess the now-modified bundle on next launch.
- **Signing**: the script does not re-sign. Modifying `app.asar` invalidates the sealed code signature (`codesign --verify` fails, expected). The app still launches because the ASAR integrity fuse is disabled; leaving the signature alone keeps the Keychain identity used by `keytar` for saved credentials. If macOS ever refuses to launch the patched bundle, restore the backup or reinstall the app.

## Auto re-patch after updates (LaunchAgent)

TradingView updates replace `app.asar`, so the patch has to be re-applied. On macOS you can install a user LaunchAgent that runs `tv-free.sh --no-ads` every 30 minutes and at login; when the asar is already patched it exits immediately.

```bash
./tv-free.sh --install-agent
./tv-free.sh --status          # Agent: installed and loaded
./tv-free.sh --uninstall-agent
```

- Plist: `~/Library/LaunchAgents/com.tradingview.denag.plist` (label `com.tradingview.denag`, interval 1800 s, `RunAtLoad`).
- Log: `~/Library/Logs/tv-free-agent.log`.
- The plist stores the absolute path of the script and the target `--app=...`, and adds the current `node` directory to `PATH` (launchd's default `PATH` does not include Homebrew/nvm).
- Requires the app bundle to be writable by your user (no sudo). If it is root-owned, `--install-agent` exits with an error.
- Moving/deleting the repo breaks the agent; re-run `--install-agent` from the new location or `--uninstall-agent`.

## Verify

State check:

```bash
./tv-free.sh --status
# Platform: Darwin
# App:      /Applications/TradingView.app/Contents/Resources/app.asar
# Version:  3.5.1
# Patched:  yes
# Backup:   /Applications/TradingView.app/Contents/Resources/app.asar.bak.<timestamp>
# Hosts:    absent
# Fuse:     disabled (EnableEmbeddedAsarIntegrityValidation)
```

Local Storage marker:

```bash
strings -a "$HOME/Library/Application Support/TradingView/Local Storage/leveldb/"*.log |
  grep -A1 __tv_paywall_guard
```

Functional check with a temporary debug port (Node 22+; `tools/tvcheck.js` uses the built-in `WebSocket`):

```bash
/Applications/TradingView.app/Contents/MacOS/TradingView \
  --remote-debugging-port=9222 --remote-allow-origins='*' &
sleep 15
node tools/tvcheck.js
```

Expected on the tested 3.5.1 build (guest profile):

```
TARGET https://www.tradingview.com/chart/
href "https://www.tradingview.com/chart/"
guard true
watch true
auth false
user "Guest"
toggle false
marker "<epoch-ms>"
limitGuard true
limitMarker "<epoch-ms>"
drawFlag "false"
limits {"charts":16,"drawings":100000}
modal false
res "3"
modal2 false
```

`res "3"` after `tvcheck.js` asks for 2m is the expected fallback to the nearest allowed interval; the custom-interval modal stays gone (`modal2 false`).

You can also drive it manually with `tools/cdp.js`:

```bash
WS=$(curl -s http://127.0.0.1:9222/json |
  jq -r '.[] | select(.url|startswith("https://www.tradingview.com/chart")) | .webSocketDebuggerUrl' |
  head -1)
node tools/cdp.js "$WS" 'window.__tvPaywallGuardInstalled'                             # true
node tools/cdp.js "$WS" 'window.__tvLimitGuardInstalled'                               # true
node tools/cdp.js "$WS" 'window.TradingView.isFeatureEnabled("tvd_paid_only_access")'  # false
```

## Revert

```bash
./tv-free.sh --revert
```

restores the newest `app.asar.bak.*` and removes the hosts block. Manual restore:

```bash
cp /Applications/TradingView.app/Contents/Resources/app.asar.bak.<timestamp> \
   /Applications/TradingView.app/Contents/Resources/app.asar
```

or reinstall: `brew reinstall --cask tradingview`.

## Limitations

- Server-side entitlements are untouched. 2m still falls back to 3m; only the modal is removed. The 2-indicator cap stays server-enforced (`study_limit_exceeded`).
- Drawings and multi-chart caps are removed client-side; whether the server accepts a saved signed-in layout with >30 drawings or >1 chart was not tested (guest profile only).
- The guard update replaces an older injected bootstrap in `preload/platform-preload.js`; re-run `./tv-free.sh --no-ads` after updating the repo to upgrade an already-patched app.
- `codesign --verify /Applications/TradingView.app` reports a modified sealed resource after patching. Expected; the bundle runs locally, but do not treat it as a signed/notarized app anymore.
- Homebrew / built-in updates replace `app.asar` (and restore the signature). Re-run `tv-free.sh` or use `--install-agent`.
- If a future TradingView build enables `EnableEmbeddedAsarIntegrityValidation`, `tv-free.sh` aborts before patching; the patched asar would not load on such a build.
- `--install-agent` is macOS-only (launchd). Linux already has `--revert`/`--status`; a systemd timer is not set up by this script.
- Not affiliated with TradingView. Use on your own installation and check the terms that apply to you.
