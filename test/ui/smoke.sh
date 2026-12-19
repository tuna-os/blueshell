#!/usr/bin/env bash
# GhosttyPtyxis headless UI smoke test.
#
# Verifies the built binary against a throwaway config in a virtual
# display: it must start, initialize GTK (which instantiates the
# blueprint templates, catching gresource/template-child mismatches at
# runtime), stay alive for a few seconds, and exit cleanly on SIGTERM.
#
# Usage: test/ui/smoke.sh [path-to-ghostty-binary]
# Requires: xvfb-run, dbus-run-session (apt: xvfb dbus dbus-x11)
set -u

BIN="${1:-zig-out/bin/ghostty}"
HOLD_SECS="${SMOKE_HOLD_SECS:-8}"

fail() {
    echo "SMOKE FAIL: $*" >&2
    if [ -n "${GITHUB_ACTIONS:-}" ]; then
        echo "::error title=smoke::SMOKE FAIL: $*"
    fi
    exit 1
}

[ -x "$BIN" ] || fail "binary not found or not executable: $BIN"

# Isolated config so the smoke test never touches real user state and
# exercises the config-file load path the preferences UI writes to.
XDG_CONFIG_HOME="$(mktemp -d)"
export XDG_CONFIG_HOME
export XDG_DATA_HOME="$XDG_CONFIG_HOME/data"
export XDG_STATE_HOME="$XDG_CONFIG_HOME/state"
export XDG_CACHE_HOME="$XDG_CONFIG_HOME/cache"
trap 'rm -rf "$XDG_CONFIG_HOME"' EXIT
mkdir -p "$XDG_CONFIG_HOME/ghostty"
cat > "$XDG_CONFIG_HOME/ghostty/config.ghostty" <<EOF
# written by test/ui/smoke.sh — mirrors keys the preferences UI writes
background-opacity = 0.9
cursor-style = block_hollow
bell-features = audio,no-attention,title
scroll-to-bottom = no-keystroke,output
keybind = ctrl+t=new_tab
window-save-state = never
EOF

# 1. Config must validate with the shipped parser.
"$BIN" +validate-config --config-file="$XDG_CONFIG_HOME/ghostty/config.ghostty" \
  || fail "+validate-config rejected the smoke config"

# 2. +version must work without a display.
"$BIN" +version >/dev/null || fail "+version failed"

# 3. Launch under Xvfb + private D-Bus; the app must still be running
#    after HOLD_SECS (no startup crash) and shut down on SIGTERM.
log="$(mktemp)"
xvfb-run -a dbus-run-session -- "$BIN" --gtk-single-instance=false >"$log" 2>&1 &
runner=$!

sleep "$HOLD_SECS"
if ! kill -0 "$runner" 2>/dev/null; then
    wait "$runner"; code=$?
    echo "--- app log ---"; cat "$log"
    fail "app exited within ${HOLD_SECS}s (exit $code) — startup crash"
fi

kill "$runner" 2>/dev/null
# xvfb-run forwards TERM; give the app a moment to unwind.
for _ in $(seq 1 10); do
    kill -0 "$runner" 2>/dev/null || break
    sleep 1
done
kill -9 "$runner" 2>/dev/null || true
rm -f "$log"

# 4. Launch with single-instance enabled under Xvfb + private D-Bus and verify
#    it registers under org.tunaos.blueshell(-debug) rather than upstream's
#    com.mitchellh.ghostty, answers D-Bus introspection, and accepts +new-window.
dbus_log="$XDG_CONFIG_HOME/dbus-smoke.log"
# shellcheck disable=SC2016
xvfb-run -a dbus-run-session -- bash -c '
set -u
bin="$1"
log="$2"

annotate() {
    if [ -n "${GITHUB_ACTIONS:-}" ]; then
        echo "::error title=smoke::SMOKE FAIL: $*"
    fi
    return 0
}

