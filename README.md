# tradingview-de-nag

Remove the free-tier nagware from the **TradingView desktop app** (Linux, Windows and macOS):

- the unclosable **"Analyze markets in TradingView Desktop"** paywall (120 s after chart start, no close button, blocks the data connection while open)
- the **"custom intervals"** upsell on 2m / 7m / 30s / tick and other non-standard timeframes
- the **client-side free-plan caps**: 30 drawings per chart and 1 chart per layout
- the **Google Ad Manager** toast in the chart
- *optional:* a passive watcher that notifies if the server ever offers a trial

Tested on Linux `tradingview 3.5.0-1` (deb, Electron 41.7.1), Windows MSIX `TradingView.Desktop_3.5.0.8375_x64` (Windows 11), and macOS `TradingView.app 3.5.1 (8500)` (Electron 45.2.1, universal build). The drawings/multi-chart limits were verified on macOS 3.5.1; the same page guard is embedded in `tv-free.sh` (Linux/macOS) and `tv-free.ps1` (Windows).

It does **not** unlock paid data or server-side entitlements. A 2m chart still falls back to 3m; the 2-indicator cap is enforced by the server (`study_limit_exceeded`), and entitlements remain whatever the server grants. The drawings and multi-chart caps above are client-side checks, so removing them lets the app create those locally; server-side validation of a saved layout was not tested on a signed-in free account.
The desktop paywall is TradingView's paid-plan gate on the desktop app itself (`tvd_paid_only_access`), so removing it breaks their terms and can get the account closed.

## What it does, in plain terms

| Annoyance | What you see without it | How it's removed |
|---|---|---|
| Desktop paywall | About 2 minutes after a chart opens, an "Analyze markets in TradingView Desktop / Upgrade now" box covers the chart. It has no close button and live data stops while it is up. | A small script added to the app's startup file switches off the app's own flag for that box (`tvd_paid_only_access`) and tells the app's popup system to drop it. |
| Custom-interval upsell | Picking 2m, 7m, 30s or tick pops an "upgrade for custom intervals" box. | The same popup filter drops that box. The chart falls back to the nearest interval your plan allows (2m becomes 3m). |
| Drawings per chart cap | After 30 drawings, adding another opens an "upgrade" box and is blocked. | Client-side only: the guard switches off the `drawings_per_chart_limit` feature toggle and raises the local `DRAWINGS_ON_CHART` cap to 100000. |
| 1 chart per layout | Multi-chart layouts in the layout menu are locked behind an upgrade paywall. | Client-side only: the guard raises the local `MULTIPLE_CHARTS` cap to 16 in the web app's in-memory plan config, so layouts up to 16 charts are selectable. |
| Ad toast | Google ads pop up in the corner of the chart. | Optional: 8 Google ad servers are pointed at nowhere in the hosts file, so the ads never load. |
| Trial watcher | Nothing. | Optional extra: every 5 minutes it checks whether your account is offered a free trial and shows a desktop notification if so. Read-only. |

The script unpacks the app's `app.asar` bundle, appends that code, packs it back, and keeps a backup of the original.
On Windows it patches a copy of the Store app in your user folder; the Store install stays untouched.

Beyond removing the nags, `tv-free.sh` also adds:

- `--status` — show app version, whether the bundle is patched, latest backup, hosts state, and the macOS ASAR integrity fuse.
- `--revert` — restore the latest `app.asar.bak.*` backup and remove the hosts sinkhole (`--revert --no-ads` leaves `/etc/hosts` alone).
- `--install-agent` / `--uninstall-agent` (macOS) — install a LaunchAgent that re-patches TradingView automatically within 30 minutes after an app update.
- Preflight safety: the macOS script checks the Electron ASAR integrity fuse and refuses to patch a build that would reject the modified asar; re-running on an already-patched app skips the app rewrite and only handles the hosts step.
- Smarter elevation: the macOS app patch needs no `sudo` when you own the app (typical Homebrew cask / user install); `sudo` is only used when needed or for `/etc/hosts`.

## Quick start

```bash
git clone https://github.com/md3222/tradingview-de-nag.git
cd tradingview-de-nag
chmod +x tv-free.sh

./tv-free.sh                 # patch app.asar + /etc/hosts ad sinkhole
./tv-free.sh --no-ads        # patch the app only
./tv-free.sh --status        # inspect current state
./tv-free.sh --revert        # restore latest backup + remove hosts block
SUDO=sudo-gui ./tv-free.sh   # optional askpass helper
```

Restart TradingView. Re-run the script after every app update, because the package replaces `app.asar`.

### macOS

```bash
git clone https://github.com/md3222/tradingview-de-nag.git
cd tradingview-de-nag
chmod +x tv-free.sh

./tv-free.sh                  # patch /Applications/TradingView.app + hosts sinkhole
./tv-free.sh --no-ads         # app patch only (no sudo when you own the app)
./tv-free.sh --status         # app version, patch state, backup, hosts, fuse, agent
./tv-free.sh --app=/path/to/TradingView.app   # custom app bundle location
./tv-free.sh --revert         # restore latest app.asar backup + remove hosts block
./tv-free.sh --install-agent  # optional: auto re-patch after app updates (LaunchAgent)
./tv-free.sh --uninstall-agent
```

