import Foundation

/// The helper script PlanMonitor asks the user to install in its Application Scripts folder for
/// Alibaba — `GoogleAIScript`'s pattern, copied: one module is one namespace.
///
/// The sandbox forbids the app from starting `bl` (Model Studio's CLI, `npm i -g bailian-cli`). macOS
/// lets a sandboxed app run a script the **user** placed in `~/Library/Application Scripts/<bundle
/// id>/` (`NSUserUnixTask`); it runs as the user, outside the sandbox. All it does is ask the user's
/// own, signed-in `bl` for the Token Plan usage — `bl console call` on the usage API, which returns
/// the gateway's whole reply, credits included (`bl usage token-plan` drops them). PlanMonitor holds
/// no Alibaba credential and sends no client id: bl signs in and renews itself in `~/.bailian`.
///
/// Guards: telemetry off (`DO_NOT_TRACK=1`), no update check (`NO_UPDATE_NOTIFIER=1`), `open`,
/// `xdg-open` and `BROWSER` replaced by launchers that fail so nothing can pop a browser, a private
/// working folder, and stdin closed. bl is a Node program, so `node`'s folder goes on the PATH.
///
/// Same v2 shape as Google AI's: each run prints the reply the *previous* run saved, starts the next
/// one detached and exits at once, so macOS's ScriptMonitor gear only blinks; with nothing from the
/// last 30 minutes it runs bl in the foreground. Only one bl runs at a time (the pid guard), so this
/// never races bl's own token renewal. On failure bl's small error object (`{"error":{"code":3,…}}`
/// when signed out — no secrets) is kept and printed with bl's exit status, so the app can tell a
/// missing sign-in from a passing failure. The cache is `~/Library/Caches/PlanMonitor-bl/` (mode 700).
nonisolated enum AlibabaScript {
    static let fileName = "planmonitor-bl-usage.sh"
    /// Raised whenever the text below changes, so an installed older copy reads as outdated.
    static let version = 1
    static let versionMarker = "# planmonitor-bl-usage v"
    /// Printed on stderr, with exit 127, when no `bl` is found.
    static let blNotFoundMarker = "PLANMONITOR_BL_NOT_FOUND"
    /// Printed on stderr, with exit 126, when `bl` is found but no `node`.
    static let nodeNotFoundMarker = "PLANMONITOR_NODE_NOT_FOUND"
    /// The usage API, exactly as the console calls it.
    static let usageAPI = "zeldaHttp.apikeyMgr./tokenplan/personal/api/v2/usage"

    static let contents = """
    #!/bin/sh
    \(versionMarker)\(version)
    # Installed by PlanMonitor for its Alibaba provider. Prints your Model Studio Token Plan usage by
    # asking your own signed-in `bl` (bailian-cli) for it: read-only, no browser is opened, no telemetry,
    # no update check. Each run prints the previous run's saved reply and refreshes it in the
    # background, so it ends at once (macOS shows a gear while a script runs).
    set -u
    BL="${PLANMONITOR_BL:-}"
    if [ -z "$BL" ]; then
      for c in /opt/homebrew/bin/bl /usr/local/bin/bl "$HOME/.npm-global/bin/bl" "$HOME/.local/bin/bl"; do
        if [ -x "$c" ]; then BL="$c"; break; fi
      done
    fi
    if [ -z "$BL" ]; then BL="$(/bin/zsh -lc 'command -v bl' 2>/dev/null)"; fi
    if [ -z "$BL" ] || [ ! -x "$BL" ]; then echo \(blNotFoundMarker) >&2; exit 127; fi
    BLDIR="$(/usr/bin/dirname "$BL")"
    NODE=""
    for d in "$BLDIR" /opt/homebrew/bin /usr/local/bin; do
      if [ -x "$d/node" ]; then NODE="$d/node"; break; fi
    done
    if [ -z "$NODE" ]; then NODE="$(/bin/zsh -lc 'command -v node' 2>/dev/null)"; fi
    if [ -z "$NODE" ] || [ ! -x "$NODE" ]; then echo \(nodeNotFoundMarker) >&2; exit 126; fi
    NODEDIR="$(/usr/bin/dirname "$NODE")"
    CACHE="$HOME/Library/Caches/PlanMonitor-bl"
    /bin/mkdir -p "$CACHE" && /bin/chmod 700 "$CACHE" || exit 1

    # Runs bl once and saves its reply (or its error object) and exit status.
    refresh() {
      WORK="$(/usr/bin/mktemp -d)" || return 1
      printf '#!/bin/sh\\nexit 1\\n' > "$WORK/open"
      /bin/cp "$WORK/open" "$WORK/xdg-open"
      /bin/chmod 755 "$WORK/open" "$WORK/xdg-open"
      (cd "$WORK" && exec /usr/bin/env PATH="$WORK:$NODEDIR:$BLDIR:/usr/bin:/bin:/usr/sbin:/sbin" BROWSER="$WORK/open" \\
        DO_NOT_TRACK=1 NO_UPDATE_NOTIFIER=1 \\
        "$BL" console call --api '\(usageAPI)' --data '{}' --output json) </dev/null > "$CACHE/reply.$$.tmp" 2>/dev/null &
      echo $! > "$CACHE/bl.pid"
      wait $!
      rc=$?
      /bin/rm -f "$CACHE/bl.pid"
      /bin/rm -rf "$WORK"
      if [ "$rc" -eq 0 ]; then
        /bin/mv -f "$CACHE/reply.$$.tmp" "$CACHE/usage.json"
        /bin/rm -f "$CACHE/error.json"
      else
        /usr/bin/head -c 4096 "$CACHE/reply.$$.tmp" > "$CACHE/error.json" 2>/dev/null
        /bin/rm -f "$CACHE/reply.$$.tmp" "$CACHE/usage.json"
      fi
      echo "$rc" > "$CACHE/status.$$.tmp" && /bin/mv -f "$CACHE/status.$$.tmp" "$CACHE/status"
      return "$rc"
    }

    # Prints the saved reply, or bl's saved error object, and exits with bl's status.
    answer() {
      STATUS="$(/bin/cat "$CACHE/status" 2>/dev/null)"
      if [ "$STATUS" = 0 ] && [ -f "$CACHE/usage.json" ]; then /bin/cat "$CACHE/usage.json"; exit 0; fi
      if [ -f "$CACHE/error.json" ]; then /bin/cat "$CACHE/error.json"; fi
      exit "${STATUS:-1}"
    }

    if [ "${1:-}" = "--refresh" ]; then
      refresh
      /bin/rm -f "$CACHE/pid"
      exit 0
    fi

    # A background run still going: leave it, unless it has hung for two minutes.
    running=0
    if [ -f "$CACHE/pid" ] && /bin/kill -0 "$(/bin/cat "$CACHE/pid")" 2>/dev/null; then
      if [ -n "$(/usr/bin/find "$CACHE/pid" -mmin -2 2>/dev/null)" ]; then running=1
      else
        # The waiting script first, so it can't record the kill as bl's result; then bl.
        /bin/kill "$(/bin/cat "$CACHE/pid")" 2>/dev/null
        /bin/kill "$(/bin/cat "$CACHE/bl.pid" 2>/dev/null)" 2>/dev/null
        /bin/rm -f "$CACHE/pid" "$CACHE/bl.pid"
      fi
    fi
    /usr/bin/find "$CACHE" -name '*.tmp' -mmin +5 -delete 2>/dev/null

    if [ -n "$(/usr/bin/find "$CACHE/status" -mmin -30 2>/dev/null)" ]; then
      # A recent result: hand it back and refresh it in the background.
      if [ "$running" -eq 0 ]; then
        /usr/bin/nohup /bin/sh "$0" --refresh </dev/null >/dev/null 2>&1 &
        echo $! > "$CACHE/pid"
      fi
      answer
    fi

    # Nothing recent (first run, or after a long sleep): run bl now.
    refresh
    answer

    """

    /// The version an installed copy declares, from its marker line; `nil` when it carries none.
    static func installedVersion(of text: String) -> Int? {
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).prefix(5) {
            guard line.hasPrefix(versionMarker) else { continue }
            return Int(line.dropFirst(versionMarker.count).prefix { $0.isNumber })
        }
        return nil
    }

    /// Installed and current, older, or absent — from the file's text (`nil` = no file).
    static func state(forInstalledText text: String?) -> AlibabaScriptState {
        guard let text else { return .notInstalled }
        guard let found = installedVersion(of: text) else { return .outdated(found: 0) }
        return found >= version ? .installed : .outdated(found: found)
    }
}
