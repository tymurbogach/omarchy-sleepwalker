#!/usr/bin/env bash
# Undoes what install.sh did (CLI + inhibitor wrapper + shim + legacy), and clears toggles.
#   ./uninstall.sh                 keep the installed plugin directory
#   ./uninstall.sh --remove-plugin remove it after external cleanup
set -uo pipefail
export LC_ALL=C  # stable grep/sort classes regardless of user locale

REMOVE_PLUGIN=false
case "${1:-}" in
  "") ;;
  --remove-plugin) REMOVE_PLUGIN=true ;;
  -h|--help|help)
    echo "Usage: $(basename "$0") [--remove-plugin]"
    exit 0
    ;;
  *)
    echo "usage: $(basename "$0") [--remove-plugin]" >&2
    exit 2
    ;;
esac

ID="io.github.tymurbogach.sleepwalker"
OLD_ID="io.github.tymurbogach.lid"
CLI="omarchy-sleepwalker"
OLD_CLI="omarchy-lid"
LEGACY_UNITS=("omarchy-sleepwalker-inhibit.service")
PLUGINS_DIR="$HOME/.config/omarchy/plugins"
BIN_DIR="$HOME/.local/bin"
SYSTEMD_USER_DIR="$HOME/.config/systemd/user"
SHIM="$BIN_DIR/omarchy-system-lid-close"

# Only remove files we can prove are ours: exact known names (callers) plus
# our own header line within the first lines (shebang occupies line 1).
# A foreign file at the same path without our header is left alone.
ours() {
  local f="$1"
  [[ -f $f ]] || return 1
  head -n 5 "$f" 2>/dev/null | grep -qE "^(# omarchy-sleepwalker|# omarchy-system-lid-close|# Undoes what install\.sh did|# omarchy-lid)"
}

# Backups are safety, not residue: keep the newest 3, prune the rest.
# mapfile (line-split) so paths with spaces survive; plain $(...) would not.
prune_backups() {
  local base="$1" f
  local -a bak=()
  mapfile -t bak < <(ls -t "$base".bak.* 2>/dev/null || true) || true
  for f in "${bak[@]:3}"; do rm -f "$f"; done
}

# Move jq output into place only on real content change; never clobber the
# original on tool failure. Same-dir tmp (see callers) keeps rename atomic.
commit_tmp() {
  local tmp="$1" dest="$2" st
  cmp -s "$tmp" "$dest" 2>/dev/null; st=$?
  if [[ $st -eq 0 ]]; then rm -f "$tmp"
  elif [[ $st -eq 1 ]]; then mv "$tmp" "$dest"
  else echo "warning: cannot verify $dest — leaving it untouched" >&2; rm -f "$tmp"
  fi
}

echo "· stopping legacy inhibitor units (<0.2.0)"
for u in "${LEGACY_UNITS[@]}"; do
  if [[ -f $SYSTEMD_USER_DIR/$u ]]; then
    systemctl --user disable --now "$u" >/dev/null 2>&1 || systemctl --user stop "$u" >/dev/null 2>&1 || true
    rm -f "$SYSTEMD_USER_DIR/$u"
  fi
done
systemctl --user daemon-reload >/dev/null 2>&1 || true

echo "· removing CLI, inhibitor wrapper and lid-close shim (only if ours)"
for f in "$BIN_DIR/$CLI" "$BIN_DIR/${CLI}-uninstall" "$BIN_DIR/omarchy-sleepwalker-inhibit" "$BIN_DIR/$OLD_CLI" "$BIN_DIR/${OLD_CLI}-uninstall"; do
  if [[ -f $f || -L $f ]]; then
    if ours "$f" || [[ -L $f && $(basename "$(readlink "$f")") == "$CLI" ]]; then rm -f "$f"; else echo "  leaving foreign $f alone" >&2; fi
  fi
done
if [[ -f $SHIM ]]; then
  if ours "$SHIM"; then rm -f "$SHIM"; else echo "  leaving foreign $SHIM alone" >&2; fi
fi

echo "· removing lid binding override (stock binding takes over again)"
BINDINGS="$HOME/.config/hypr/bindings.lua"
if [[ -f $BINDINGS ]] && grep -q "^-- BEGIN omarchy-sleepwalker" "$BINDINGS"; then
  # Same guard as install: BEGIN without END means an aborted edit — refuse
  # rather than range-deleting to EOF.
  if ! grep -q "^-- END omarchy-sleepwalker$" "$BINDINGS"; then
    echo "warning: stale BEGIN without END in $BINDINGS — leaving it untouched (fix by hand)" >&2
  else
    cp -f "$BINDINGS" "$BINDINGS.bak.$(date +%s).$$"
    prune_backups "$BINDINGS"
    sed -i "/^-- BEGIN omarchy-sleepwalker/,/^-- END omarchy-sleepwalker$/d" "$BINDINGS"
    sed -i -e :a -e '/./!{$d;N;ba' -e '}' "$BINDINGS"
    echo "  lid binding override removed"
  fi
fi

echo "· removing legacy post-update hook"
rm -f "$HOME/.config/omarchy/hooks/post-update.d/sleepwalker"

# The rain plugins read this choice too: keep it while either one is installed.
echo "· clearing the screensaver choice if no rain plugin uses it"
if [[ ! -d $HOME/.config/omarchy/plugins/io.github.tymurbogach.omarchy-rain &&
      ! -d $HOME/.config/omarchy/plugins/io.github.tymurbogach.enter-the-matrix ]]; then
  rm -f "$HOME/.local/state/omarchy/screensaver-rain"
fi