The default target is `/Applications/TradingView.app/Contents/Resources/app.asar`. Patching updates the app in place (backup kept next to the original); re-run after every TradingView or `brew upgrade` update, or install the agent once and let it re-patch within 30 minutes of an update. The agent logs to `~/Library/Logs/tv-free-agent.log`.

Full details, verification and caveats: [MACOS.md](MACOS.md).

### Windows (MSIX / Store build)

```powershell
git clone https://github.com/md3222/tradingview-de-nag.git
cd tradingview-de-nag

.\tv-free.ps1                 # copy the MSIX package + patch the copy
.\tv-free.ps1 -NoAds          # app patch only
.\tv-free.ps1 -Revert         # undo
```

The Windows build lives in `C:\Program Files\WindowsApps` (SYSTEM/TrustedInstaller, read-only). The script copies the MSIX package to `%LOCALAPPDATA%\TradingView-Patched`, patches that copy, and leaves the Store app untouched. No admin for the app patch; admin only for the optional hosts sinkhole. Sign in once in the patched copy.

Full details, verification and caveats: [WINDOWS.md](WINDOWS.md).

## Requirements

**Linux**

- TradingView desktop installed from the deb (default `/opt/TradingView/resources/app.asar`). For another path: `--app=/path/to/app.asar`.
- `node` (any recent version).
- `sudo` (or `SUDO=...`), because `app.asar` and `/etc/hosts` are root-owned.
- No network: `tv-free.sh` embeds a minimal ASAR reader/writer.

**macOS**

