#!/usr/bin/env bash
# tv-free.sh — TradingView desktop free-tier de-nag (Linux deb + macOS app)
#
# Removes the stuff that fights the free tier:
#   1. the unclosable "Analyze markets in TradingView Desktop" paywall
#   2. the "custom intervals" upsell on 2m/7m/30s/tick timeframes
#   3. client-side free caps: 30 drawings/chart and 1 chart/layout
#   4. the Google ad toast (optional /etc/hosts sinkhole)
#   5. a passive watcher that notifies if the server ever offers a trial
#
# It does NOT unlock paid data or server-side entitlements. 2m still falls
# back; the 2-indicator cap is enforced by the server; entitlements stay
# whatever the server says.
#
# Usage:
#   ./tv-free.sh                         # patch app + hosts sinkhole
#   ./tv-free.sh --no-ads                # app patch only
#   ./tv-free.sh --app=/path/to/app.asar # custom app.asar (Linux)
#   ./tv-free.sh --app=/path/to/TradingView.app  # custom app bundle (macOS)
#   ./tv-free.sh --status                # show patch / backup / hosts / fuse state
#   ./tv-free.sh --revert                # restore latest app.asar backup + hosts
#   ./tv-free.sh --revert --no-ads       # restore app.asar only
#   ./tv-free.sh --install-agent         # macOS: auto re-patch after app updates
#   ./tv-free.sh --uninstall-agent       # macOS: remove the auto re-patch agent
#   SUDO=sudo-gui ./tv-free.sh           # use a GUI askpass helper
#
# Requires: bash, node, TradingView desktop installed. No network needed.
# Linux default: /opt/TradingView/resources/app.asar
# macOS default: /Applications/TradingView.app/Contents/Resources/app.asar
# Re-run after an app update (or use --install-agent on macOS).
set -euo pipefail

OS="$(uname -s)"
case "$OS" in
  Darwin) APP="/Applications/TradingView.app/Contents/Resources/app.asar" ;;
  *)      APP="/opt/TradingView/resources/app.asar" ;;
esac
DO_ADS=1
MODE=patch
AGENT_LABEL="com.tradingview.denag"
AGENT_PLIST="$HOME/Library/LaunchAgents/$AGENT_LABEL.plist"
AGENT_LOG="$HOME/Library/Logs/tv-free-agent.log"
for a in "$@"; do
  case "$a" in
    --no-ads) DO_ADS=0 ;;
    --app=*) APP="${a#*=}" ;;
    --status) MODE=status ;;
    --revert) MODE=revert ;;
    --install-agent) MODE=agent-install ;;
    --uninstall-agent) MODE=agent-uninstall ;;
    -y|--yes) : ;;
    -h|--help) awk 'NR>1 && /^set -euo pipefail/{exit} NR>1{print}' "$0"; exit 0 ;;
    *) echo "unknown argument: $a" >&2; exit 1 ;;
  esac
done

# On macOS, let --app point at either the .app bundle or app.asar itself.
if [ -d "$APP" ] && [ -f "$APP/Contents/Resources/app.asar" ]; then
  APP="$APP/Contents/Resources/app.asar"
fi
[ -f "$APP" ] || { echo "not found: $APP" >&2; exit 1; }
command -v node >/dev/null 2>&1 || { echo "node is required" >&2; exit 1; }

if [ "$(id -u)" -eq 0 ]; then
  SUDO=""
  HOSTS_SUDO=""
else
  SUDO="${SUDO-sudo}"
  HOSTS_SUDO="$SUDO"
  # The macOS app is usually owned by the user; only escalate the app patch
  # when app.asar or its directory is not writable.
  if [ -w "$APP" ] && [ -w "$(dirname "$APP")" ]; then SUDO=""; fi
fi
as_root() { if [ -n "$SUDO" ]; then "$SUDO" bash -c "$1"; else bash -c "$1"; fi; }
as_root_hosts() { if [ -n "$HOSTS_SUDO" ]; then "$HOSTS_SUDO" bash -c "$1"; else bash -c "$1"; fi; }

WORK="$(mktemp -d /tmp/tv-free.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

app_patched() {
  grep -aq "__tvLimitGuardInstalled" "$1" && grep -aq "__tvTrialNotify" "$1"
}