echo "· clearing toggles (off = gone)"
rm -f "$HOME/.local/state/omarchy/toggles/sleepwalker" "$HOME/.local/state/omarchy/toggles/lid-ignore"
rm -f "$HOME/.local/state/omarchy/toggles/lid-lock" "$HOME/.local/state/omarchy/toggles/lock-off"
rm -rf "$HOME/.local/state/omarchy/sleepwalker" 2>/dev/null || true

echo "· restoring stock suspend lock (safe default)"
systemctl --user start omarchy-sleep-lock.service >/dev/null 2>&1 || true

# Reap only the inhibitor whose PID and private token the plugin recorded.
REAPER="$(dirname "$0")/bin/omarchy-sleepwalker-inhibit"
if [[ -x $REAPER ]]; then
  "$REAPER" --reap
  echo "· reaped owned orphaned inhibitor, if present"
fi

# Legacy (<0.2.0) derived indicators clones: remove ours, spare others'.
for d in "$PLUGINS_DIR"/*.indicators; do
  [[ -d $d ]] || continue
  [[ "$(jq -r '.omarchy.clonedFrom // empty' "$d/manifest.json" 2>/dev/null)" == "omarchy.indicators" ]] || continue
  if [[ "$(jq -r '.omarchy.derivedBy // empty' "$d/manifest.json" 2>/dev/null)" == "$CLI" ]]; then
    echo "· removing legacy derived clone $(basename "$d")"
    rm -rf "$d"
    omarchy plugin enable omarchy.indicators >/dev/null 2>&1 || true
  fi
done

# Layout change detection (same as install.sh): restart only if the strip
# actually changed; re-runs leave the running shell untouched like stock.
MD5_OK=false
command -v md5sum >/dev/null 2>&1 && MD5_OK=true
layout_sum_before=""
[[ -f "$HOME/.config/omarchy/shell.json" ]] && $MD5_OK && layout_sum_before=$(md5sum "$HOME/.config/omarchy/shell.json" | cut -d' ' -f1)

# Legacy (<0.2.0) separate-widget slots under either id. Same keep rules as
# install: entries with `items` and bare strings are never stale slots.
if command -v jq >/dev/null 2>&1 && [[ -f "$HOME/.config/omarchy/shell.json" ]]; then
  for section in left center right; do
    tmp=$(mktemp "$HOME/.config/omarchy/.shell.json.tmp.XXXXXX")
    jq --arg id "$ID" --arg old "$OLD_ID" --arg sec "$section" '
      if (.bar.layout[$sec] | type) == "array" then
        .bar.layout[$sec] |= (map(
          (if type == "string" then .
            elif type == "object" then (.id // "")
            else "" end) as $eid
          | select($eid != $old and ($eid != $id or type == "string" or (type == "object" and has("items"))))
        ) // .)
      else . end' \
      "$HOME/.config/omarchy/shell.json" > "$tmp" 2>/dev/null \
      && commit_tmp "$tmp" "$HOME/.config/omarchy/shell.json" || rm -f "$tmp"
  done
fi

# Removing the plugin restores the built-in strip with a copy of OUR entry —
# including "Laptop" in items, which the built-in cannot load. Take it out of
# both ids so this works whether it runs before or after `plugin remove`.
# A present-but-broken `items` (wrong type) loses the key and falls back to
# defaults — same repair direction as install, mirrored for removal.
if command -v jq >/dev/null 2>&1 && [[ -f "$HOME/.config/omarchy/shell.json" ]]; then
  tmp=$(mktemp "$HOME/.config/omarchy/.shell.json.tmp.XXXXXX")
  jq --arg id "$ID" '
    if (.bar.layout | type) == "object" then
      .bar.layout |= with_entries(
        .value |= ((if type == "array" then
          map(
            if type == "object" and ((.id // "") == "omarchy.indicators" or (.id // "") == $id)
            then if (.items | type) == "array"
                 then .items |= map(select(. != "Laptop"))
                 elif has("items") then del(.items)
                 else . end
            else . end
          )
        else . end) // .)
      )
    else . end' \
    "$HOME/.config/omarchy/shell.json" > "$tmp" 2>/dev/null \
    && commit_tmp "$tmp" "$HOME/.config/omarchy/shell.json" || rm -f "$tmp"
fi

# No rescanPlugins here: stock `plugin remove` already rescanned, and the
# conditional restart below supersedes a second storm.

# Same as install: restart once when the layout changed, so a first load
# always rebuilds; items edits alone already propagate through hot-reload.
layout_changed=false
if [[ -f "$HOME/.config/omarchy/shell.json" ]]; then
  if [[ -n $layout_sum_before ]]; then
    $MD5_OK && [[ $(md5sum "$HOME/.config/omarchy/shell.json" | cut -d' ' -f1) != "$layout_sum_before" ]] && layout_changed=true
  else
    layout_changed=true
  fi
fi
if $layout_changed; then
  echo "· layout changed — restarting shell once to rebuild the strip"
  omarchy-restart-shell >/dev/null 2>&1 || true
else
  echo "· layout unchanged — shell untouched"
fi

if $REMOVE_PLUGIN; then
  if [[ -e $PLUGINS_DIR/$ID || -L $PLUGINS_DIR/$ID ]]; then
    echo "· removing plugin through Omarchy"
    omarchy plugin remove "$ID" --yes
  else
    echo "· plugin directory already absent"
  fi
  echo "  Removed (plugin, CLI, inhibitor, shim, toggles, legacy)."
else
  cat <<EOF
  Removed (CLI, inhibitor, shim, toggles, legacy).
  Lid close is back to stock: suspend.

  To also remove the bar indicator now:
    omarchy plugin remove $ID
EOF
fi
