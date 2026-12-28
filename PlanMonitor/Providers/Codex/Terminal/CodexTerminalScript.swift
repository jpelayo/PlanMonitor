import Foundation

/// The helper script behind "Get usage by terminal" — `GoogleAIScript`'s pattern, copied: one module
/// is one namespace.
///
/// The sandbox forbids the app from starting `codex`. macOS lets a sandboxed app run a script the
/// **user** placed in `~/Library/Application Scripts/<bundle id>/` (`NSUserUnixTask`); it runs as the
/// user, outside the sandbox. All it does is ask the user's own, signed-in `codex app-server` for the
/// plan's limits over its JSON-RPC stdin: `initialize`, `initialized`, `account/rateLimits/read`. No
/// prompt is sent. It waits for the `"id":2` reply (at most 15 s, less if codex quits), closes stdin so
/// codex exits, and keeps only that line. `open`, `xdg-open` and `BROWSER` are launchers that fail, so
/// nothing can pop a browser; codex runs in a private working folder; app-server analytics are off by
/// default.
///
/// Same v2 shape as Google AI's: each run prints the reply the *previous* run saved, starts the next
/// one detached and exits at once, so macOS's ScriptMonitor gear only blinks; with nothing from the
/// last 30 minutes it runs codex in the foreground. One codex at a time; a hung one is killed after
/// two minutes. The cache is `~/Library/Caches/PlanMonitor-codex/` (mode 700).
///
/// Script v2 (2026-12-23) also says on stderr when the figures it prints were read.
///
/// **v3 — however codex was installed (user rule, 2026-12-23).** npm's `codex` is a small Node
/// launcher for a native program inside the same package: the script starts that program itself, so
/// Node is not needed. Otherwise codex runs with the PATH the user's own Terminal has, asked of their
/// shell once a day at most (`terminal_path`, in the background run), so whatever starts there starts
/// here. A codex that still can't start is told apart from one that failed.
nonisolated enum CodexTerminalScript {
    static let fileName = "planmonitor-codex-usage.sh"
    /// Raised whenever the text below changes, so an installed older copy reads as outdated.
    static let version = 3
    static let versionMarker = "# planmonitor-codex-usage v"
    /// Printed on stderr, with exit 127, when no `codex` is found.
    static let codexNotFoundMarker = "PLANMONITOR_CODEX_NOT_FOUND"
    /// Printed on stderr, with exit 126, when `codex` is found but the system can't start it.
    static let codexCannotStartMarker = "PLANMONITOR_CODEX_CANNOT_START"
    /// Printed on stderr before every answer, with the time its figures were read (Unix seconds,
    /// with decimals): the answer is the previous run's, so this is how a manual Refresh knows
    /// whether the new figures are in.
    static let readAtMarker = "PLANMONITOR_READ_AT "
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
    CACHE="$HOME/Library/Caches/PlanMonitor-codex"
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

    # npm's codex is a launcher that needs Node; the real program is inside the same package.
    native() {
      package="$(/usr/bin/dirname "$(/usr/bin/dirname "$(/usr/bin/readlink -f "$CODEX")")")"
      if [ "$(/usr/bin/uname -m)" = arm64 ]; then cpu=arm64; triple=aarch64-apple-darwin; else cpu=x64; triple=x86_64-apple-darwin; fi
      for vendor in "$package/node_modules/@openai/codex-darwin-$cpu/vendor" "$package/../codex-darwin-$cpu/vendor" "$package/vendor"; do
        for folder in bin codex; do
          if [ -x "$vendor/$triple/$folder/codex" ]; then echo "$vendor/$triple/$folder/codex"; return 0; fi
        done
      done
      return 1
    }

    is_launcher() { [ "$(/usr/bin/head -c 2 "$CODEX" 2>/dev/null)" = "#!" ]; }

    # Sets CODEX, and MORE: the folders it needs on its PATH beyond its own and the system's.
    locate() {
      MORE=""
      CODEX="${PLANMONITOR_CODEX:-}"
      if [ -z "$CODEX" ]; then CODEX="$(lookup codex "$COMMON")"; fi
      if [ -z "$CODEX" ]; then MORE="$(terminal_path)"; CODEX="$(lookup codex "$MORE")"; fi
      if [ -z "$CODEX" ] || [ ! -x "$CODEX" ]; then return 1; fi
      if is_launcher; then
        if real="$(native)"; then CODEX="$real"; return 0; fi
        if [ -z "$MORE" ]; then MORE="$(terminal_path)"; fi
        # The one your Terminal starts, should there be more than one.
        if [ -z "${PLANMONITOR_CODEX:-}" ]; then CODEX="$(lookup codex "$MORE")"; fi
        if is_launcher && real="$(native)"; then CODEX="$real"; fi
      fi
      return 0
    }

    # save STATUS [NOTE]: records how the run ended. A note says what is missing.
    save() {
      if [ -n "${2:-}" ]; then echo "$2" > "$CACHE/note"; else /bin/rm -f "$CACHE/note"; fi
      if [ "$1" -ne 0 ]; then /bin/rm -f "$CACHE/usage.json" "$CACHE/path"; fi
      echo "$1" > "$CACHE/status.$$.tmp" && /bin/mv -f "$CACHE/status.$$.tmp" "$CACHE/status"
    }

    # Runs codex once and saves its "id":2 reply and the exit status.
    refresh() {
      if ! locate; then save 127 \(codexNotFoundMarker); return; fi
      WORK="$(/usr/bin/mktemp -d)" || return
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
          # codex has quit: nothing more is coming.
          if [ -s "$WORK/pid" ] && ! /bin/kill -0 "$(/bin/cat "$WORK/pid")" 2>/dev/null; then break; fi
          /bin/sleep 0.2
          n=$((n + 1))
        done
      ) | (cd "$WORK" && exec /usr/bin/env PATH="$WORK:$(/usr/bin/dirname "$CODEX"):${MORE:+$MORE:}/usr/bin:/bin:/usr/sbin:/sbin" BROWSER="$WORK/open" \\
        "$CODEX" app-server) > "$OUT" 2>/dev/null &
      echo $! > "$CACHE/codex.pid"
      echo $! > "$WORK/pid"
      wait $!
      ended=$?
      /bin/rm -f "$CACHE/codex.pid"
      if /usr/bin/grep '^{"id":2,' "$OUT" > "$CACHE/reply.$$.tmp" 2>/dev/null; then
        /bin/mv -f "$CACHE/reply.$$.tmp" "$CACHE/usage.json"
        save 0
      else
        /bin/rm -f "$CACHE/reply.$$.tmp"
        # 126 and 127 are the system's: the program, or what it runs on, could not be started.
        case "$ended" in
          126|127) save 126 \(codexCannotStartMarker) ;;
          *) save 1 ;;
        esac
      fi
      /bin/rm -rf "$WORK"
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
        # The waiting script first, so it can't record the kill as codex's result; then codex.
        /bin/kill "$(/bin/cat "$CACHE/pid")" 2>/dev/null
        /bin/kill "$(/bin/cat "$CACHE/codex.pid" 2>/dev/null)" 2>/dev/null
        /bin/rm -f "$CACHE/pid" "$CACHE/codex.pid"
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

    # Nothing recent (first run, or after a long sleep): run codex now.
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
    static func state(forInstalledText text: String?) -> CodexTerminalScriptState {
        guard let text else { return .notInstalled }
        guard let found = installedVersion(of: text) else { return .outdated(found: 0) }
        return found >= version ? .installed : .outdated(found: found)
    }
}