asar_version() {
  node - "$1" <<'NODE'
const fs = require('fs');
try {
  const fd = fs.openSync(process.argv[2], 'r');
  const h = Buffer.alloc(8);
  fs.readSync(fd, h, 0, 8, 0);
  const bs = h.readUInt32LE(4);
  const block = Buffer.alloc(bs);
  fs.readSync(fd, block, 0, bs, 8);
  const jl = block.readUInt32LE(4);
  const hdr = JSON.parse(block.subarray(8, 8 + jl).toString('utf8'));
  const n = hdr.files && hdr.files['package.json'];
  if (n && !n.unpacked && n.offset !== undefined) {
    const d = Buffer.alloc(n.size);
    fs.readSync(fd, d, 0, n.size, 8 + bs + Number(n.offset));
    const pkg = JSON.parse(d.toString('utf8'));
    if (pkg.version) console.log(pkg.version);
  }
  fs.closeSync(fd);
} catch (e) {}
NODE
}

macos_fuse_state() {
  node - "$1" <<'NODE'
const fs = require('fs');
const path = require('path');
const app = process.argv[2];
const contents = path.resolve(path.dirname(app), '..'); // .../Contents
const candidates = [
  path.join(contents, 'Frameworks', 'Electron Framework.framework', 'Versions', 'A', 'Electron Framework'),
  path.join(contents, 'Frameworks', 'Electron Framework.framework', 'Electron Framework'),
];
const bin = candidates.find(p => fs.existsSync(p));
if (!bin) { console.log('noframework'); process.exit(0); }
const sentinel = Buffer.from('dL7pKGdnNz796PbbjQWNKmHXBZaB9tsX');
const fd = fs.openSync(bin, 'r');
const size = fs.fstatSync(fd).size;
const CHUNK = 8 * 1024 * 1024;
let pos = 0, carry = Buffer.alloc(0), found = 0, enabled = 0;
while (pos < size) {
  const n = Math.min(CHUNK, size - pos);
  const b = Buffer.alloc(n);
  fs.readSync(fd, b, 0, n, pos);
  pos += n;
  const data = carry.length ? Buffer.concat([carry, b]) : b;
  let i = -1;
  while ((i = data.indexOf(sentinel, i + 1)) !== -1) {
    if (i + 34 > data.length) break;
    const ver = data[i + 32];
    const len = data[i + 33];
    if (ver < 1 || ver > 4 || len < 5 || len > 16) continue;
    if (i + 34 + len > data.length) break;
    const fuses = data.subarray(i + 34, i + 34 + len).toString('latin1');
    if (!/^[01r]+$/.test(fuses)) continue;
    found++;
    // Fuse order: RunAsNode, EnableCookieEncryption,
    // EnableNodeOptionsEnvironmentVariable, EnableNodeCliInspectArguments,
    // EnableEmbeddedAsarIntegrityValidation, OnlyLoadAppFromAsar, ...
    if (fuses[4] === '1') enabled++;
  }
  carry = data.subarray(Math.max(0, data.length - 64));
}
fs.closeSync(fd);
console.log(enabled > 0 ? 'enabled' : found > 0 ? 'disabled' : 'unknown');
NODE
}

if [ "$MODE" = "status" ]; then
  VERSION="$(asar_version "$APP" || true)"
  if app_patched "$APP"; then PATCHED=yes; else PATCHED=no; fi
  BAK="$(ls -1 "$APP".bak.* 2>/dev/null | sort | tail -1 || true)"
  if grep -qF "# >>> tradingview-free sinkhole" /etc/hosts; then HOSTS=present; else HOSTS=absent; fi
  echo "Platform: $OS"
  echo "App:      $APP"
  echo "Version:  ${VERSION:-unknown}"
  echo "Patched:  $PATCHED"
  echo "Backup:   ${BAK:-none}"
  echo "Hosts:    $HOSTS"
  if [ "$OS" = "Darwin" ]; then
    echo "Fuse:     $(macos_fuse_state "$APP") (EnableEmbeddedAsarIntegrityValidation)"
    if [ -f "$AGENT_PLIST" ]; then
      if launchctl print "gui/$(id -u)/$AGENT_LABEL" >/dev/null 2>&1; then
        echo "Agent:    installed and loaded"
      else
        echo "Agent:    installed (not loaded)"
      fi
    else
      echo "Agent:    not installed"
    fi
  fi
  exit 0
fi

