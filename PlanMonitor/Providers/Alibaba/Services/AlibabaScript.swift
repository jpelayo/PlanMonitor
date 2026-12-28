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
///
/// Script v2 (2026-12-23) also says on stderr when the figures it prints were read.
///
/// **v3 — however bl and Node were installed (user rule, 2026-12-23).** Outside the usual folders
/// (nvm, pnpm, asdf…) both are found with the PATH the user's own Terminal has, asked of their shell
/// once a day at most (`terminal_path`, in the background run).
nonisolated enum AlibabaScript {
    static let fileName = "planmonitor-bl-usage.sh"
    /// Raised whenever the text below changes, so an installed older copy reads as outdated.
    static let version = 3
    static let versionMarker = "# planmonitor-bl-usage v"
    /// Printed on stderr, with exit 127, when no `bl` is found.
    static let blNotFoundMarker = "PLANMONITOR_BL_NOT_FOUND"
    /// Printed on stderr, with exit 126, when `bl` is found but no `node`.
    static let nodeNotFoundMarker = "PLANMONITOR_NODE_NOT_FOUND"
    /// Printed on stderr before every answer, with the time its figures were read (Unix seconds,
    /// with decimals): the answer is the previous run's, so this is how a manual Refresh knows
    /// whether the new figures are in.
    static let readAtMarker = "PLANMONITOR_READ_AT "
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
    CACHE="$HOME/Library/Caches/PlanMonitor-bl"
    /bin/mkdir -p "$CACHE" && /bin/chmod 700 "$CACHE" || exit 1
    # Where programs are usually installed.
    COMMON="/opt/homebrew/bin:/usr/local/bin:$HOME/.npm-global/bin:$HOME/.local/bin:/opt/local/bin:$HOME/.bun/bin:$HOME/.volta/bin:$HOME/Library/pnpm"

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

    # Sets BL and NODE, and MORE: the folders they need on the PATH beyond their own and the system's.
    # Fails with NODE empty when bl is there and Node is not.
    locate() {
      MORE=""
      NODE=""
      BL="${PLANMONITOR_BL:-}"
      if [ -z "$BL" ]; then BL="$(lookup bl "$COMMON")"; fi
      if [ -z "$BL" ]; then MORE="$(terminal_path)"; BL="$(lookup bl "$MORE")"; fi
      if [ -z "$BL" ] || [ ! -x "$BL" ]; then BL=""; return 1; fi
      NODE="$(lookup node "$(/usr/bin/dirname "$BL"):$COMMON")"
      if [ -z "$NODE" ]; then
        if [ -z "$MORE" ]; then MORE="$(terminal_path)"; fi
        NODE="$(lookup node "$MORE")"
      fi
      [ -n "$NODE" ]
    }

    # save STATUS [NOTE]: records how the run ended. A note says what is missing.
    save() {
      if [ -n "${2:-}" ]; then echo "$2" > "$CACHE/note"; else /bin/rm -f "$CACHE/note"; fi
      if [ "$1" -ne 0 ]; then /bin/rm -f "$CACHE/usage.json" "$CACHE/path"; fi
      echo "$1" > "$CACHE/status.$$.tmp" && /bin/mv -f "$CACHE/status.$$.tmp" "$CACHE/status"
    }

    # Runs bl once and saves its reply (or its error object) and exit status.
    refresh() {
      if ! locate; then
        /bin/rm -f "$CACHE/error.json"
        if [ -z "$BL" ]; then save 127 \(blNotFoundMarker); else save 126 \(nodeNotFoundMarker); fi
        return
      fi
      WORK="$(/usr/bin/mktemp -d)" || return
      printf '#!/bin/sh\\nexit 1\\n' > "$WORK/open"
      /bin/cp "$WORK/open" "$WORK/xdg-open"
      /bin/chmod 755 "$WORK/open" "$WORK/xdg-open"
      (cd "$WORK" && exec /usr/bin/env PATH="$WORK:$(/usr/bin/dirname "$NODE"):$(/usr/bin/dirname "$BL"):${MORE:+$MORE:}/usr/bin:/bin:/usr/sbin:/sbin" BROWSER="$WORK/open" \\
        DO_NOT_TRACK=1 NO_UPDATE_NOTIFIER=1 \\
        "$BL" console call --api '\(usageAPI)' --data '{}' --output json) </dev/null > "$CACHE/reply.$$.tmp" 2>/dev/null &
      echo $! > "$CACHE/bl.pid"
      wait $!
      ended=$?
      /bin/rm -f "$CACHE/bl.pid"
      /bin/rm -rf "$WORK"
      if [ "$ended" -eq 0 ]; then
        /bin/mv -f "$CACHE/reply.$$.tmp" "$CACHE/usage.json"
        /bin/rm -f "$CACHE/error.json"
      else
        /usr/bin/head -c 4096 "$CACHE/reply.$$.tmp" > "$CACHE/error.json" 2>/dev/null
        /bin/rm -f "$CACHE/reply.$$.tmp"
      fi
      save "$ended"
    }

    # Says when the saved reply was read, prints it, or bl's saved error object, and exits with bl's status.
    answer() {
      echo "\(readAtMarker)$(/usr/bin/stat -f %Fm "$CACHE/status" 2>/dev/null)" >&2
      if [ -f "$CACHE/note" ]; then /bin/cat "$CACHE/note" >&2; fi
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

    # Something was missing last time: look again now, so a new installation shows at once.
    if [ ! -f "$CACHE/note" ] && [ -n "$(/usr/bin/find "$CACHE/status" -mmin -30 2>/dev/null)" ]; then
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
    static func state(forInstalledText text: String?) -> AlibabaScriptState {
        guard let text else { return .notInstalled }
        guard let found = installedVersion(of: text) else { return .outdated(found: 0) }
        return found >= version ? .installed : .outdated(found: found)
    }
}
