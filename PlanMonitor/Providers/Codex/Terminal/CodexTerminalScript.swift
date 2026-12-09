import Foundation

/// The helper script behind "Get usage by terminal" — `GoogleAIScript`'s pattern, copied: one module
/// is one namespace.
///
/// The sandbox forbids the app from starting `codex`. macOS lets a sandboxed app run a script the
/// **user** placed in `~/Library/Application Scripts/<bundle id>/` (`NSUserUnixTask`); it runs as the
/// user, outside the sandbox. All it does is ask the user's own, signed-in `codex app-server` for the
/// plan's limits over its JSON-RPC stdin: `initialize`, `initialized`, `account/rateLimits/read`. No
/// prompt is sent. It waits for the `"id":2` reply (at most 15 s), closes stdin so codex exits, and
/// keeps only that line. `open`, `xdg-open` and `BROWSER` are launchers that fail, so nothing can pop
/// a browser; codex runs in a private working folder; app-server analytics are off by default.
///
/// Same v2 shape as Google AI's: each run prints the reply the *previous* run saved, starts the next
/// one detached and exits at once, so macOS's ScriptMonitor gear only blinks; with nothing from the
/// last 30 minutes it runs codex in the foreground. One codex at a time; a hung one is killed after
/// two minutes. The cache is `~/Library/Caches/PlanMonitor-codex/` (mode 700).
nonisolated enum CodexTerminalScript {
    static let fileName = "planmonitor-codex-usage.sh"
    /// Raised whenever the text below changes, so an installed older copy reads as outdated.
    static let version = 1
    static let versionMarker = "# planmonitor-codex-usage v"
    /// Printed on stderr, with exit 127, when no `codex` is found.
    static let codexNotFoundMarker = "PLANMONITOR_CODEX_NOT_FOUND"
    /// The three messages, one per line, as `codex app-server` reads them.
    static let messages = [
        #"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"planmonitor","version":"1"}}}"#,
        #"{"method":"initialized"}"#,
        #"{"id":2,"method":"account/rateLimits/read"}"#
    ]

    static let contents = """
    #!/bin/sh
    \(versionMarker)\(version)
    # Installed by PlanMonitor for Codex's "Get usage by terminal". Prints your Codex plan limits by
    # asking your own signed-in `codex app-server` for them (account/rateLimits/read): no prompt is
    # sent, no browser is opened. Each run prints the previous run's saved reply and refreshes it in
    # the background, so it ends at once (macOS shows a gear while a script runs).
    set -u
    CODEX="${PLANMONITOR_CODEX:-}"
    if [ -z "$CODEX" ]; then
      for c in "$HOME/.local/bin/codex" /opt/homebrew/bin/codex /usr/local/bin/codex; do
        if [ -x "$c" ]; then CODEX="$c"; break; fi
      done
    fi
    if [ -z "$CODEX" ]; then CODEX="$(/bin/zsh -lc 'command -v codex' 2>/dev/null)"; fi
    if [ -z "$CODEX" ] || [ ! -x "$CODEX" ]; then echo \(codexNotFoundMarker) >&2; exit 127; fi
    CACHE="$HOME/Library/Caches/PlanMonitor-codex"
    /bin/mkdir -p "$CACHE" && /bin/chmod 700 "$CACHE" || exit 1

    # Runs codex once and saves its "id":2 reply and the exit status.
    refresh() {
      WORK="$(/usr/bin/mktemp -d)" || return 1
      printf '#!/bin/sh\\nexit 1\\n' > "$WORK/open"
      /bin/cp "$WORK/open" "$WORK/xdg-open"
      /bin/chmod 755 "$WORK/open" "$WORK/xdg-open"
      OUT="$WORK/out"
      : > "$OUT"
      (
        printf '%s\\n' \\
          '\(messages[0])' \\
          '\(messages[1])' \\
          '\(messages[2])'
        n=0
        while [ "$n" -lt 75 ]; do
          if /usr/bin/grep -q '^{"id":2,' "$OUT" 2>/dev/null; then break; fi
          /bin/sleep 0.2
          n=$((n + 1))
        done
      ) | (cd "$WORK" && exec /usr/bin/env PATH="$WORK:/usr/bin:/bin:/usr/sbin:/sbin" BROWSER="$WORK/open" \\
        "$CODEX" app-server) > "$OUT" 2>/dev/null &
      echo $! > "$CACHE/codex.pid"
      wait $!
      /bin/rm -f "$CACHE/codex.pid"
      if /usr/bin/grep '^{"id":2,' "$OUT" > "$CACHE/reply.$$.tmp" 2>/dev/null; then
        /bin/mv -f "$CACHE/reply.$$.tmp" "$CACHE/usage.json"
        rc=0
      else
        /bin/rm -f "$CACHE/reply.$$.tmp" "$CACHE/usage.json"
        rc=1
      fi
      /bin/rm -rf "$WORK"
      echo "$rc" > "$CACHE/status.$$.tmp" && /bin/mv -f "$CACHE/status.$$.tmp" "$CACHE/status"
      return "$rc"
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
        # The waiting script first, so it can't record the kill as codex's result; then codex.
        /bin/kill "$(/bin/cat "$CACHE/pid")" 2>/dev/null
        /bin/kill "$(/bin/cat "$CACHE/codex.pid" 2>/dev/null)" 2>/dev/null
        /bin/rm -f "$CACHE/pid" "$CACHE/codex.pid"
      fi
    fi
    /usr/bin/find "$CACHE" -name '*.tmp' -mmin +5 -delete 2>/dev/null

    if [ -n "$(/usr/bin/find "$CACHE/status" -mmin -30 2>/dev/null)" ]; then
      # A recent result: hand it back and refresh it in the background.
      if [ "$running" -eq 0 ]; then
        /usr/bin/nohup /bin/sh "$0" --refresh </dev/null >/dev/null 2>&1 &
        echo $! > "$CACHE/pid"
      fi
      STATUS="$(/bin/cat "$CACHE/status" 2>/dev/null)"
      if [ "$STATUS" = 0 ] && [ -f "$CACHE/usage.json" ]; then /bin/cat "$CACHE/usage.json"; exit 0; fi
      exit "${STATUS:-1}"
    fi

    # Nothing recent (first run, or after a long sleep): run codex now.
    refresh
    rc=$?
    if [ "$rc" -eq 0 ]; then /bin/cat "$CACHE/usage.json"; fi
    exit "$rc"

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
    static func state(forInstalledText text: String?) -> CodexTerminalScriptState {
        guard let text else { return .notInstalled }
        guard let found = installedVersion(of: text) else { return .outdated(found: 0) }
        return found >= version ? .installed : .outdated(found: found)
    }
}