if [ "$MODE" = "revert" ]; then
  BAK="$(ls -1 "$APP".bak.* 2>/dev/null | sort | tail -1 || true)"
  if [ -z "$BAK" ] || [ ! -f "$BAK" ]; then
    echo "no backup found next to $APP (looked for app.asar.bak.*)" >&2
    exit 1
  fi
  echo "[1/2] restoring $BAK"
  if [ -n "$SUDO" ]; then
    as_root "set -e; cp -p '$BAK' '$APP.tmp'; chmod 644 '$APP.tmp'; if [ \"\$(id -u)\" -eq 0 ]; then chown root:root '$APP.tmp'; fi; mv -f '$APP.tmp' '$APP'"
  else
    cp -p "$BAK" "$APP.tmp"
    chmod 644 "$APP.tmp"
    mv -f "$APP.tmp" "$APP"
  fi
  if [ "$DO_ADS" -eq 1 ]; then
    if grep -qF "# >>> tradingview-free sinkhole" /etc/hosts; then
      echo "[2/2] removing /etc/hosts ad sinkhole"
      awk '/^# >>> tradingview-free sinkhole$/{skip=1} /^# <<< tradingview-free sinkhole$/{skip=0; next} !skip{print}' /etc/hosts > "$WORK/hosts.clean"
      as_root_hosts "set -e; cp -p /etc/hosts /etc/hosts.bak.$(date +%Y%m%d-%H%M%S); cat '$WORK/hosts.clean' > /etc/hosts"
      if [ "$OS" = "Darwin" ]; then
        as_root_hosts "dscacheutil -flushcache >/dev/null 2>&1 || true; killall -HUP mDNSResponder >/dev/null 2>&1 || true"
      fi
    else
      echo "[2/2] no hosts sinkhole present"
    fi
  else
    echo "[2/2] kept /etc/hosts sinkhole (--no-ads)"
  fi
  echo "Reverted to $BAK. Restart TradingView to load the original bundle."
  exit 0
fi

if [ "$MODE" = "agent-install" ]; then
  if [ "$OS" != "Darwin" ]; then
    echo "--install-agent is only supported on macOS" >&2
    exit 1
  fi
  if [ ! -w "$APP" ] || [ ! -w "$(dirname "$APP")" ]; then
    echo "ERROR: $APP is not writable by $(id -un); the agent must run as the app owner." >&2
    exit 1
  fi
  SCRIPT_PATH="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
  xml_esc() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }
  mkdir -p "$(dirname "$AGENT_PLIST")" "$(dirname "$AGENT_LOG")"
  cat > "$AGENT_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$AGENT_LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>$(xml_esc "$SCRIPT_PATH")</string>
    <string>--no-ads</string>
    <string>--app=$(xml_esc "$APP")</string>
  </array>
  <key>StartInterval</key><integer>1800</integer>
  <key>RunAtLoad</key><true/>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key><string>$(xml_esc "$(dirname "$(command -v node)"):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin")</string>
  </dict>
  <key>StandardOutPath</key><string>$(xml_esc "$AGENT_LOG")</string>
  <key>StandardErrorPath</key><string>$(xml_esc "$AGENT_LOG")</string>
</dict>
</plist>
PLIST
  launchctl bootout "gui/$(id -u)/$AGENT_LABEL" 2>/dev/null || true
  if ! launchctl bootstrap "gui/$(id -u)" "$AGENT_PLIST" 2>/dev/null && ! launchctl load -w "$AGENT_PLIST" 2>/dev/null; then
    echo "ERROR: could not load LaunchAgent $AGENT_PLIST" >&2
    exit 1
  fi
  echo "Agent installed: $AGENT_PLIST"
  echo "It re-patches TradingView after app updates (checks every 30 minutes; log: $AGENT_LOG)."
  echo "Remove it with: $0 --uninstall-agent"
  exit 0
fi

if [ "$MODE" = "agent-uninstall" ]; then
  if [ "$OS" != "Darwin" ]; then
    echo "--uninstall-agent is only supported on macOS" >&2
    exit 1
  fi
  launchctl bootout "gui/$(id -u)/$AGENT_LABEL" 2>/dev/null || true
  [ -f "$AGENT_PLIST" ] && launchctl unload -w "$AGENT_PLIST" 2>/dev/null || true
  rm -f "$AGENT_PLIST"
  echo "Agent removed."
  exit 0