- macOS 13 or newer (TradingView's own minimum), TradingView installed as `/Applications/TradingView.app` (or pass `--app=/path/to/TradingView.app`).
- `node` (any recent version; Node 22+ for the optional `tools/tvcheck.js` / `tools/cdp.js` verification scripts, which use the built-in `WebSocket`).
- No admin needed for the app patch when the app is owned by you (Homebrew cask / drag-install); `sudo` is only needed if the bundle is root-owned or for the optional `/etc/hosts` sinkhole.
- No network: `tv-free.sh` embeds a minimal ASAR reader/writer.

**Windows**

- Windows 10/11 + Windows PowerShell 5.1.
- TradingView installed from the Store or the official MSIX.
- No admin for the app patch; admin only for `/etc/hosts`.
- No Node install; `tv-free.ps1` runs the copied `TradingView.exe` as Node (`ELECTRON_RUN_AS_NODE=1`).

## What it changes

| Path | Change |
|---|---|
| `resources/app.asar` → `preload/platform-preload.js` | appends a page-world bootstrap: disables `tvd_paid_only_access` and `drawings_per_chart_limit`, registers the paywall wall interceptor, raises the local drawings/multi-chart caps, starts the trial watcher |
| `resources/app.asar` → `index.js` | appends a `tvd:set-notification` handler that shows a native Electron notification for the trial watcher |
| `/etc/hosts` (optional) | sinkhole for 8 Google ad domains, IPv4 and IPv6 |

On Linux and macOS the script backs up the old asar as `app.asar.bak.<timestamp>`, auto-detects the native `.node` files in `app.asar.unpacked` and verifies they stay unpacked, installs atomically, and is idempotent (an already-patched asar is left alone). On macOS the target is `TradingView.app/Contents/Resources/app.asar`; the script also clears the `com.apple.quarantine` flag from the bundle so Gatekeeper does not re-assess the modified app on next launch. `--revert` restores the newest backup and removes the hosts block.

On Windows, `tv-free.ps1` copies the installed MSIX package to `%LOCALAPPDATA%\TradingView-Patched` and patches that copy. The `WindowsApps` package is never modified; re-run the script after a Store update to refresh the copy.

## How it works

See [HOW-IT-WORKS.md](HOW-IT-WORKS.md) for the full chain and code excerpts. Short version:

- **Ads** — DNS sinkhole: no GAM address → no request → no toast.
- **Desktop paywall** — the web app's own override: `localStorage["forcefeaturetoggle.tvd_paid_only_access"] = "false"`, set at page load.
- **Timeframe paywall** — the app's `wallInterceptor("paywall")` consumes `customIntervals` / `customSecondIntervals` / `secondsIntervals` / `tickIntervals` before the modal renders.
- **Drawings / multi-chart caps** — both are client-side checks. The guard sets `localStorage["forcefeaturetoggle.drawings_per_chart_limit"] = "false"` and finds the web app's plan-config module (exports `getProductId`, `getConfig`, `getProductFeaturesConfig`) to raise `MULTIPLE_CHARTS.limit` to 16 and `DRAWINGS_ON_CHART.limit` to 100000 on the in-memory plan object. The 2-indicator cap is deliberately left alone: the client check can be bypassed, but the server still rejects the 3rd study (`study_limit_exceeded` / `RE10110`) with no data.
- **Trial watcher** — reads `/api/v1/offers/` every 5 minutes; shows a native notification when `trial` appears. Read-only; no spoofing.

## Verify

Guard installed (epoch-ms marker written to Local Storage):

```bash
strings -a ~/.config/TradingView/Local\ Storage/leveldb/*.log |
  grep -A1 __tv_paywall_guard
```

Functional test with a temporary debug port (optional; requires `jq`):

```bash
/opt/TradingView/tradingview --remote-debugging-port=9222 --remote-allow-origins='*' &
WS=$(curl -s http://127.0.0.1:9222/json |
  jq -r '.[] | select(.url|startswith("https://www.tradingview.com/chart")) | .webSocketDebuggerUrl' |
  head -1)

node tools/cdp.js "$WS" 'window.__tvPaywallGuardInstalled'                       # true
node tools/cdp.js "$WS" 'window.TradingView.isFeatureEnabled("tvd_paid_only_access")'  # false

node tools/cdp.js "$WS" '(()=>{window.TradingViewApi.activeChart().setResolution("2");return 1})()'
sleep 4
node tools/cdp.js "$WS" 'window.TradingViewApi.activeChart().resolution()'       # "3"
node tools/cdp.js "$WS" 'document.body.innerText.includes("custom intervals")'   # false
```

Expected: fallback to an allowed interval, no modal, and no paywall after 120 s.

**macOS:** the Local Storage marker lives under `~/Library/Application Support/TradingView`:

```bash
strings -a "$HOME/Library/Application Support/TradingView/Local Storage/leveldb/"*.log |
  grep -A1 __tv_paywall_guard

/Applications/TradingView.app/Contents/MacOS/TradingView \
  --remote-debugging-port=9222 --remote-allow-origins='*' &
node tools/tvcheck.js   # requires Node 22+ for built-in WebSocket
```

Expected from `tvcheck.js`: `guard true`, `watch true`, `limitGuard true`, `toggle false`, `drawFlag "false"`, `limits {"charts":16,"drawings":100000}`, `modal false`, `res "3"` after asking for 2m, `modal2 false`. `./tv-free.sh --status` shows `Fuse: disabled` on the tested build.

**Windows:** see the [Windows verification section](WINDOWS.md#verify). Start the patched copy with `--remote-debugging-port=9222`, then run `tools/tvcheck.js` with the same exe as Node.

## Revert

Linux and macOS — automatic:

```bash
./tv-free.sh --revert              # newest app.asar backup + remove /etc/hosts sinkhole
./tv-free.sh --revert --no-ads     # restore app.asar only, keep hosts
./tv-free.sh --uninstall-agent     # macOS: stop auto re-patching (if installed)
```

Manual restore on Linux:

```bash
sudo install -o root -g root -m 644 \
  /opt/TradingView/resources/app.asar.bak.<timestamp> \
  /opt/TradingView/resources/app.asar
```

or `sudo apt reinstall tradingview`.

Manual restore on macOS:

```bash
cp /Applications/TradingView.app/Contents/Resources/app.asar.bak.<timestamp> \
   /Applications/TradingView.app/Contents/Resources/app.asar
```

or reinstall TradingView (`brew reinstall --cask tradingview`).

Windows — `.\tv-free.ps1 -Revert` (or delete `%LOCALAPPDATA%\TradingView-Patched` and the shortcut).

Remove the hosts block between `# >>> tradingview-free sinkhole` and `# <<< tradingview-free sinkhole`.

## Limitations

- Server-side entitlements are untouched. Non-standard intervals still fall back; this only removes the modal. The 2-indicator cap, alerts, history depth, watchlist limit, etc. still come from the server.
- Drawings and multi-chart caps are removed client-side. Whether a signed-in free account's saved layout is rejected by the backend when it contains >30 drawings or >1 chart was not tested.
- If the app layout or version changes, the script fails before installing (it checks for `preload/platform-preload.js` and `index.js`).
- The tested builds have ASAR integrity fuses disabled (`EnableEmbeddedAsarIntegrityValidation: Disabled`). If a future build enables them, the patched asar will not load — restore the backup. On macOS `tv-free.sh` checks this fuse before patching and refuses if it is enabled.
- Windows: the patched copy is a snapshot, not the Store app. It does not auto-update, and it has no MSIX package identity (native notifications from the watcher may not show). Re-run `tv-free.ps1` after Store updates.
- Linux: `app.asar` becomes a modified package file; `dpkg -V tradingview` will list it.
- macOS: `app.asar` is modified in place, so the bundle's code signature is no longer valid (`codesign --verify` fails — expected; the script does not re-sign, since that would break the Keychain identity used for saved login/credentials). The app still runs because the ASAR integrity fuse is disabled and the quarantine flag is cleared. App updates (Homebrew cask / built-in updater) replace `app.asar`; re-run the script or use `--install-agent`. If macOS ever refuses to launch the patched app after an OS update, restore the backup or reinstall TradingView.
- Not affiliated with TradingView. Use on your own installation and check the terms that apply to you.

## License

MIT — see [LICENSE](LICENSE).