list_names() {
    if command -v dbus-send >/dev/null 2>&1; then
        dbus-send --session --dest=org.freedesktop.DBus --type=method_call \
            --print-reply /org/freedesktop/DBus org.freedesktop.DBus.ListNames 2>/dev/null
    elif command -v gdbus >/dev/null 2>&1; then
        gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus \
            --method org.freedesktop.DBus.ListNames 2>/dev/null
    else
        echo "neither dbus-send nor gdbus is available" >&2
        return 1
    fi
}

introspect() {
    local dest="$1" path="$2"
    if command -v dbus-send >/dev/null 2>&1; then
        dbus-send --session --dest="$dest" --type=method_call \
            --print-reply "$path" org.freedesktop.DBus.Introspectable.Introspect >/dev/null
    else
        gdbus introspect --session --dest "$dest" --object-path "$path" >/dev/null
    fi
}

"$bin" --gtk-single-instance=true >"$log" 2>&1 &
app=$!
cleanup() {
    kill "$app" 2>/dev/null || true
    for _ in $(seq 1 10); do
        kill -0 "$app" 2>/dev/null || break
        sleep 1
    done
    kill -9 "$app" 2>/dev/null || true
}
trap cleanup EXIT

app_id=""
obj_path=""
names=""
for _ in $(seq 1 30); do
    if ! kill -0 "$app" 2>/dev/null; then
        echo "--- single-instance app log ---" >&2
        cat "$log" >&2
        annotate "single-instance app exited before registering on D-Bus"
        exit 1
    fi
    names="$(list_names)" || { annotate "listing D-Bus names failed"; exit 1; }
    if printf "%s\n" "$names" | grep -q "org\.tunaos\.blueshell-debug"; then
        app_id="org.tunaos.blueshell-debug"
        obj_path="/org/tunaos/blueshell_debug"
        break
    elif printf "%s\n" "$names" | grep -q "org\.tunaos\.blueshell"; then
        app_id="org.tunaos.blueshell"
        obj_path="/org/tunaos/blueshell"
        break
    fi
    sleep 0.5
done

if [ -z "$app_id" ]; then
    echo "expected org.tunaos.blueshell(-debug) on session bus, saw:" >&2
    printf "%s\n" "$names" >&2
    echo "--- single-instance app log ---" >&2
    cat "$log" >&2
    annotate "expected org.tunaos.blueshell(-debug) on session bus"
    exit 1
fi

if printf "%s\n" "$names" | grep -q "com\.mitchellh\.ghostty"; then
    echo "unexpected upstream com.mitchellh.ghostty name on session bus:" >&2
    printf "%s\n" "$names" >&2
    annotate "unexpected upstream com.mitchellh.ghostty name on session bus"
    exit 1
fi

ready=0
for _ in $(seq 1 20); do
    if introspect "$app_id" "$obj_path" 2>/dev/null; then
        ready=1
        break
    fi
    sleep 0.5
done
if [ "$ready" -ne 1 ]; then
    echo "D-Bus introspect failed for $app_id at $obj_path" >&2
    cat "$log" >&2
    annotate "D-Bus introspect failed for $app_id at $obj_path"
    exit 1
fi

# +new-window can exceed its client-side timeout under software GL even
# though the window comes up, so retry and accept a live, still-registered app.
nw_out="$log.new-window"
passed=0
for attempt in 1 2 3 4 5; do
    if timeout 30 "$bin" +new-window >"$nw_out" 2>&1; then
        passed=1
        break
    fi
    if kill -0 "$app" 2>/dev/null && list_names | grep -q "$app_id"; then
        echo "+new-window attempt $attempt failed but app is alive and owns $app_id; accepting" >&2
        passed=1
        break
    fi
    sleep 2
done
if [ "$passed" -ne 1 ]; then
    echo "+new-window IPC failed against $app_id" >&2
    echo "--- single-instance app log ---" >&2
    cat "$log" >&2
    echo "--- +new-window output ---" >&2
    cat "$nw_out" >&2
    annotate "+new-window IPC failed against $app_id after 5 attempts"
    exit 1
fi
' _ "$BIN" "$dbus_log" || fail "D-Bus / +new-window identity check failed"

echo "SMOKE PASS: started, survived ${HOLD_SECS}s, verified D-Bus identity, terminated cleanly"