fi

if [ "$OS" = "Darwin" ]; then
  echo "[0/7] checking macOS ASAR integrity fuse"
  FUSE_STATE="$(macos_fuse_state "$APP")"
  case "$FUSE_STATE" in
    enabled)
      echo "ERROR: this macOS build enables EnableEmbeddedAsarIntegrityValidation." >&2
      echo "       A patched app.asar will not load; refusing to patch." >&2
      exit 1 ;;
    disabled)
      echo "    ASAR integrity fuse is disabled (safe to patch)" ;;
    *)
      echo "    fuse marker not found; continuing" ;;
  esac
fi

cat > "$WORK/paywall-guard-page.js" <<'TV_PAGE_EOF'
(function () {
  // guard-version: 5
  try { localStorage.setItem("forcefeaturetoggle.tvd_paid_only_access", "false"); } catch (e) {}
  // Client-side cap only: the 30-drawings-per-chart check is disabled by this toggle.
  try { localStorage.setItem("forcefeaturetoggle.drawings_per_chart_limit", "false"); } catch (e) {}

  /* ---------------- paywall wall interceptor ---------------- */
  var SUPPRESS = {
    customIntervals: 1,
    customSecondIntervals: 1,
    secondsIntervals: 1,
    tickIntervals: 1,
    desktopPaidOnlyAccess: 1
  };

  function installGuard() {
    if (window.__tvPaywallGuardInstalled) return true;
    var cg = self.webpackChunktradingview;
    if (!cg || typeof cg.push !== "function") return false;
    var req = null;
    try {
      cg.push([["__tv_paywall_guard_" + Math.random().toString(36).slice(2)], {}, function (r) { req = r; }]);
    } catch (e) { return false; }
    if (!req) return false;

    var mod = null;
    if (req.c) {
      for (var k in req.c) {
        try {
          var e = req.c[k] && req.c[k].exports;
          if (e && typeof e.wallInterceptor === "function" && typeof e.openWall === "function" && typeof e.registerWallKind === "function") {
            mod = e; break;
          }
        } catch (err) {}
      }
    }
    if (!mod && req.m) {
      for (var j in req.m) {
        try {
          var src = String(req.m[j]);
          if (src.indexOf("wallInterceptor") !== -1 && src.indexOf("registerWallKind") !== -1) {
            mod = req(j); break;
          }
        } catch (err) {}
      }
    }
    if (!mod) return false;

    try {
      var walls = mod.wallInterceptor("paywall");
      walls.hide("customIntervals");
      walls.hide("customSecondIntervals");
      walls.hide("secondsIntervals");
      walls.hide("tickIntervals");
      walls.hide("desktopPaidOnlyAccess");
      walls.intercept(function (feature) { return SUPPRESS[feature] === 1; });
      window.__tvPaywallGuardInstalled = true;
      try { localStorage.setItem("__tv_paywall_guard", String(Date.now())); } catch (e) {}
      return true;
    } catch (e) { return false; }
  }

  if (!window.__tvPaywallGuardInstalled) {
    if (!installGuard()) {
      var guardTries = 0;
      var guardTimer = setInterval(function () {
        guardTries++;
        if (installGuard() || guardTries > 600) clearInterval(guardTimer);
      }, 200);
    }
  }

  /* ---------------- client-side plan caps ---------------- */
  // MULTIPLE_CHARTS (1 chart) and DRAWINGS_ON_CHART (30 drawings) are read
  // from the web app's static per-plan config and checked locally. Raise them
  // on the in-memory config objects. The server still enforces anything that
  // needs server data (e.g. the 2-indicator cap -> study_limit_exceeded).
  function raisePlanLimits() {
    if (window.__tvLimitGuardInstalled) return true;
    var cg = self.webpackChunktradingview;
    if (!cg || typeof cg.push !== "function") return false;
    var req = null;
    try {
      cg.push([["__tv_limit_guard_" + Math.random().toString(36).slice(2)], {}, function (r) { req = r; }]);
    } catch (e) { return false; }
    if (!req) return false;

    var cfgMod = null;
    if (req.c) {
      for (var k in req.c) {
        try {
          var e = req.c[k] && req.c[k].exports;
          if (e && typeof e.getConfig === "function" && typeof e.getProductFeaturesConfig === "function" && typeof e.getProductId === "function") {
            cfgMod = e; break;
          }
        } catch (err) {}
      }
    }
    if (!cfgMod && req.m) {
      for (var j in req.m) {
        try {
          var src = String(req.m[j]);
          if (src.indexOf("getProductFeaturesConfig") !== -1 && src.indexOf("getProductId") !== -1 && src.indexOf("canUpgradePlan") !== -1) {
            cfgMod = req(j); break;
          }
        } catch (err) {}
      }
    }
    if (!cfgMod) return false;

    var ids = [];
    try { ids.push(cfgMod.getProductId()); } catch (e) {}
    ids.push("free");
    var foundPlan = false;
    for (var n = 0; n < ids.length; n++) {
      var id = ids[n];
      if (!id || ids.indexOf(id) !== n) continue;
      try {
        var plan = cfgMod.getProductFeaturesConfig(id);
        if (!plan) continue;
        foundPlan = true;
        if (plan.MULTIPLE_CHARTS && plan.MULTIPLE_CHARTS.limit < 16) plan.MULTIPLE_CHARTS.limit = 16;
        if (plan.DRAWINGS_ON_CHART && plan.DRAWINGS_ON_CHART.limit < 100000) plan.DRAWINGS_ON_CHART.limit = 100000;
      } catch (e) {}
    }
    if (!foundPlan) return false;
    window.__tvLimitGuardInstalled = true;
    try { localStorage.setItem("__tv_limit_guard", String(Date.now())); } catch (e) {}
    return true;
  }

  if (!window.__tvLimitGuardInstalled) {
    if (!raisePlanLimits()) {
      var limitTries = 0;
      var limitTimer = setInterval(function () {
        limitTries++;
        if (raisePlanLimits() || limitTries > 600) clearInterval(limitTimer);
      }, 200);
    }
  }

  /* ---------------- trial offer watcher ---------------- */
  if (window.__tvTrialWatchInstalled) return;
  window.__tvTrialWatchInstalled = true;

  var LAST_KEY = "__tv_trial_watch_last";
  var REFRESH_MS = 5 * 60 * 1000;
  var lastFetch = 0;

  function wlog(msg) {
    try { if (window.TVD && typeof window.TVD.log === "function") window.TVD.log("[trial-watch] " + msg); } catch (e) {}
    try { console.log("[trial-watch] " + msg); } catch (e) {}
  }

  function offerNow() {
    try {
      var u = window.user;
      return (u && u.available_offers && u.available_offers.trial) || null;
    } catch (e) { return null; }
  }

  function notify(offer) {
    var sig;
    try { sig = JSON.stringify(offer); } catch (e) { sig = String(offer); }
    var last = null;
    try { last = localStorage.getItem(LAST_KEY); } catch (e) {}
    if (last === sig) return false;
    try { localStorage.setItem(LAST_KEY, sig); } catch (e) {}
    wlog("trial offer detected: " + sig.slice(0, 300));
    // Native notification via the app's own IPC. The main-process handler
    // (patched into index.js) keys off __tvTrialNotify and shows an Electron
    // Notification. HTML5 Notification is denied in this app, so it is only a
    // fallback for builds where permission is granted.
    try {
      if (window.TVD && typeof window.TVD.setNotification === "function") {
        window.TVD.setNotification({
          id: "trial-offer-" + Date.now(),
          desktopNotificationTitle: "TradingView: trial offer available",
          description: "The free trial is now offered on this account. Pricing -> Try free.",
          __tvTrialNotify: true
        });
      }
    } catch (e) {}
    try {
      if (typeof Notification === "function" && Notification.permission === "granted") {
        new Notification("TradingView: trial offer available", { body: "The free trial is now offered on this account. Pricing -> Try free." });
      }
    } catch (e) {}
    return true;
  }

  function check() {
    var o = offerNow();
    if (o) notify(o);
    return !!o;
  }

  function refresh() {
    lastFetch = Date.now();
    return fetch("/api/v1/offers/", { method: "GET", credentials: "include", cache: "no-store" })
      .then(function (r) { return r.ok ? r.json() : null; })
      .then(function (j) {
        if (!j || typeof j !== "object") return;
        var offers = {};
        Object.keys(j).forEach(function (k) { if (j[k]) offers[k] = j[k]; });
        try { window.user.available_offers = offers; } catch (e) {}
        check();
      })
      .catch(function () {});
  }

  window.__tvTrialWatch = { check: check, refresh: refresh, offer: offerNow, lastFetch: function () { return lastFetch; } };

  check();
  setTimeout(refresh, 5000);
  setInterval(function () {
    if (document.visibilityState === "visible") refresh();
  }, REFRESH_MS);
  window.addEventListener("focus", function () {
    if (Date.now() - lastFetch > 60000) refresh();
  });
})();
TV_PAGE_EOF

