import Foundation

/// The helper script PlanMonitor asks the user to install in its Application Scripts folder.
///
/// The sandbox forbids the app from starting `agy` itself. macOS lets a sandboxed app run a script
/// the **user** placed in `~/Library/Application Scripts/<bundle id>/` (`NSUserUnixTask`); that
/// script runs outside the sandbox, as the user, and the app reads what it prints. All it does is
/// `agy -p /usage --output-format json` — no prompt is sent — with the guards a passive probe
/// needs (as CodexBar runs it): agy's auto-update off (the literal `true` is required), `open` and
/// `xdg-open` replaced by launchers that fail so a lapsed sign-in can never pop a browser, and a
/// private working folder so no project's settings are read.
///
/// **v2 — one blink instead of a gear (user decision, 2026-11-24).** macOS's ScriptMonitor shows a
/// spinning gear in the menu bar for as long as the script runs; agy takes ~3 s. So each run prints
/// the report the *previous* run's background agy saved, starts the next one detached, and exits
/// in milliseconds: the gear only blinks, and the figures are one polling interval old. With no
/// result from the last 30 minutes (first run, after a long sleep) it runs agy in the foreground
/// once. A failed background run is reported by the next run with agy's exit status, as v1 did.
/// The cache holds only the usage report and the Terminal's PATH, in
/// `~/Library/Caches/PlanMonitor-agy/` (mode 700).
///
/// **v3** (2026-12-23) also says on stderr when the figures it prints were read.
///
/// **v4 — however agy was installed (user rule, 2026-12-23).** An agy outside the usual folders, or
/// one that is itself a script, is found and run with the PATH the user's own Terminal has, asked of
/// their shell once a day at most (`terminal_path`, in the background run).
nonisolated enum GoogleAIScript {
    static let fileName = "planmonitor-agy-usage.sh"
    /// Raised whenever the text below changes, so an installed older copy reads as outdated.
    static let version = 4
    static let versionMarker = "# planmonitor-agy-usage v"
    /// Printed on stderr, with exit 127, when no `agy` is found.
    static let agyNotFoundMarker = "PLANMONITOR_AGY_NOT_FOUND"
    /// Printed on stderr before every answer, with the time its figures were read (Unix seconds,
    /// with decimals): the answer is the previous run's, so this is how a manual Refresh knows
    /// whether the new figures are in.
    static let readAtMarker = "PLANMONITOR_READ_AT "

    static let contents = """
    #!/bin/sh
    \(versionMarker)\(version)
    # Installed by PlanMonitor for its Google AI provider. Prints your Antigravity limits by running
    # `agy -p /usage --output-format json`: no prompt is sent, no browser is opened, agy is never updated.
    # Each run prints the previous run's saved report and refreshes it in the background, so it ends
    # at once (macOS shows a gear while a script runs).
    set -u
    CACHE="$HOME/Library/Caches/PlanMonitor-agy"
    /bin/mkdir -p "$CACHE" && /bin/chmod 700 "$CACHE" || exit 1
    # Where programs are usually installed.
    COMMON="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/opt/local/bin:$HOME/.npm-global/bin:$HOME/.bun/bin:$HOME/.volta/bin:$HOME/Library/pnpm"

    # lookup NAME FOLDERS: the first NAME that can be run in FOLDERS, separated by colons.
    lookup() (
      set -f
      IFS=:
      for d in $2; do
        if [ -f "$d/$1" ] && [ -x "$d/$1" ]; then echo "$d/$1"; exit 0; fi
      done
      exit 1
    )

    # The PATH your own Terminal has, then the usual folders. Asked of your shell once a day at most,
    # which gets 10 seconds to answer.
    terminal_path() {
      if [ -z "$(/usr/bin/find "$CACHE/path" -mmin -1440 2>/dev/null)" ]; then
        LOGIN="${SHELL:-/bin/zsh}"
        if [ ! -x "$LOGIN" ]; then LOGIN=/bin/zsh; fi
        for how in -ilc -lc -ic; do
          /usr/bin/perl -e 'use POSIX (); POSIX::setsid(); exec @ARGV' "$LOGIN" "$how" \\
            '/usr/bin/env | /usr/bin/sed -n "s/^PATH=/PLANMONITOR_PATH=/p"' </dev/null > "$CACHE/path.$$.tmp" 2>/dev/null &
          asked=$!
          n=0
          while /bin/kill -0 "$asked" 2>/dev/null && [ "$n" -lt 50 ]; do /bin/sleep 0.2; n=$((n + 1)); done
          if [ "$n" -ge 50 ]; then /bin/kill -9 "-$asked" 2>/dev/null; fi
          wait "$asked" 2>/dev/null
          answered="$(/usr/bin/sed -n 's/^.*PLANMONITOR_PATH=//p' "$CACHE/path.$$.tmp" | /usr/bin/tail -1)"
          /bin/rm -f "$CACHE/path.$$.tmp"
          if [ -n "$answered" ]; then echo "$answered" > "$CACHE/path"; break; fi
        done
      fi
      echo "$(/bin/cat "$CACHE/path" 2>/dev/null):$COMMON"
    }

    # Sets AGY, and MORE: the folders it needs on its PATH beyond its own and the system's.
    locate() {
      MORE=""
      AGY="${PLANMONITOR_AGY:-}"
      if [ -z "$AGY" ]; then AGY="$(lookup agy "$COMMON")"; fi
      if [ -z "$AGY" ]; then MORE="$(terminal_path)"; AGY="$(lookup agy "$MORE")"; fi
      if [ -z "$AGY" ] || [ ! -x "$AGY" ]; then return 1; fi
      # A script, not a program: it needs what your Terminal has, and the one your Terminal starts.
      if [ "$(/usr/bin/head -c 2 "$AGY" 2>/dev/null)" = "#!" ]; then
        if [ -z "$MORE" ]; then MORE="$(terminal_path)"; fi
        if [ -z "${PLANMONITOR_AGY:-}" ]; then AGY="$(lookup agy "$MORE")"; fi
      fi
      return 0
    }

    # save STATUS [NOTE]: records how the run ended. A note says what is missing.
    save() {
      if [ -n "${2:-}" ]; then echo "$2" > "$CACHE/note"; else /bin/rm -f "$CACHE/note"; fi
      if [ "$1" -ne 0 ]; then /bin/rm -f "$CACHE/usage.json" "$CACHE/path"; fi
      echo "$1" > "$CACHE/status.$$.tmp" && /bin/mv -f "$CACHE/status.$$.tmp" "$CACHE/status"
    }

    # Runs agy once and saves its report and exit status.
    refresh() {
      if ! locate; then save 127 \(agyNotFoundMarker); return; fi
      WORK="$(/usr/bin/mktemp -d)" || return
      printf '#!/bin/sh\\nexit 1\\n' > "$WORK/open"
      /bin/cp "$WORK/open" "$WORK/xdg-open"
      /bin/chmod 755 "$WORK/open" "$WORK/xdg-open"
      (cd "$WORK" && exec /usr/bin/env PATH="$WORK:$(/usr/bin/dirname "$AGY"):${MORE:+$MORE:}/usr/bin:/bin:/usr/sbin:/sbin" BROWSER="$WORK/open" AGY_CLI_DISABLE_AUTO_UPDATE=true \\
        "$AGY" -p /usage --output-format json) > "$CACHE/usage.$$.tmp" 2>/dev/null &
      echo $! > "$CACHE/agy.pid"
      wait $!
      ended=$?
      /bin/rm -f "$CACHE/agy.pid"
      /bin/rm -rf "$WORK"
      if [ "$ended" -eq 0 ]; then /bin/mv -f "$CACHE/usage.$$.tmp" "$CACHE/usage.json"; else /bin/rm -f "$CACHE/usage.$$.tmp"; fi
      save "$ended"
    }

    # Says when the saved figures were read, prints them, and exits with the status of that run.
    answer() {
      echo "\(readAtMarker)$(/usr/bin/stat -f %Fm "$CACHE/status" 2>/dev/null)" >&2
      if [ -f "$CACHE/note" ]; then /bin/cat "$CACHE/note" >&2; fi
      STATUS="$(/bin/cat "$CACHE/status" 2>/dev/null)"
      if [ "$STATUS" = 0 ] && [ -f "$CACHE/usage.json" ]; then /bin/cat "$CACHE/usage.json"; exit 0; fi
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
        # The waiting script first, so it can't record the kill as agy's result; then agy.
        /bin/kill "$(/bin/cat "$CACHE/pid")" 2>/dev/null
        /bin/kill "$(/bin/cat "$CACHE/agy.pid" 2>/dev/null)" 2>/dev/null
        /bin/rm -f "$CACHE/pid" "$CACHE/agy.pid"
      fi
    fi
    /usr/bin/find "$CACHE" -name '*.tmp' -mmin +5 -delete 2>/dev/null

    # agy was missing last time: look again now, so a new installation shows at once.
    if [ ! -f "$CACHE/note" ] && [ -n "$(/usr/bin/find "$CACHE/status" -mmin -30 2>/dev/null)" ]; then
      # A recent result: hand it back and refresh it in the background.
      if [ "$running" -eq 0 ]; then
        /usr/bin/nohup /bin/sh "$0" --refresh </dev/null >/dev/null 2>&1 &
        echo $! > "$CACHE/pid"
      fi
      answer
    fi

    # Nothing recent (first run, or after a long sleep): run agy now.
    refresh
    answer

    """

    /// When the figures a run printed were read, from its stderr; `nil` for an older script, which
    /// does not say, or a line that is not a date.
    static func readAt(inErrorOutput data: Data) -> Date? {
        let text = String(decoding: data, as: UTF8.self)
        guard let line = text.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix(readAtMarker) }),
              let seconds = Double(line.dropFirst(readAtMarker.count)), seconds.isFinite, seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    /// The version an installed copy declares, from its marker line; `nil` when it carries none.
    static func installedVersion(of text: String) -> Int? {
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).prefix(5) {
            guard line.hasPrefix(versionMarker) else { continue }
            return Int(line.dropFirst(versionMarker.count).prefix { $0.isNumber })
        }
        return nil
    }

    /// Installed and current, older, or absent — from the file's text (`nil` = no file).
    static func state(forInstalledText text: String?) -> GoogleAIScriptState {
        guard let text else { return .notInstalled }
        guard let found = installedVersion(of: text) else { return .outdated(found: 0) }
        return found >= version ? .installed : .outdated(found: found)
    }
}