cat > "$WORK/asar-mini.js" <<'TV_ASAR_EOF'
#!/usr/bin/env node
// Minimal ASAR extract/pack (no dependencies). Usage:
//   node asar-mini.js extract <archive> <dir>
//   node asar-mini.js pack <dir> <archive>
'use strict';
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

function readHeader(archive) {
  const fd = fs.openSync(archive, 'r');
  const h = Buffer.alloc(8);
  fs.readSync(fd, h, 0, 8, 0);
  const blockSize = h.readUInt32LE(4);
  const block = Buffer.alloc(blockSize);
  fs.readSync(fd, block, 0, blockSize, 8);
  const jsonLen = block.readUInt32LE(4);
  const json = block.slice(8, 8 + jsonLen).toString('utf8');
  return { header: JSON.parse(json), dataStart: 8 + blockSize, fd };
}

function extract(archive, outDir) {
  const { header, dataStart, fd } = readHeader(archive);
  const unpackedRoot = archive + '.unpacked';
  const walk = (node, rel) => {
    if (node.files) {
      fs.mkdirSync(path.join(outDir, rel), { recursive: true });
      for (const name of Object.keys(node.files)) walk(node.files[name], path.join(rel, name));
      return;
    }
    if (node.link) {
      fs.mkdirSync(path.dirname(path.join(outDir, rel)), { recursive: true });
      try { fs.symlinkSync(node.link, path.join(outDir, rel)); } catch (e) {}
      return;
    }
    fs.mkdirSync(path.dirname(path.join(outDir, rel)), { recursive: true });
    let data;
    if (node.unpacked) {
      data = fs.readFileSync(path.join(unpackedRoot, rel));
    } else {
      data = Buffer.alloc(node.size);
      fs.readSync(fd, data, 0, node.size, dataStart + Number(node.offset));
    }
    fs.writeFileSync(path.join(outDir, rel), data, { mode: node.executable ? 0o755 : 0o644 });
  };
  walk(header, '');
  fs.closeSync(fd);
}

function pack(dir, archive) {
  const unpackedRoot = archive + '.unpacked';
  fs.rmSync(unpackedRoot, { recursive: true, force: true });
  const dataFiles = [];
  const tree = { files: {} };

  const walk = (abs, rel, parent) => {
    const st = fs.lstatSync(abs);
    const name = path.basename(abs);
    if (st.isDirectory()) {
      const node = { files: {} };
      parent.files[name] = node;
      for (const child of fs.readdirSync(abs).sort()) walk(path.join(abs, child), path.join(rel, child), node);
      return;
    }
    if (st.isSymbolicLink()) {
      parent.files[name] = { link: fs.readlinkSync(abs) };
      return;
    }
    const size = st.size;
    const data = fs.readFileSync(abs);
    const hash = crypto.createHash('sha256').update(data).digest('hex');
    const blocks = [];
    for (let i = 0; i < data.length; i += 4194304) {
      blocks.push(crypto.createHash('sha256').update(data.subarray(i, i + 4194304)).digest('hex'));
    }
    const integ = { algorithm: 'SHA256', hash, blockSize: 4194304, blocks };
    if (name.endsWith('.node')) {
      const dest = path.join(unpackedRoot, rel);
      fs.mkdirSync(path.dirname(dest), { recursive: true });
      fs.copyFileSync(abs, dest);
      parent.files[name] = { size, unpacked: true, integrity: integ };
      return;
    }
    parent.files[name] = { size, offset: '0', integrity: integ };
    dataFiles.push({ abs, node: parent.files[name] });
  };

  for (const name of fs.readdirSync(dir).sort()) walk(path.join(dir, name), name, tree);

  let offset = 0;
  for (const f of dataFiles) {
    f.node.offset = String(offset);
    offset += f.node.size;
  }

  const json = Buffer.from(JSON.stringify(tree), 'utf8');
  const inner = 4 + json.length;
  const paddedLen = (inner + 3) & ~3;
  const blockSize = 4 + paddedLen;
  const head = Buffer.alloc(8 + blockSize);
  head.writeUInt32LE(4, 0);
  head.writeUInt32LE(blockSize, 4);
  head.writeUInt32LE(paddedLen, 8);
  head.writeUInt32LE(json.length, 12);
  json.copy(head, 16);

  const fd = fs.openSync(archive, 'w');
  fs.writeSync(fd, head, 0, head.length);
  for (const f of dataFiles) {
    const data = fs.readFileSync(f.abs);
    fs.writeSync(fd, data, 0, data.length);
  }
  fs.closeSync(fd);
}

const [cmd, a, b] = process.argv.slice(2);
if (cmd === 'extract' && a && b) extract(a, b);
else if (cmd === 'pack' && a && b) pack(a, b);
else {
  console.error('usage: asar-mini.js extract <archive> <dir> | pack <dir> <archive>');
  process.exit(2);
}
TV_ASAR_EOF

ALREADY=0
if app_patched "$APP"; then ALREADY=1; fi

if [ "$ALREADY" -eq 0 ]; then
echo "[1/7] extracting $APP"
node "$WORK/asar-mini.js" extract "$APP" "$WORK/app"

PRE="$WORK/app/preload/platform-preload.js"
MAIN="$WORK/app/index.js"
[ -f "$PRE" ] || { echo "unexpected app layout: missing $PRE" >&2; exit 1; }
[ -f "$MAIN" ] || { echo "unexpected app layout: missing $MAIN" >&2; exit 1; }

# Native modules live in app.asar.unpacked. When extracting a backup archive,
# the extractor cannot find them; copy from the real sidecar.
UNPACKED="${APP}.unpacked"
[ -d "$UNPACKED" ] || UNPACKED="$(dirname "$APP")/app.asar.unpacked"
NODE_LIST=""
if [ -d "$UNPACKED" ]; then
  NODE_LIST="$(cd "$UNPACKED" && find . -type f -name '*.node' | sed 's|^\./||' | sort)"
fi
if [ -z "$NODE_LIST" ]; then
  NODE_LIST="$(printf '%s\n' native/tvdbridge.node keytar.node build/Release/classic_level.node build/notificationstate.node)"
fi
while IFS= read -r f; do
  [ -n "$f" ] || continue
  sz=0
  if [ -f "$WORK/app/$f" ]; then sz=$(wc -c < "$WORK/app/$f" | tr -d ' '); fi
  if [ "$sz" -lt 1000 ]; then
    [ -f "$UNPACKED/$f" ] || { echo "ERROR: native module $f is missing from $UNPACKED" >&2; exit 1; }
    echo "    restoring $f from $UNPACKED"
    mkdir -p "$WORK/app/$(dirname "$f")"
    cp -f "$UNPACKED/$f" "$WORK/app/$f"
  fi
done <<< "$NODE_LIST"

echo "[2/7] appending page guard/watcher to preload"
node - "$WORK/paywall-guard-page.js" "$PRE" <<'NODE'
const fs = require('fs');
const [guardPath, preloadPath] = process.argv.slice(2);
const src = fs.readFileSync(preloadPath, 'utf8');
if (!src.includes('__tvLimitGuardInstalled')) {
  const boot = fs.readFileSync(guardPath, 'utf8');
  const start = ';(()=>{try{const {webFrame:__wf}=require("electron");__wf.executeJavaScript(';
  const end = ',true).catch(()=>{});}catch(e){}})();';
  // Replace an older injected bootstrap (guard-version 4 and before) instead of stacking.
  const kept = src.split('\n').filter(l => !(l.startsWith(start) && l.endsWith(end)));
  const snippet = '\n' + start + JSON.stringify(boot) + end + '\n';
  fs.writeFileSync(preloadPath, kept.join('\n') + snippet);
  console.log('    preload patched');
}
NODE

echo "[3/7] adding native notification handler to main bundle"
node - "$MAIN" <<'NODE'
const fs = require('fs');
const p = process.argv[2];
const src = fs.readFileSync(p, 'utf8');
if (!src.includes('__tvTrialNotify')) {
  const code = '\n;(()=>{try{const {ipcMain:__ipc,Notification:__N}=require("electron");__ipc.on("tvd:set-notification",(_e,n)=>{try{if(n&&n.__tvTrialNotify){const x=new __N({title:String(n.desktopNotificationTitle||"TradingView"),body:String(n.description||"")});x.show();}}catch(err){}});}catch(e){}})();\n';
  fs.appendFileSync(p, code);
  console.log('    main patched');
}
NODE

echo "[4/7] packing asar"
node "$WORK/asar-mini.js" pack "$WORK/app" "$WORK/app.asar"

echo "[5/7] verifying native modules are unpacked"
while IFS= read -r f; do
  [ -n "$f" ] || continue
  n="$(basename "$f")"
  grep -aq "\"$n\":{[^}]*\"unpacked\":true" "$WORK/app.asar" || {
    echo "ERROR: $n is not marked unpacked; aborting" >&2
    exit 1
  }
done <<< "$NODE_LIST"

echo "[6/7] installing app.asar"
BAK="$APP.bak.$(date +%Y%m%d-%H%M%S)"
if [ -n "$SUDO" ]; then
  as_root "set -e; cp -p '$APP' '$BAK'; cp '$WORK/app.asar' '$APP.tmp'; chmod 644 '$APP.tmp'; if [ \"\$(id -u)\" -eq 0 ]; then chown root:root '$APP.tmp'; fi; mv -f '$APP.tmp' '$APP'"
else
  cp -p "$APP" "$BAK"
  cp "$WORK/app.asar" "$APP.tmp"
  chmod 644 "$APP.tmp"
  mv -f "$APP.tmp" "$APP"
fi
echo "    backup: $BAK"
if [ "$OS" = "Darwin" ]; then
  # Modifying app.asar breaks the sealed code signature (expected; the ASAR
  # integrity fuse is disabled on these builds). Drop any quarantine flag so
  # Gatekeeper does not re-assess the now-modified bundle on the next launch.
  APP_BUNDLE="$(cd "$(dirname "$APP")/../.." && pwd)"
  if [ -n "$SUDO" ]; then
    as_root "xattr -dr com.apple.quarantine '$APP_BUNDLE' 2>/dev/null || true"
  else
    xattr -dr com.apple.quarantine "$APP_BUNDLE" 2>/dev/null || true
  fi
  echo "    macOS: bundle signature is modified (expected); quarantine flag cleared"
fi
else
  echo "[1-6/7] app.asar is already patched; skipping app patch"
fi

if [ "$DO_ADS" -eq 1 ]; then
  echo "[7/7] /etc/hosts ad sinkhole"
  if grep -qF "# >>> tradingview-free sinkhole" /etc/hosts; then
    echo "    already present"
  else
    cat > "$WORK/hosts.add" <<'HOSTS'
# >>> tradingview-free sinkhole
0.0.0.0 securepubads.g.doubleclick.net
0.0.0.0 pagead2.googlesyndication.com
0.0.0.0 tpc.googlesyndication.com
0.0.0.0 googleads.g.doubleclick.net
0.0.0.0 adclick.g.doubleclick.net
0.0.0.0 ad.doubleclick.net
0.0.0.0 www.googletagservices.com
0.0.0.0 partner.googleadservices.com
::1 securepubads.g.doubleclick.net
::1 pagead2.googlesyndication.com
::1 tpc.googlesyndication.com
::1 googleads.g.doubleclick.net
::1 adclick.g.doubleclick.net
::1 ad.doubleclick.net
::1 www.googletagservices.com
::1 partner.googleadservices.com
# <<< tradingview-free sinkhole
HOSTS
    as_root_hosts "set -e; cp -p /etc/hosts /etc/hosts.bak.$(date +%Y%m%d-%H%M%S); cat '$WORK/hosts.add' >> /etc/hosts"
    echo "    hosts updated"
    if [ "$OS" = "Darwin" ]; then
      as_root_hosts "dscacheutil -flushcache >/dev/null 2>&1 || true; killall -HUP mDNSResponder >/dev/null 2>&1 || true"
    fi
  fi
else
  echo "[7/7] skipped hosts sinkhole (--no-ads)"
fi

echo
echo "Done. Restart TradingView for the new preload/main bundle to load."
[ "$ALREADY" -eq 0 ] && echo "Undo asar: restore $BAK over $APP (Linux: or apt reinstall tradingview; macOS: or reinstall TradingView)."
exit 0
