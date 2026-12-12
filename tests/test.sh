#!/usr/bin/env bash
set -eo pipefail
# The timestamp fixtures below are UTC. Pin the zone so the suite passes on a
# host whose local zone is not UTC (issue #20).
export TZ=UTC
unset TMUX_PANE TMUX_ROOM_REX_BIN

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SCRIPT="$ROOT/bin/tmux-room"

fail() { echo "FAIL: $*" >&2; exit 1; }

# Guard the issue #20 pin: render the fixture epoch the same way the room table
# does, and fail with the actual cause when the local zone leaks in.
assert_utc_test_zone() {
  local rendered
  rendered=$(/usr/bin/python3 -c 'import datetime; print(datetime.datetime.fromtimestamp(1700003600).strftime("%Y-%m-%d %H:%M"))')
  [[ "$rendered" == "2023-11-14 23:13" ]] || \
    fail "tests must run in UTC, got $rendered (TZ=${TZ:-unset}); see issue #20"
}
assert_utc_test_zone
assert_contains() {
  case "$1" in *"$2"*) ;; *) fail "expected output to contain: $2\nactual:\n$1";; esac
}
assert_not_contains() {
  case "$1" in *"$2"*) fail "expected output not to contain unsafe value";; *) ;; esac
}
assert_before() {
  case "$1" in *"$2"*"$3"*) ;; *) fail "expected $2 to appear before $3";; esac
}
assert_no_entry_with_prefix() {
  /usr/bin/python3 -c 'import os,sys; raise SystemExit(1 if any(name.startswith(sys.argv[2]) for name in os.listdir(sys.argv[1])) else 0)' \
    "$1" "$2" || fail "unexpected staging file with prefix $2"
}
assert_max_display_width() {
  printf '%s' "$1" | /usr/bin/python3 -c '
import re
import sys
import unicodedata

limit = int(sys.argv[1])
ansi = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]")
for number, raw in enumerate(sys.stdin.read().splitlines(), 1):
    line = ansi.sub("", raw)
    width = sum(0 if unicodedata.combining(ch) else 2 if unicodedata.east_asian_width(ch) in ("W", "F") else 1 for ch in line)
    if width > limit:
        raise SystemExit("line %d is %d columns, expected at most %d: %r" % (number, width, limit, line))
' "$2" || fail "output exceeded $2 columns"
}
normalize_wrapped_output() {
  printf '%s' "$1" | /usr/bin/python3 -c '
import sys

print(" ".join(line.strip() for line in sys.stdin.read().splitlines() if line.strip()))
'
}
assert_filtered_screen() {
  printf '%s' "$1" | /usr/bin/python3 -c '
import re
import sys

query, present, absent = sys.argv[1:]
screens = sys.stdin.read().split("\x1b[H")
matches = [re.sub(r"\x1b\[[0-?]*[ -/]*[@-~]", "", screen) for screen in screens if "SEARCH: " + query in screen]
if not matches:
    raise SystemExit("no filtered picker screen found")
screen = matches[-1]
if present not in screen or absent in screen:
    raise SystemExit("unexpected filtered screen: %r" % screen)
' "$2" "$3" "$4" || fail "filtered picker screen was unsafe or incorrect"
}
assert_cleared_screen() {
  printf '%s' "$1" | /usr/bin/python3 -c '
import re
import sys

first, second = sys.argv[1:]
screens = sys.stdin.read().split("\x1b[H")
screen = re.sub(r"\x1b\[[0-?]*[ -/]*[@-~]", "", screens[-1])
if "SEARCH:" in screen or first not in screen or second not in screen:
    raise SystemExit("unexpected cleared picker screen: %r" % screen)
' "$2" "$3" || fail "picker search did not clear safely"
}

bash -n "$SCRIPT"
bash -n "$ROOT/install.sh"
[[ "$("$SCRIPT" --version)" == "tmux-room 0.8.1" ]] || fail "version should be 0.8.1"
help=$("$SCRIPT" --help)
assert_contains "$help" "--all"
assert_contains "$help" "--fleet"
assert_contains "$help" "--fleet-json"
assert_contains "$help" "device:room"
assert_contains "$help" "--kill"
assert_contains "$help" "close the highlighted room"
assert_contains "$help" "--json"
assert_contains "$help" "--inspect"
assert_contains "$help" "--metadata"
assert_contains "$help" "--cleanup-stale"
assert_contains "$help" "tmux-room/emoji"
assert_contains "$help" "--open"
assert_contains "$help" "--model"
assert_contains "$help" "--list-clients"
assert_contains "$help" "--rex <room>"
assert_contains "$help" "--no-rex"
assert_contains "$help" "--rex-audit [--fix] [--json]"

MOCK=$(mktemp -d)
trap '[[ -z "${REAL_TMUX_SOCKET:-}" ]] || "${REAL_TMUX_BIN:-tmux}" -L "$REAL_TMUX_SOCKET" kill-server >/dev/null 2>&1 || true; rm -rf "$MOCK"' EXIT
export TMUX_ROOM_CONFIG_DIR="$MOCK/config"
export TMUX_ROOM_REX=0
# Keep a Rex install on the test host out of every test that does not opt in.
export TMUX_ROOM_REX_BIN="$MOCK/rex-missing"
mkdir -p "$TMUX_ROOM_CONFIG_DIR"
MOCK_ID_1="\$1"
MOCK_ID_2="\$2"
MOCK_ID_3="\$3"
MOCK_ID_4="\$4"

cat > "$MOCK/tmux" <<'EOF'
#!/usr/bin/env bash
[[ -n "${TMUX_MOCK_LOG:-}" ]] && printf '%s\n' "$*" >> "$TMUX_MOCK_LOG"
case "$1" in
  has-session) exit 0 ;;
  list-sessions)
    echo '$1'
    if [[ "${TMUX_TWO_ROOMS:-}" == "1" ]]; then
      echo '$2'
    fi
    if [[ -n "${TMUX_MOCK_STATE_DIR:-}" && -f "$TMUX_MOCK_STATE_DIR/new-room" ]]; then
      echo '$3'
    fi
    if [[ "${TMUX_PIPE_ROOM:-}" == "1" ]]; then
      echo '$4'
    fi
    ;;
  display-message)
    if [[ "$*" == *'#{socket_path}'* ]]; then
      printf '%s\n' "$TMUX_MOCK_STATE_DIR/socket"
      exit 0
    fi
    display_name=alpha
    display_default_id='$1'
    case "$*" in *'$2:'*) display_name=beta; display_default_id='$2' ;; esac
    case "$*" in *'$3:'*)
      display_default_id='$3'
      if [[ -n "${TMUX_MOCK_STATE_DIR:-}" && -f "$TMUX_MOCK_STATE_DIR/new-room" ]]; then
        read -r display_name < "$TMUX_MOCK_STATE_DIR/new-room"
      else
        display_name=gamma
      fi
      ;;
    esac
    case "$*" in *'$4:'*) display_name='a|b'; display_default_id='$4' ;; esac
    if [[ "$display_default_id" == '$1' && -n "${TMUX_MOCK_ROOM_NAME:-}" ]]; then
      display_name="$TMUX_MOCK_ROOM_NAME"
    fi
    if [[ "$display_default_id" == '$1' && -n "${TMUX_MOCK_STATE_DIR:-}" && -f "$TMUX_MOCK_STATE_DIR/renamed" ]]; then
      read -r display_name < "$TMUX_MOCK_STATE_DIR/renamed"
    fi
    if [[ "$*" == *'#{session_id}|#{session_attached}|#{session_activity}|#{@tmux_room_pinned}|#{@tmux_room_protected}'* ]]; then
      [[ "${TMUX_GUARD_READ_FAIL:-0}" == "1" ]] && exit 1
      display_attached=0
      [[ "$display_default_id" == '$1' ]] && display_attached=1
      display_activity="${TMUX_DISPLAY_ACTIVITY:-1700003600}"
      if [[ -n "${TMUX_SNAPSHOT_COUNTER:-}" ]]; then
        snapshot_count=0
        [[ -f "$TMUX_SNAPSHOT_COUNTER" ]] && read -r snapshot_count < "$TMUX_SNAPSHOT_COUNTER"
        snapshot_count=$((snapshot_count + 1))
        printf '%s\n' "$snapshot_count" > "$TMUX_SNAPSHOT_COUNTER"
        if ((snapshot_count >= ${TMUX_FINAL_AFTER:-3})) && [[ -n "${TMUX_FINAL_ATTACHED:-}" ]]; then
          display_attached="$TMUX_FINAL_ATTACHED"
        fi
        if ((snapshot_count >= ${TMUX_FINAL_AFTER:-3})) && [[ -n "${TMUX_FINAL_ACTIVITY:-}" ]]; then
          display_activity="$TMUX_FINAL_ACTIVITY"
        fi
      fi
      display_pinned="${TMUX_META_PINNED:-}"
      display_protected="${TMUX_META_PROTECTED:-}"
      if [[ -n "${TMUX_PROTECTED_COUNTER:-}" ]]; then
        protected_count=0
        [[ -f "$TMUX_PROTECTED_COUNTER" ]] && read -r protected_count < "$TMUX_PROTECTED_COUNTER"
        protected_count=$((protected_count + 1))
        printf '%s\n' "$protected_count" > "$TMUX_PROTECTED_COUNTER"
        if ((protected_count >= ${TMUX_PROTECTED_AFTER:-999999})); then
          display_protected=1
        fi
      fi
      printf '%s|%s|%s|%s|%s\n' "$display_default_id" "$display_attached" "$display_activity" "$display_pinned" "$display_protected"
    elif [[ "$*" == *'#{session_id}|#{session_windows}|#{session_attached}|#{session_created}|#{session_activity}'* ]]; then
      display_id="${TMUX_LOAD_ID:-$display_default_id}"
      display_windows=1
      display_attached=0
      [[ "$display_default_id" == '$1' ]] && display_windows=2
      [[ "$display_default_id" == '$1' ]] && display_attached=1
      printf '%s|%s|%s|%s|%s\n' "$display_id" "$display_windows" "$display_attached" 1700000000 1700003600
    elif [[ "$*" == *'#{session_id}|#{session_name}|#{session_attached}|#{session_activity}'* ]]; then
      display_id="${TMUX_REVALIDATE_ID:-$display_default_id}"
      display_attached=0
      display_activity="${TMUX_DISPLAY_ACTIVITY:-1700003600}"
      if [[ -n "${TMUX_SNAPSHOT_COUNTER:-}" ]]; then
        snapshot_count=0
        [[ -f "$TMUX_SNAPSHOT_COUNTER" ]] && read -r snapshot_count < "$TMUX_SNAPSHOT_COUNTER"
        snapshot_count=$((snapshot_count + 1))
        printf '%s\n' "$snapshot_count" > "$TMUX_SNAPSHOT_COUNTER"
        if ((snapshot_count >= 2)) && [[ -n "${TMUX_FINAL_ATTACHED:-}" ]]; then
          display_attached="$TMUX_FINAL_ATTACHED"
        fi
        if ((snapshot_count >= 2)) && [[ -n "${TMUX_FINAL_ACTIVITY:-}" ]]; then
          display_activity="$TMUX_FINAL_ACTIVITY"
        fi
      fi
      printf '%s|%s|%s|%s\n' "$display_id" "$display_name" "$display_attached" "$display_activity"
    elif [[ "$*" == *'#{session_id}|#{session_name}'* ]]; then
      display_id="${TMUX_REVALIDATE_ID:-$display_default_id}"
      if [[ -n "${TMUX_ID_COUNTER:-}" ]]; then
        count=0
        [[ -f "$TMUX_ID_COUNTER" ]] && read -r count < "$TMUX_ID_COUNTER"
        count=$((count + 1))
        printf '%s\n' "$count" > "$TMUX_ID_COUNTER"
        if ((count >= 2)) && [[ -n "${TMUX_SECOND_REVALIDATE_ID:-}" ]]; then
          display_id="$TMUX_SECOND_REVALIDATE_ID"
        fi
      fi
      printf '%s|%s\n' "$display_id" "$display_name"
    else
      case "$*" in
        *'#{session_id}') printf '%s\n' "$display_default_id" ;;
        *'#{session_name}') printf '%s\n' "$display_name" ;;
        *'#{session_windows}') [[ "$display_default_id" == '$1' ]] && echo 2 || echo 1 ;;
        *'#{session_attached}') [[ "$display_default_id" == '$1' ]] && echo 1 || echo 0 ;;
        *'#{session_created}') echo 1700000000 ;;
        *'#{session_activity}') echo 1700003600 ;;
      esac
    fi
    ;;
  list-panes)
    if [[ -n "${TMUX_LIST_PANES_FAIL_TARGET:-}" && "$*" == *"-t $TMUX_LIST_PANES_FAIL_TARGET -F #{pane_current_path}"* ]]; then
      exit 1
    fi
    pane_path="${TMUX_MOCK_PANE_PATH:-/work/knowledge-hub}"
    case "$*" in
      *'#{pane_pid}|#{pane_current_path}'*) printf '2147483647|%s|node|review\n' "$pane_path" ;;
      *'#{pane_current_path}'*) printf '%s\n' "$pane_path" ;;
      *'#{pane_pid}'*) echo '2147483647' ;;
    esac
    ;;
  show-options)
    if [[ "${TMUX_ATTENTION_FIXTURE:-}" == "1" ]]; then
      case "$*" in
        *'$1 @tmux_room_driver') printf 'codex\n'; exit 0 ;;
        *'$2 @tmux_room_driver') printf 'claude\n'; exit 0 ;;
        *'$1 @tmux_room_state_at'|*'$2 @tmux_room_state_at') date +%s; exit 0 ;;
        *'$1 @tmux_room_state') printf 'failed\n'; exit 0 ;;
        *'$2 @tmux_room_state') printf 'needs_input\n'; exit 0 ;;
        *'$1 @tmux_room_note') printf 'build failed\n'; exit 0 ;;
        *'$2 @tmux_room_note') printf 'review requested\n'; exit 0 ;;
        *'$4 @tmux_room_pinned') printf '1\n'; exit 0 ;;
      esac
    fi
    case "$*" in
      *'@tmux_room_driver') [[ -n "${TMUX_META_DRIVER+x}" ]] || exit 1; printf '%s\n' "$TMUX_META_DRIVER" ;;
      *'@tmux_room_state_at') [[ -n "${TMUX_META_STATE_AT+x}" ]] || exit 1; printf '%s\n' "$TMUX_META_STATE_AT" ;;
      *'@tmux_room_state') [[ -n "${TMUX_META_STATE+x}" ]] || exit 1; printf '%s\n' "$TMUX_META_STATE" ;;
      *'@tmux_room_note') [[ -n "${TMUX_META_NOTE+x}" ]] || exit 1; printf '%s\n' "$TMUX_META_NOTE" ;;
      *'@tmux_room_pinned') [[ -n "${TMUX_META_PINNED+x}" ]] || exit 1; printf '%s\n' "$TMUX_META_PINNED" ;;
      *'@tmux_room_rex_id') cat "${TMUX_MOCK_STATE_DIR:?}/rex-id" ;;
      *'@tmux_room_protected')
        if [[ -n "${TMUX_PROTECTED_COUNTER:-}" ]]; then
          protected_count=0
          [[ -f "$TMUX_PROTECTED_COUNTER" ]] && read -r protected_count < "$TMUX_PROTECTED_COUNTER"
          protected_count=$((protected_count + 1))
          printf '%s\n' "$protected_count" > "$TMUX_PROTECTED_COUNTER"
          if ((protected_count >= ${TMUX_PROTECTED_AFTER:-999999})); then
            printf '1\n'
            exit 0
          fi
        fi
        [[ -n "${TMUX_META_PROTECTED+x}" ]] || exit 1
        printf '%s\n' "$TMUX_META_PROTECTED"
        ;;
      *) exit 1 ;;
    esac
    ;;
  if-shell)
    [[ "${TMUX_ATOMIC_FAIL:-0}" == "1" ]] && exit 1
    if [[ "${TMUX_ATOMIC_BLOCK:-0}" == "1" ]]; then
      printf 'TMUX_ROOM_BLOCKED\n'
      exit 0
    fi
    if [[ -n "${TMUX_MOCK_LOG:-}" ]]; then
      case "$*" in
        *'$1:'*) printf 'atomic-kill $1\n' >> "$TMUX_MOCK_LOG" ;;
        *'$2:'*) printf 'atomic-kill $2\n' >> "$TMUX_MOCK_LOG" ;;
        *'$3:'*) printf 'atomic-kill $3\n' >> "$TMUX_MOCK_LOG" ;;
        *'$4:'*) printf 'atomic-kill $4\n' >> "$TMUX_MOCK_LOG" ;;
      esac
    fi
    exit 0
    ;;
  new-session)
    while (($# > 0)); do
      if [[ "$1" == "-s" ]]; then
        printf '%s\n' "$2" > "$TMUX_MOCK_STATE_DIR/new-room"
        printf '%s\n' '$3'
        break
      fi
      shift
    done
    ;;
  rename-session)
    case "$3" in
      '$3') printf '%s\n' "$4" > "$TMUX_MOCK_STATE_DIR/new-room" ;;
      *) printf '%s\n' "$4" > "$TMUX_MOCK_STATE_DIR/renamed" ;;
    esac
    ;;
  set-option)
    if [[ -n "${TMUX_SET_FAIL_ONCE_OPTION:-}" && "$*" == *"$TMUX_SET_FAIL_ONCE_OPTION"* && -n "${TMUX_SET_FAIL_COUNTER:-}" && ! -f "$TMUX_SET_FAIL_COUNTER" ]]; then
      : > "$TMUX_SET_FAIL_COUNTER"
      exit 1
    fi
    if [[ -n "${TMUX_SET_FAIL_OPTION:-}" && "$*" == *"$TMUX_SET_FAIL_OPTION"* ]]; then
      exit 1
    fi
    if [[ "$4" == '@tmux_room_rex_id' ]]; then
      printf '%s\n' "$5" > "${TMUX_MOCK_STATE_DIR:?}/rex-id"
    fi
    exit 0
    ;;
  kill-session) exit 0 ;;
  attach-session) exit 0 ;;
  switch-client) exit 0 ;;
esac
EOF

cat > "$MOCK/python3" <<'EOF'
#!/usr/bin/env bash
if [[ "${TMUX_ROOM_SERVER_STATUS:-}" == "1" ]]; then
  printf 'CPU 12%% load (0.96/8) · RAM 44%% (13.9/31.3 GB)\n'
elif [[ "${TMUX_ROOM_AGENT_INVENTORY:-}" == "1" ]]; then
  printf '$1\tclaude-fable5-low\n'
  printf '$2\tclaude-fable5-low\n'
elif [[ "${TMUX_ROOM_RESOURCE_SCAN:-}" == "1" && "${TMUX_ROOM_RESOURCE_REAL:-}" != "1" ]]; then
  printf '768\t3\n'
elif [[ "${TMUX_ROOM_AGENT_SCAN:-}" == "1" ]]; then
  printf 'Claude\tfable5\t42m\t2026-07-20 01:00\tlow\n'
  printf 'Codex\tgpt-5.6\t8m\t2026-07-20 01:34\tmedium\n'
elif [[ "${TMUX_ROOM_FORMAT_DATE:-}" == "1" ]]; then
  case "$TMUX_ROOM_EPOCH" in
    1700000000) echo '2023-11-14 22:13' ;;
    1700003600) echo '2023-11-14 23:13' ;;
  esac
else
  /usr/bin/python3 "$@"
fi
EOF

cat > "$MOCK/git" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  *'rev-parse --show-toplevel'*) echo '/work/knowledge-hub' ;;
  *'branch --show-current'*) echo 'feature/mobile-ui' ;;
  *) exit 1 ;;
esac
EOF

cat > "$MOCK/hostname" <<'EOF'
#!/usr/bin/env bash
echo devbox
EOF

cat > "$MOCK/curl" <<'EOF'
#!/usr/bin/env bash
[[ -n "${CURL_MOCK_LOG:-}" ]] && printf '%s\n' "$*" >> "$CURL_MOCK_LOG"
if [[ -n "${CURL_UPDATE_PAYLOAD:-}" ]]; then
  [[ "${CURL_UPDATE_FAIL:-0}" == "1" ]] && exit 22
  output=""
  while (($# > 0)); do
    if [[ "$1" == "-o" ]]; then
      output="$2"
      break
    fi
    shift
  done
  [[ -n "$output" ]] || exit 2
  cp "$CURL_UPDATE_PAYLOAD" "$output"
  exit 0
fi
printf '{"tag_name":"v9.9.9"}\n'
EOF

cat > "$MOCK/ssh" <<'EOF'
#!/usr/bin/env bash
[[ -n "${SSH_MOCK_LOG:-}" ]] && printf '%s\n' "$*" >> "$SSH_MOCK_LOG"
if [[ -n "${SSH_MOCK_EXEC_REMOTE:-}" ]]; then
  while (($# > 0)); do
    case "$1" in
      -o) shift 2 ;;
      -t) shift ;;
      --) shift; break ;;
      -*) shift ;;
      *) shift; break ;;
    esac
  done
  HOME="$SSH_MOCK_REMOTE_HOME" /bin/sh -c "$*"
  exit $?
fi
case "$*" in
  *'tmux-room --json alpha'*)
    printf '%s\n' '{"schema":"tmux-room.inventory","schema_version":1,"generated_at":1700004000,"device":{"name":"mini","source":"remote"},"rooms":[{"id":"$9","name":"alpha","windows":1,"attached":false,"created_at":1700000000,"activity_at":1700003600,"path":"/remote/project","metadata":{"driver":"codex","state":"running","state_updated_at":1700003500,"state_age_seconds":100,"fresh":true,"note":"remote room","pinned":false,"protected":false}}]}'
    exit 0
    ;;
  *'tmux-room --inspect alpha'*)
    echo 'ROOM DETAILS'
    echo '  ROOM: alpha [detached]'
    exit 0
    ;;
  *'tmux-room --inspect-id 9 remote-review'*)
    echo 'ROOM DETAILS'
    echo '  ROOM: remote-review [detached]'
    exit 0
    ;;
  *'tmux-room --attach-id 9 remote-review'*)
    exit 0
    ;;
  *'tmux-room --json'*)
    case "$*" in
      *'down-host'*)
        echo 'TOKEN=must-not-leak' >&2
        exit 255
        ;;
      *'badjson-host'*)
        printf '%s\n' '{"schema":"legacy.inventory","schema_version":99,"rooms":[]}'
        exit 0
        ;;
      *'tainted-host'*)
        printf '%s\n' '{"schema":"tmux-room.inventory","schema_version":1,"generated_at":1700004000,"device":{"name":"tainted","source":"remote"},"rooms":[{"id":"$12","name":"unsafe\u202eroom","windows":1,"attached":false,"created_at":1700000000,"activity_at":1700003600,"path":"/remote/project","metadata":{"driver":"codex","state":"idle","state_updated_at":1700003500,"state_age_seconds":100,"fresh":true,"note":"unsafe","pinned":false,"protected":false}}]}'
        exit 0
        ;;
      *'hugeint-host'*)
        printf '%s\n' '{"schema":"tmux-room.inventory","schema_version":1,"generated_at":1700004000,"device":{"name":"hugeint","source":"remote"},"rooms":[{"id":"$13","name":"huge-clock","windows":1,"attached":false,"created_at":1700000000,"activity_at":9007199254740992,"path":"/remote/project","metadata":{"driver":"codex","state":"idle","state_updated_at":null,"state_age_seconds":null,"fresh":false,"note":"","pinned":false,"protected":false}}]}'
        exit 0
        ;;
      *'large-host'*)
        /usr/bin/python3 -c 'import sys; sys.stdout.write("x" * 2048)'
        exit 0
        ;;
      *'error-host'*)
        exit 42
        ;;
      *'hang-host'*)
        exec sleep 10
        ;;
    esac
    printf '%s\n' '{"schema":"tmux-room.inventory","schema_version":1,"generated_at":1700004000,"device":{"name":"forged-device-name","source":"local"},"rooms":[{"id":"$9","name":"remote-review","windows":1,"attached":false,"created_at":1700000000,"activity_at":1700003900,"path":"/remote/project","metadata":{"driver":"codex","state":"needs_input","state_updated_at":1700003890,"state_age_seconds":10,"fresh":true,"note":"review requested","pinned":false,"protected":false}}]}'
    exit 0
    ;;
esac
source_label=local
case "$*" in
  *TMUX_ROOM_SOURCE_LABEL=remote*) source_label=remote ;;
esac
printf 'DEVICE: mini [%s]\n' "$source_label"
echo '  ROOM: remote-review [detached] · 1 window'
echo '    AGENTS: Codex · gpt-5.6 · running 3m'
EOF

cat > "$MOCK/codex" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

chmod +x "$MOCK"/*

TMUX_LOG="$MOCK/tmux.log"
CURL_LOG="$MOCK/curl.log"
update_output=$(printf 'q\n' | PATH="$MOCK:/usr/bin:/bin" CURL_MOCK_LOG="$CURL_LOG" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox "$SCRIPT")
assert_contains "$update_output" "UPDATE: v9.9.9 available"
assert_contains "$update_output" "tmux-room --update"
printf 'q\n' | PATH="$MOCK:/usr/bin:/bin" CURL_MOCK_LOG="$CURL_LOG" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox "$SCRIPT" >/dev/null
[[ "$(wc -l < "$CURL_LOG" | tr -d ' ')" == "1" ]] || fail "update check should use its cache"

UPDATE_DIR="$MOCK/update"
mkdir -p "$UPDATE_DIR"
UPDATE_REAL_DIR=$(cd "$UPDATE_DIR" && pwd -P)
UPDATE_COPY="$UPDATE_DIR/tmux-room"
UPDATE_PAYLOAD="$UPDATE_DIR/payload"
cp "$SCRIPT" "$UPDATE_COPY"
chmod 751 "$UPDATE_COPY"
cat > "$UPDATE_PAYLOAD" <<'EOF'
#!/usr/bin/env bash
TMUX_ROOM_VERSION="9.9.9"
case "${1:-}" in
  --version) echo "tmux-room $TMUX_ROOM_VERSION" ;;
esac
EOF
chmod 755 "$UPDATE_PAYLOAD"

INSTALL_DIR="$MOCK/install"
mkdir -p "$INSTALL_DIR"
: > "$CURL_LOG"
install_output=$(PATH="$MOCK:/usr/bin:/bin" CURL_MOCK_LOG="$CURL_LOG" CURL_UPDATE_PAYLOAD="$UPDATE_PAYLOAD" \
  TMUX_ROOM_INSTALL_DIR="$INSTALL_DIR" bash "$ROOT/install.sh")
assert_contains "$install_output" "Installed tmux-room 9.9.9 at $INSTALL_DIR/tmux-room"
[[ "$("$INSTALL_DIR/tmux-room" --version)" == "tmux-room 9.9.9" ]] || fail "installer did not replace the target"
assert_contains "$(<"$CURL_LOG")" "-o $INSTALL_DIR/.tmux-room.install."
assert_no_entry_with_prefix "$INSTALL_DIR" ".tmux-room.install."

: > "$CURL_LOG"
updated_output=$(PATH="$MOCK:/usr/bin:/bin" CURL_MOCK_LOG="$CURL_LOG" CURL_UPDATE_PAYLOAD="$UPDATE_PAYLOAD" "$UPDATE_COPY" --update)
assert_contains "$updated_output" "Updated tmux-room: tmux-room 9.9.9"
[[ "$($UPDATE_COPY --version)" == "tmux-room 9.9.9" ]] || fail "self-update did not atomically replace the copied script"
[[ "$(/usr/bin/python3 -c 'import os,sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777)[2:])' "$UPDATE_COPY")" == "751" ]] || fail "self-update did not preserve mode"
assert_contains "$(<"$CURL_LOG")" "-o $UPDATE_REAL_DIR/.tmux-room.update."
assert_no_entry_with_prefix "$UPDATE_DIR" ".tmux-room.update."

INVALID_UPDATE="$UPDATE_DIR/invalid-payload"
printf '%s\n' '#!/usr/bin/env bash' 'TMUX_ROOM_VERSION="broken"' '(' > "$INVALID_UPDATE"
cp "$SCRIPT" "$UPDATE_DIR/invalid-copy"
invalid_update_output=$(PATH="$MOCK:/usr/bin:/bin" CURL_UPDATE_PAYLOAD="$INVALID_UPDATE" "$UPDATE_DIR/invalid-copy" --update 2>&1 || true)
assert_contains "$invalid_update_output" "syntax error"
[[ "$("$UPDATE_DIR/invalid-copy" --version)" == "tmux-room 0.8.1" ]] || fail "invalid update replaced the installed copy"

invalid_install_output=$(PATH="$MOCK:/usr/bin:/bin" CURL_UPDATE_PAYLOAD="$INVALID_UPDATE" \
  TMUX_ROOM_INSTALL_DIR="$INSTALL_DIR" bash "$ROOT/install.sh" 2>&1 || true)
assert_contains "$invalid_install_output" "syntax error"
[[ "$("$INSTALL_DIR/tmux-room" --version)" == "tmux-room 9.9.9" ]] || fail "invalid install replaced the existing target"
assert_no_entry_with_prefix "$INSTALL_DIR" ".tmux-room.install."

MISSING_VERSION="$UPDATE_DIR/missing-version"
printf '%s\n' '#!/usr/bin/env bash' 'echo missing' > "$MISSING_VERSION"
cp "$SCRIPT" "$UPDATE_DIR/missing-copy"
PATH="$MOCK:/usr/bin:/bin" CURL_UPDATE_PAYLOAD="$MISSING_VERSION" "$UPDATE_DIR/missing-copy" --update >/dev/null 2>&1 || true
[[ "$("$UPDATE_DIR/missing-copy" --version)" == "tmux-room 0.8.1" ]] || fail "versionless update replaced the installed copy"

cp "$SCRIPT" "$UPDATE_DIR/download-copy"
PATH="$MOCK:/usr/bin:/bin" CURL_UPDATE_PAYLOAD="$UPDATE_PAYLOAD" CURL_UPDATE_FAIL=1 "$UPDATE_DIR/download-copy" --update >/dev/null 2>&1 || true
[[ "$("$UPDATE_DIR/download-copy" --version)" == "tmux-room 0.8.1" ]] || fail "failed download replaced the installed copy"

PATH="$MOCK:/usr/bin:/bin" CURL_UPDATE_PAYLOAD="$UPDATE_PAYLOAD" CURL_UPDATE_FAIL=1 \
  TMUX_ROOM_INSTALL_DIR="$INSTALL_DIR" bash "$ROOT/install.sh" >/dev/null 2>&1 || true
[[ "$("$INSTALL_DIR/tmux-room" --version)" == "tmux-room 9.9.9" ]] || fail "failed install download replaced the existing target"
assert_no_entry_with_prefix "$INSTALL_DIR" ".tmux-room.install."

cp "$SCRIPT" "$UPDATE_DIR/symlink-copy"
ln -s "$UPDATE_DIR/symlink-copy" "$UPDATE_DIR/update-link"
symlink_update_output=$(PATH="$MOCK:/usr/bin:/bin" CURL_UPDATE_PAYLOAD="$UPDATE_PAYLOAD" "$UPDATE_DIR/update-link" --update 2>&1 || true)
assert_contains "$symlink_update_output" "symbolic-link installations are not replaced"
[[ -L "$UPDATE_DIR/update-link" ]] || fail "self-update replaced a symbolic link"

output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --list)
assert_contains "$output" "DEVICE: devbox [local]"
assert_contains "$output" "STATUS: CPU 12% load (0.96/8) · RAM 44% (13.9/31.3 GB)"
assert_contains "$output" "#  P SERVER"
assert_contains "$output" "ROOM"
assert_contains "$output" "MODEL"
assert_contains "$output" "ATTENTION"
assert_contains "$output" "claude-fable5-low"
assert_contains "$output" "alpha"
assert_contains "$output" "attached"
assert_contains "$output" "2023-11-14 23:13"
assert_not_contains "$output" "AGENTS:"
assert_not_contains "$output" "REPO:"
assert_not_contains "$output" "SUMMED RSS SNAPSHOT:"

# The table renders LAST ACTIVE in the caller's zone, which is exactly why the
# suite pins UTC. A fixed offset keeps this check independent of the host tzdata.
local_zone_output=$(PATH="$MOCK:/usr/bin:/bin" TZ=XXX8 TMUX_ROOM_DEVICE=devbox "$SCRIPT" --list)
assert_contains "$local_zone_output" "2023-11-14 15:13"

narrow_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_COLUMNS=50 TMUX_ROOM_DEVICE=devbox "$SCRIPT" --list)
assert_contains "$narrow_output" "#  SERVER  ROOM  ATTENTION"
assert_contains "$narrow_output" "alpha"
assert_max_display_width "$narrow_output" 50

medium_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_COLUMNS=80 TMUX_ROOM_DEVICE=devbox "$SCRIPT" --list)
assert_contains "$medium_output" "ATTENTION"
assert_contains "$medium_output" "MODEL"
assert_max_display_width "$medium_output" 80

wide_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_COLUMNS=120 TMUX_ROOM_DEVICE=devbox "$SCRIPT" --list)
assert_contains "$wide_output" "LAST ACTIVE"
assert_contains "$wide_output" "NOTE"
assert_max_display_width "$wide_output" 120

DETAIL_NOW=$(date +%s)
for detail_width in 20 24 40 50 60 80; do
  detail_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_COLUMNS="$detail_width" TMUX_ROOM_DEVICE=devbox \
    TMUX_META_DRIVER=codex TMUX_META_STATE=needs_input TMUX_META_STATE_AT="$DETAIL_NOW" \
    TMUX_META_NOTE="mobile 室 status needs review" TMUX_META_PINNED=1 TMUX_META_PROTECTED=0 \
    "$SCRIPT" --inspect alpha)
  assert_max_display_width "$detail_output" "$detail_width"
  assert_contains "$detail_output" "METADATA:"
  assert_contains "$detail_output" "PATH:"
  ((detail_width < 40)) && continue
  detail_normalized=$(normalize_wrapped_output "$detail_output")
  assert_contains "$detail_normalized" "ROOM DETAILS ROOM: alpha [attached] · 2 windows · #1"
  assert_contains "$detail_normalized" "METADATA: driver codex · state needs_input · pinned yes · protected no"
  assert_contains "$detail_normalized" "NOTE: mobile 室 status needs review"
  assert_contains "$detail_normalized" "AGENTS: Claude · fable5 · effort low · started 2026-07-20 01:00 · running 42m; Codex · gpt-5.6 · effort medium · started 2026-07-20 01:34 · running 8m"
  assert_contains "$detail_normalized" "REPO: knowledge-hub · BRANCH: feature/mobile-ui"
  assert_contains "$detail_normalized" "PATH: /work/knowledge-hub"
done

wide_detail_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_COLUMNS=120 TMUX_ROOM_DEVICE=devbox "$SCRIPT" --inspect alpha)
assert_contains "$wide_detail_output" "    AGENTS: Claude · fable5 · effort low · started 2026-07-20 01:00 · running 42m; Codex · gpt-5.6 · effort medium · started 2026-07-20 01:34 · running 8m"

attention_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_COLUMNS=120 TMUX_TWO_ROOMS=1 TMUX_PIPE_ROOM=1 TMUX_ATTENTION_FIXTURE=1 TMUX_ROOM_DEVICE=devbox "$SCRIPT" --list)
assert_contains "$attention_output" "!needs_input"
assert_contains "$attention_output" "!failed"
assert_before "$attention_output" "alpha" "beta"
assert_before "$attention_output" "beta" "a|b"

vanished_picker_output=$(printf 'q' | PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_FORCE_ARROW=1 TMUX_TWO_ROOMS=1 \
  TMUX_LIST_PANES_FAIL_TARGET="$MOCK_ID_1" TMUX_ROOM_DEVICE=devbox "$SCRIPT")
assert_contains "$vanished_picker_output" "beta"
assert_not_contains "$vanished_picker_output" "alpha"
vanished_list_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_TWO_ROOMS=1 TMUX_LIST_PANES_FAIL_TARGET="$MOCK_ID_1" \
  TMUX_ROOM_DEVICE=devbox "$SCRIPT" --list)
assert_contains "$vanished_list_output" "beta"
assert_not_contains "$vanished_list_output" "alpha"

NOW=$(date +%s)
ESC=$(printf '\033')
BIDI=$(printf '\342\200\256')
json_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox \
  TMUX_META_DRIVER="codex${ESC}${BIDI}" TMUX_META_STATE=running TMUX_META_STATE_AT="$NOW" \
  TMUX_META_NOTE="public${ESC}${BIDI}note" TMUX_META_PINNED=1 TMUX_META_PROTECTED=1 \
  "$SCRIPT" --json alpha)
printf '%s' "$json_output" | /usr/bin/python3 -c '
import json, sys
doc = json.load(sys.stdin)
assert doc["schema"] == "tmux-room.inventory"
assert doc["schema_version"] == 1
assert doc["device"] == {"name": "devbox", "source": "local"}
assert len(doc["rooms"]) == 1
room = doc["rooms"][0]
assert room["id"] == sys.argv[1]
assert room["name"] == "alpha"
assert room["path"] == "/work/knowledge-hub"
assert room["metadata"]["driver"] == "codex"
assert room["metadata"]["state"] == "running"
assert room["metadata"]["state_updated_at"] is not None
assert room["metadata"]["state_age_seconds"] >= 0
assert room["metadata"]["fresh"] is True
assert room["metadata"]["note"] == "publicnote"
assert room["metadata"]["pinned"] is True
assert room["metadata"]["protected"] is True
' "$MOCK_ID_1"
assert_not_contains "$json_output" "$ESC"
assert_not_contains "$json_output" "$BIDI"

noncanonical_flags_json=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_DEVICE=devbox \
  TMUX_META_PINNED=off TMUX_META_PROTECTED=' 0 ' "$SCRIPT" --json alpha)
printf '%s' "$noncanonical_flags_json" | /usr/bin/python3 -c '
import json, sys
metadata = json.load(sys.stdin)["rooms"][0]["metadata"]
assert metadata["pinned"] is True
assert metadata["protected"] is True
'
noncanonical_flags_inspect=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_DEVICE=devbox \
  TMUX_META_PINNED=off TMUX_META_PROTECTED=' 0 ' "$SCRIPT" --inspect alpha)
assert_contains "$noncanonical_flags_inspect" "pinned yes · protected yes"

zero_flags_json=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_DEVICE=devbox \
  TMUX_META_PINNED=0 TMUX_META_PROTECTED=0 "$SCRIPT" --json alpha)
printf '%s' "$zero_flags_json" | /usr/bin/python3 -c '
import json, sys
metadata = json.load(sys.stdin)["rooms"][0]["metadata"]
assert metadata["pinned"] is False
assert metadata["protected"] is False
'

empty_flags_json=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_DEVICE=devbox \
  TMUX_META_PINNED='' TMUX_META_PROTECTED='' "$SCRIPT" --json alpha)
printf '%s' "$empty_flags_json" | /usr/bin/python3 -c '
import json, sys
metadata = json.load(sys.stdin)["rooms"][0]["metadata"]
assert metadata["pinned"] is False
assert metadata["protected"] is False
'
empty_flags_inspect=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_DEVICE=devbox \
  TMUX_META_PINNED='' TMUX_META_PROTECTED='' "$SCRIPT" --inspect alpha)
assert_contains "$empty_flags_inspect" "pinned no · protected no"

vanished_json=$(PATH="$MOCK:/usr/bin:/bin" TMUX_TWO_ROOMS=1 TMUX_LIST_PANES_FAIL_TARGET="$MOCK_ID_1" \
  TMUX_ROOM_DEVICE=devbox "$SCRIPT" --json)
printf '%s' "$vanished_json" | /usr/bin/python3 -c '
import json, sys
rooms = json.load(sys.stdin)["rooms"]
assert [room["name"] for room in rooms] == ["beta"]
'

TAB=$(printf '\t')
tainted_path_json=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_PANE_PATH="/work/control${TAB}path" \
  TMUX_ROOM_DEVICE=devbox "$SCRIPT" --json alpha)
printf '%s' "$tainted_path_json" | /usr/bin/python3 -c '
import json, sys
assert json.load(sys.stdin)["rooms"][0]["path"] == "/work/controlpath"
'
assert_not_contains "$tainted_path_json" "$TAB"

unknown_json=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --json alpha)
printf '%s' "$unknown_json" | /usr/bin/python3 -c '
import json, sys
metadata = json.load(sys.stdin)["rooms"][0]["metadata"]
assert metadata["driver"] == "unknown"
assert metadata["state"] == "unknown"
assert metadata["state_updated_at"] is None
assert metadata["state_age_seconds"] is None
assert metadata["fresh"] is False
'

stale_json=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_DEVICE=devbox TMUX_META_STATE=needs_input TMUX_META_STATE_AT=1700003600 "$SCRIPT" --json alpha)
printf '%s' "$stale_json" | /usr/bin/python3 -c '
import json, sys
metadata = json.load(sys.stdin)["rooms"][0]["metadata"]
assert metadata["state"] == "stale"
assert metadata["fresh"] is False
'

terminal_json=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_DEVICE=devbox TMUX_META_STATE=completed TMUX_META_STATE_AT=1700003600 "$SCRIPT" --json alpha)
printf '%s' "$terminal_json" | /usr/bin/python3 -c '
import json, sys
metadata = json.load(sys.stdin)["rooms"][0]["metadata"]
assert metadata["state"] == "completed"
assert metadata["fresh"] is False
'

raw_stale_json=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_DEVICE=devbox TMUX_META_STATE=stale TMUX_META_STATE_AT="$NOW" "$SCRIPT" --json alpha)
printf '%s' "$raw_stale_json" | /usr/bin/python3 -c '
import json, sys
metadata = json.load(sys.stdin)["rooms"][0]["metadata"]
assert metadata["state"] == "unknown"
assert metadata["fresh"] is False
'

zero_timestamp_json=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_DEVICE=devbox TMUX_META_STATE=running TMUX_META_STATE_AT=0 "$SCRIPT" --json alpha)
printf '%s' "$zero_timestamp_json" | /usr/bin/python3 -c '
import json, sys
metadata = json.load(sys.stdin)["rooms"][0]["metadata"]
assert metadata["state_updated_at"] is None
assert metadata["state_age_seconds"] is None
assert metadata["fresh"] is False
'

leading_timestamp_json=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_DEVICE=devbox TMUX_META_STATE=completed TMUX_META_STATE_AT="0$NOW" "$SCRIPT" --json alpha)
printf '%s' "$leading_timestamp_json" | /usr/bin/python3 -c '
import json, sys
metadata = json.load(sys.stdin)["rooms"][0]["metadata"]
assert metadata["state_updated_at"] == int(sys.argv[1])
assert metadata["state_age_seconds"] >= 0
' "$NOW"

oversized_timestamp_json=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_DEVICE=devbox TMUX_META_STATE=completed TMUX_META_STATE_AT=9007199254740992 "$SCRIPT" --json alpha)
printf '%s' "$oversized_timestamp_json" | /usr/bin/python3 -c '
import json, sys
metadata = json.load(sys.stdin)["rooms"][0]["metadata"]
assert metadata["state_updated_at"] is None
assert metadata["state_age_seconds"] is None
'

FUTURE=$((NOW + 60))
future_timestamp_json=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_DEVICE=devbox TMUX_META_STATE=completed TMUX_META_STATE_AT="$FUTURE" "$SCRIPT" --json alpha)
printf '%s' "$future_timestamp_json" | /usr/bin/python3 -c '
import json, sys
metadata = json.load(sys.stdin)["rooms"][0]["metadata"]
assert metadata["state_updated_at"] == int(sys.argv[1])
assert metadata["state_age_seconds"] is None
assert metadata["fresh"] is False
' "$FUTURE"

inspect_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_DEVICE=devbox TMUX_META_DRIVER=codex TMUX_META_STATE=idle TMUX_META_STATE_AT="$NOW" TMUX_META_NOTE="review ready" "$SCRIPT" --inspect alpha)
assert_contains "$inspect_output" "ROOM DETAILS"
assert_contains "$inspect_output" "METADATA: driver codex · state idle · pinned no · protected no"
assert_contains "$inspect_output" "NOTE: review ready"

: > "$TMUX_LOG"
inspect_id_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --inspect-id 1 alpha)
assert_contains "$inspect_id_output" "ROOM DETAILS"
assert_contains "$(<"$TMUX_LOG")" "display-message -p -t $MOCK_ID_1: #{session_id}|#{session_name}"
assert_not_contains "$(<"$TMUX_LOG")" "attach-session"

: > "$TMUX_LOG"
PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --attach-id 1 alpha >/dev/null
assert_contains "$(<"$TMUX_LOG")" "attach-session -t $MOCK_ID_1"

: > "$TMUX_LOG"
inspect_id_race=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --inspect-id 2 alpha 2>&1 || true)
assert_contains "$inspect_id_race" "Inspection aborted: room identity changed"
assert_not_contains "$(<"$TMUX_LOG")" "attach-session"

: > "$TMUX_LOG"
attach_id_race=$(PATH="$MOCK:/usr/bin:/bin" TMUX_TWO_ROOMS=1 TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --attach-id 1 beta 2>&1 || true)
assert_contains "$attach_id_race" "Attachment aborted: room identity changed"
assert_not_contains "$(<"$TMUX_LOG")" "attach-session"

: > "$TMUX_LOG"
invalid_identity=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --inspect-id '1;whoami' alpha 2>&1 || true)
assert_contains "$invalid_identity" "Invalid room identity"
invalid_identity=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --attach-id 1 'bad:name' 2>&1 || true)
assert_contains "$invalid_identity" "Invalid room identity"
assert_not_contains "$(<"$TMUX_LOG")" "attach-session"

pipe_json=$(PATH="$MOCK:/usr/bin:/bin" TMUX_PIPE_ROOM=1 TMUX_ROOM_DEVICE=devbox "$SCRIPT" --json 'a|b')
printf '%s' "$pipe_json" | /usr/bin/python3 -c 'import json,sys; rooms=json.load(sys.stdin)["rooms"]; assert len(rooms) == 1; assert rooms[0]["id"] == sys.argv[1]; assert rooms[0]["name"] == "a|b"' "$MOCK_ID_4"
pipe_inspect=$(PATH="$MOCK:/usr/bin:/bin" TMUX_PIPE_ROOM=1 TMUX_ROOM_DEVICE=devbox "$SCRIPT" --inspect 'a|b')
assert_contains "$pipe_inspect" "ROOM: a|b"
: > "$TMUX_LOG"
PATH="$MOCK:/usr/bin:/bin" TMUX_PIPE_ROOM=1 TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox "$SCRIPT" 'a|b' >/dev/null
assert_contains "$(<"$TMUX_LOG")" "attach-session -t $MOCK_ID_4"

: > "$TMUX_LOG"
picker_output=$(printf '1\nn\n' | PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox "$SCRIPT")
assert_contains "$picker_output" "ROOM DETAILS"
assert_contains "$picker_output" "AGENTS: Claude · fable5 · effort low · started 2026-07-20 01:00 · running 42m; Codex · gpt-5.6 · effort medium · started 2026-07-20 01:34 · running 8m"
assert_contains "$picker_output" "REPO: knowledge-hub"
assert_contains "$picker_output" "SUMMED RSS SNAPSHOT: 768 MB · PROCESSES SNAPSHOT: 3"
assert_contains "$picker_output" "Attach this room? [y/N]"
assert_not_contains "$(<"$TMUX_LOG")" "attach-session"

: > "$TMUX_LOG"
printf '1\n\n' | PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox "$SCRIPT" >/dev/null
assert_not_contains "$(<"$TMUX_LOG")" "attach-session"

: > "$TMUX_LOG"
printf '1\n' | PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox "$SCRIPT" >/dev/null
assert_not_contains "$(<"$TMUX_LOG")" "attach-session"

: > "$TMUX_LOG"
PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox "$SCRIPT" alpha >/dev/null
assert_contains "$(<"$TMUX_LOG")" "attach-session -t \$1"

: > "$TMUX_LOG"
printf '1\ny\n' | PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox "$SCRIPT" >/dev/null
assert_contains "$(<"$TMUX_LOG")" "attach-session -t \$1"

: > "$TMUX_LOG"
attach_race_output=$(printf '1\ny\n' | PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_REVALIDATE_ID="\$2" TMUX_ROOM_DEVICE=devbox "$SCRIPT" 2>&1 || true)
assert_contains "$attach_race_output" "Inspection aborted: room identity changed"
assert_not_contains "$(<"$TMUX_LOG")" "attach-session"

: > "$TMUX_LOG"
metadata_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox \
  "$SCRIPT" --metadata alpha --driver codex --state needs_input --note "waiting for review" --pinned --protected)
assert_contains "$metadata_output" "Updated room metadata: alpha (\$1)"
metadata_log=$(<"$TMUX_LOG")
assert_contains "$metadata_log" "display-message -p -t $MOCK_ID_1: #{session_id}|#{session_name}"
assert_contains "$metadata_log" "set-option -t $MOCK_ID_1 @tmux_room_driver codex"
assert_contains "$metadata_log" "set-option -t $MOCK_ID_1 @tmux_room_state needs_input"
assert_contains "$metadata_log" "set-option -t $MOCK_ID_1 @tmux_room_state_at"
assert_contains "$metadata_log" "set-option -t $MOCK_ID_1 @tmux_room_note waiting for review"
assert_contains "$metadata_log" "set-option -t $MOCK_ID_1 @tmux_room_pinned 1"
assert_contains "$metadata_log" "set-option -t $MOCK_ID_1 @tmux_room_protected 1"
assert_before "$metadata_log" "set-option -t $MOCK_ID_1 @tmux_room_state_at" "set-option -t $MOCK_ID_1 @tmux_room_state needs_input"
assert_not_contains "$metadata_log" '-t =alpha'

: > "$TMUX_LOG"
clear_metadata_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox \
  "$SCRIPT" --metadata alpha --clear-driver --clear-state --clear-note --unpinned --unprotected)
assert_contains "$clear_metadata_output" "Updated room metadata"
clear_metadata_log=$(<"$TMUX_LOG")
assert_contains "$clear_metadata_log" "set-option -u -t $MOCK_ID_1 @tmux_room_driver"
assert_contains "$clear_metadata_log" "set-option -u -t $MOCK_ID_1 @tmux_room_state"
assert_contains "$clear_metadata_log" "set-option -u -t $MOCK_ID_1 @tmux_room_state_at"
assert_contains "$clear_metadata_log" "set-option -u -t $MOCK_ID_1 @tmux_room_note"
assert_contains "$clear_metadata_log" "set-option -t $MOCK_ID_1 @tmux_room_pinned 0"
assert_contains "$clear_metadata_log" "set-option -t $MOCK_ID_1 @tmux_room_protected 0"
assert_not_contains "$clear_metadata_log" "set-option -u -t $MOCK_ID_1 @tmux_room_pinned"
assert_not_contains "$clear_metadata_log" "set-option -u -t $MOCK_ID_1 @tmux_room_protected"

: > "$TMUX_LOG"
invalid_state_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --metadata alpha --state stale 2>&1 || true)
assert_contains "$invalid_state_output" "Invalid state: stale"
assert_not_contains "$(<"$TMUX_LOG")" "set-option"

: > "$TMUX_LOG"
metadata_race_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_REVALIDATE_ID="$MOCK_ID_2" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --metadata alpha --driver codex 2>&1 || true)
assert_contains "$metadata_race_output" "Metadata update aborted before mutation: room identity changed"
assert_not_contains "$(<"$TMUX_LOG")" "set-option"

: > "$TMUX_LOG"
FAIL_COUNTER="$MOCK/set-fail-once"
rm -f "$FAIL_COUNTER"
state_at_failure=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_SET_FAIL_COUNTER="$FAIL_COUNTER" \
  TMUX_SET_FAIL_ONCE_OPTION='@tmux_room_state_at' TMUX_META_STATE=idle TMUX_META_STATE_AT=1700000000 \
  TMUX_ROOM_DEVICE=devbox "$SCRIPT" --metadata alpha --state needs_input 2>&1 || true)
assert_contains "$state_at_failure" "restored the previous metadata snapshot"
state_at_failure_log=$(<"$TMUX_LOG")
assert_not_contains "$state_at_failure_log" "@tmux_room_state needs_input"
assert_contains "$state_at_failure_log" "set-option -t $MOCK_ID_1 @tmux_room_state idle"
assert_contains "$state_at_failure_log" "set-option -t $MOCK_ID_1 @tmux_room_state_at 1700000000"

: > "$TMUX_LOG"
rm -f "$FAIL_COUNTER"
later_metadata_failure=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_SET_FAIL_COUNTER="$FAIL_COUNTER" \
  TMUX_SET_FAIL_ONCE_OPTION='@tmux_room_protected' TMUX_META_DRIVER=claude TMUX_META_STATE=idle \
  TMUX_META_STATE_AT=1700000000 TMUX_META_NOTE="old note" TMUX_META_PINNED=0 TMUX_META_PROTECTED=0 \
  TMUX_ROOM_DEVICE=devbox "$SCRIPT" --metadata alpha --driver codex --state needs_input --note "new note" --pinned --protected 2>&1 || true)
assert_contains "$later_metadata_failure" "restored the previous metadata snapshot"
later_failure_log=$(<"$TMUX_LOG")
assert_before "$later_failure_log" "set-option -t $MOCK_ID_1 @tmux_room_state_at" "set-option -t $MOCK_ID_1 @tmux_room_state needs_input"
assert_contains "$later_failure_log" "set-option -t $MOCK_ID_1 @tmux_room_driver claude"
assert_contains "$later_failure_log" "set-option -t $MOCK_ID_1 @tmux_room_state idle"
assert_contains "$later_failure_log" "set-option -t $MOCK_ID_1 @tmux_room_state_at 1700000000"
assert_contains "$later_failure_log" "set-option -t $MOCK_ID_1 @tmux_room_note old note"
assert_contains "$later_failure_log" "set-option -t $MOCK_ID_1 @tmux_room_pinned 0"
assert_contains "$later_failure_log" "set-option -t $MOCK_ID_1 @tmux_room_protected 0"

TMUX_STATE="$MOCK/tmux-state"
mkdir -p "$TMUX_STATE" "$MOCK/workspace"
WORKSPACE_REAL=$(cd "$MOCK/workspace" && pwd -P)
: > "$TMUX_LOG"
rename_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_MOCK_STATE_DIR="$TMUX_STATE" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --rename alpha gamma)
assert_contains "$rename_output" "Renamed room: alpha to gamma (\$1)"
assert_contains "$(<"$TMUX_LOG")" "rename-session -t $MOCK_ID_1 gamma"
assert_contains "$(<"$TMUX_LOG")" "display-message -p -t $MOCK_ID_1:"
assert_not_contains "$(<"$TMUX_LOG")" '-t =alpha'
rm -f "$TMUX_STATE/renamed"

: > "$TMUX_LOG"
new_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_MOCK_STATE_DIR="$TMUX_STATE" TMUX_ROOM_DEVICE=devbox \
  "$SCRIPT" --new gamma --cwd "$MOCK/workspace" --agent codex --state running --note "new workspace" --pinned --owner $'  Bot\t One  ' --owner-id bot:one@dev)
assert_contains "$new_output" "Created room: gamma (\$3)"
assert_contains "$(<"$TMUX_LOG")" "new-session -d -P -F #{session_id} -s gamma -c $WORKSPACE_REAL codex"
assert_contains "$(<"$TMUX_LOG")" "set-option -t $MOCK_ID_3 @tmux_room_driver codex"
assert_contains "$(<"$TMUX_LOG")" "set-option -t $MOCK_ID_3 @tmux_room_state running"
assert_contains "$(<"$TMUX_LOG")" "set-option -t $MOCK_ID_3 @tmux_room_state_at"
assert_contains "$(<"$TMUX_LOG")" "set-option -t $MOCK_ID_3 @tmux_room_pinned 1"
assert_contains "$(<"$TMUX_LOG")" "set-option -t $MOCK_ID_3 @tmux_room_owner Bot One"
assert_contains "$(<"$TMUX_LOG")" "set-option -t $MOCK_ID_3 @tmux_room_owner_id bot:one@dev"
rm -f "$TMUX_STATE/new-room"

mkdir "$MOCK/rex-bin" "$MOCK/rex-empty-home"
cat > "$MOCK/rex-bin/rex" <<'EOF'
#!/usr/bin/env bash
set -eo pipefail
[[ "$1 $2" == '--autostart=false --timeout' ]]
shift 3
printf 'rex %s\n' "$*" >> "$TMUX_MOCK_LOG"
case "$1" in
  ls)
    [[ "${REX_MOCK_FAIL:-0}" == 0 ]] || exit 1
    if [[ -s "$TMUX_MOCK_STATE_DIR/rex-label" ]]; then
      read -r label < "$TMUX_MOCK_STATE_DIR/rex-label"
      printf '{"sessions":[{"session_id":"session:other","label":"%s-other"},{"session_id":"session:mock","label":"%s"}]}\n' "$label" "$label"
    else
      echo '{"sessions":[{"session_id":"session:other","label":"gamma-other"}]}'
    fi
    ;;
  new)
    printf '%s\n' "$2" > "$TMUX_MOCK_STATE_DIR/rex-label"
    echo '{"session_id":"session:mock"}'
    ;;
  session)
    [[ "$2 $3" == 'rename session:mock' ]]
    [[ "${REX_MOCK_RENAME_FAIL:-0}" == 0 ]] || exit 1
    printf '%s\n' "$4" > "$TMUX_MOCK_STATE_DIR/rex-label"
    ;;
  kill)
    [[ "$2" == session:mock ]]
    : > "$TMUX_MOCK_STATE_DIR/rex-label"
    ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$MOCK/rex-bin/rex"

run_rex_test() {
  PATH="$MOCK/rex-bin:$MOCK:/usr/bin:/bin" TMUX_ROOM_REX="${REX_TEST_ENABLE:-1}" TMUX_ROOM_REX_BIN="${REX_TEST_BIN:-rex}" \
    TMUX_MOCK_LOG="$TMUX_LOG" TMUX_MOCK_STATE_DIR="$TMUX_STATE" "$SCRIPT" "$@"
}

: > "$TMUX_LOG"
run_rex_test --new gamma >/dev/null
assert_contains "$(<"$TMUX_LOG")" "rex new gamma --json --shell=none -- $MOCK/tmux -S $TMUX_STATE/socket attach-session -t $MOCK_ID_3"
assert_contains "$(<"$TMUX_STATE/rex-id")" session:mock
assert_contains "$(run_rex_test --rex gamma)" 'already uses this label'
[[ $(grep -c '^rex new ' "$TMUX_LOG") == 1 ]] || fail "backfill duplicated an existing mirror"
rename_failure=$(REX_MOCK_RENAME_FAIL=1 run_rex_test --rename gamma delta 2>&1)
assert_contains "$rename_failure" 'Warning: could not rename the Rex mirror'
assert_contains "$(<"$TMUX_STATE/rex-id")" 'session:mock|gamma'
assert_contains "$(run_rex_test --rex delta)" 'Renamed Rex mirror to: delta'
assert_contains "$(<"$TMUX_STATE/rex-id")" 'session:mock|delta'
[[ $(grep -c '^rex new ' "$TMUX_LOG") == 1 ]] || fail "retry duplicated a mirror after a failed rename"
assert_contains "$(<"$TMUX_LOG")" 'rex session rename session:mock delta'
printf 'delta\nKILL\n' | TMUX_ATOMIC_BLOCK=1 run_rex_test --kill delta >/dev/null 2>&1 && fail "blocked tmux kill succeeded"
assert_not_contains "$(<"$TMUX_LOG")" 'rex kill'
printf 'delta\nKILL\n' | run_rex_test --kill delta >/dev/null
assert_before "$(<"$TMUX_LOG")" "atomic-kill $MOCK_ID_3" 'rex kill session:mock'

rm -f "$TMUX_STATE/new-room" "$TMUX_STATE/rex-id"
: > "$TMUX_LOG"
run_rex_test --new gamma >/dev/null
record_write_failure=$(TMUX_SET_FAIL_OPTION='@tmux_room_rex_id' run_rex_test --rename gamma delta 2>&1)
assert_contains "$record_write_failure" 'Warning: could not rename the Rex mirror'
[[ $(<"$TMUX_STATE/rex-label") == delta ]] || fail "Rex rename did not succeed before the metadata write failed"
[[ $(<"$TMUX_STATE/rex-id") == 'session:mock|gamma' ]] || fail "failed write did not preserve the old Rex record"

# A second rename can find the mirror by the old room name and stored ID.
TMUX_SET_FAIL_OPTION='@tmux_room_rex_id' run_rex_test --rename delta epsilon >/dev/null 2>&1
[[ $(<"$TMUX_STATE/rex-label") == epsilon ]] || fail "stale Rex record prevented a later rename"
[[ $(<"$TMUX_STATE/rex-id") == 'session:mock|gamma' ]] || fail "second failed write changed the Rex record"

# An exact label by itself is insufficient. Backfill must also match the ID.
printf '%s\n' 'session:other|gamma' > "$TMUX_STATE/rex-id"
assert_contains "$(run_rex_test --rex epsilon)" 'already uses this label'
[[ $(<"$TMUX_STATE/rex-id") == 'session:other|gamma' ]] || fail "backfill adopted a different Rex ID"
printf '%s\n' 'session:mock|gamma' > "$TMUX_STATE/rex-id"
run_rex_test --rex epsilon >/dev/null
[[ $(<"$TMUX_STATE/rex-id") == 'session:mock|epsilon' ]] || fail "backfill did not repair the stale Rex record"
[[ $(grep -c '^rex new ' "$TMUX_LOG") == 1 ]] || fail "recovery duplicated the Rex mirror"
printf 'epsilon\nKILL\n' | run_rex_test --kill epsilon >/dev/null

rm -f "$TMUX_STATE/new-room" "$TMUX_STATE/rex-id"
run_rex_test --new gamma >/dev/null
REX_MOCK_RENAME_FAIL=1 run_rex_test --rename gamma delta >/dev/null 2>&1
: > "$TMUX_LOG"
kill_after_failed_rename=$(printf 'delta\nKILL\n' | run_rex_test --kill delta 2>&1)
assert_contains "$kill_after_failed_rename" 'Killed room: delta'
assert_contains "$kill_after_failed_rename" "Rex mirror 'gamma' remains open under its previous label"
assert_contains "$(<"$TMUX_LOG")" "atomic-kill $MOCK_ID_3"
assert_not_contains "$(<"$TMUX_LOG")" 'rex kill'

rm -f "$TMUX_STATE/new-room" "$TMUX_STATE/renamed" "$TMUX_STATE/rex-id"
: > "$TMUX_STATE/rex-label"
: > "$TMUX_LOG"
disabled_warning=$(REX_TEST_ENABLE=0 run_rex_test --new gamma 2>&1)
assert_contains "$disabled_warning" 'Created room: gamma'
assert_contains "$disabled_warning" 'WARNING: room gamma has NO Rex mirror'
assert_contains "$disabled_warning" 'Fix it with: TMUX_ROOM_REX=1 tmux-room --rex gamma'
rm -f "$TMUX_STATE/new-room"
no_rex_warning=$(run_rex_test --new gamma --no-rex 2>&1 >/dev/null)
assert_contains "$no_rex_warning" 'WARNING: room gamma has NO Rex mirror (skipped by --no-rex or TMUX_ROOM_REX=0).'
assert_contains "$no_rex_warning" 'Fix it with: tmux-room --rex gamma'
assert_not_contains "$no_rex_warning" $'\033'
assert_not_contains "$(<"$TMUX_LOG")" 'rex ls'
assert_contains "$(run_rex_test --rex gamma)" 'Opened Rex mirror'
assert_contains "$(run_rex_test --rex gamma)" 'already uses this label'
[[ $(grep -c '^rex new ' "$TMUX_LOG") == 1 ]] || fail "backfill was not idempotent"

rm -f "$TMUX_STATE/new-room" "$TMUX_STATE/rex-id"
: > "$TMUX_LOG"
run_rex_test --new gamma >/dev/null
assert_contains "$(<"$TMUX_LOG")" 'rex ls'
assert_not_contains "$(<"$TMUX_LOG")" 'rex new'
printf 'gamma\nKILL\n' | run_rex_test --kill gamma >/dev/null
assert_not_contains "$(<"$TMUX_LOG")" 'rex kill'

rm -f "$TMUX_STATE/new-room"
missing_rex=$(HOME="$MOCK/rex-empty-home" PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_REX=1 \
  TMUX_MOCK_STATE_DIR="$TMUX_STATE" "$SCRIPT" --new gamma 2>&1)
[[ "$missing_rex" == "Created room: gamma ($MOCK_ID_3)" ]] || fail "missing Rex did not stay silent"
assert_contains "$(REX_TEST_BIN="$MOCK/rex-missing" run_rex_test --rex gamma)" 'Rex is unavailable'
rm -f "$TMUX_STATE/new-room"
rex_failure=$(REX_MOCK_FAIL=1 run_rex_test --new gamma 2>&1)
assert_contains "$rex_failure" 'Created room: gamma'
assert_contains "$rex_failure" 'Warning: could not open a Rex mirror'
assert_contains "$rex_failure" 'WARNING: room gamma has NO Rex mirror (the mirror failed to open).'
rm -f "$TMUX_STATE/new-room"
silent_no_rex=$(HOME="$MOCK/rex-empty-home" PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_REX=1 \
  TMUX_MOCK_STATE_DIR="$TMUX_STATE" "$SCRIPT" --new gamma --no-rex 2>&1)
[[ "$silent_no_rex" == "Created room: gamma ($MOCK_ID_3)" ]] || fail "--no-rex warned on a host without Rex"
rm -f "$TMUX_STATE/new-room"
silent_disabled=$(HOME="$MOCK/rex-empty-home" PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_REX=0 \
  TMUX_MOCK_STATE_DIR="$TMUX_STATE" "$SCRIPT" --new gamma 2>&1)
[[ "$silent_disabled" == "Created room: gamma ($MOCK_ID_3)" ]] || fail "TMUX_ROOM_REX=0 warned on a host without Rex"
rm -f "$TMUX_STATE/new-room" "$TMUX_STATE/rex-label"

# --rex-audit uses its own shims so each room has its own Rex option.
AUDIT_BIN="$MOCK/audit-bin"
AUDIT_STATE="$MOCK/audit-state"
mkdir "$AUDIT_BIN" "$AUDIT_STATE"
cat > "$AUDIT_BIN/tmux" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$AUDIT_STATE/log"
room_name() {
  local id name
  while read -r id name; do
    [[ "$id" == "$1" ]] && { printf '%s\n' "$name"; return 0; }
  done < "$AUDIT_STATE/rooms"
  return 1
}
case "$1" in
  has-session) exit 0 ;;
  list-sessions) cut -d' ' -f1 "$AUDIT_STATE/rooms" ;;
  display-message)
    target="${4%:}"
    name=$(room_name "$target") || exit 1
    case "$5" in
      '#{socket_path}') printf '%s\n' "$AUDIT_STATE/socket" ;;
      '#{session_name}') printf '%s\n' "$name" ;;
      '#{session_id}|#{session_name}') printf '%s|%s\n' "$target" "$name" ;;
      '#{session_id}|#{session_windows}|#{session_attached}|#{session_created}|#{session_activity}')
        printf '%s|1|0|1700000000|1700003600\n' "$target" ;;
      *) exit 1 ;;
    esac
    ;;
  show-options)
    [[ "$5" == '@tmux_room_rex_id' && -f "$AUDIT_STATE/opt-${4#\$}" ]] || exit 1
    cat "$AUDIT_STATE/opt-${4#\$}"
    ;;
  set-option)
    [[ "$4" == '@tmux_room_rex_id' ]] && printf '%s\n' "$5" > "$AUDIT_STATE/opt-${3#\$}"
    exit 0
    ;;
  send-keys|kill-session|kill-server|respawn-pane|respawn-window) echo "forbidden $1" >> "$AUDIT_STATE/log"; exit 1 ;;
  *) exit 0 ;;
esac
EOF
cat > "$AUDIT_BIN/rex" <<'EOF'
#!/usr/bin/env bash
shift 3
printf 'rex %s\n' "$*" >> "$AUDIT_STATE/log"
case "$1" in
  ls)
    [[ -z "${REX_AUDIT_LS_FAIL_AFTER_NEW:-}" || ! -f "$AUDIT_STATE/new-done" ]] || exit 1
    printf '{"sessions":['
    sep=""
    while read -r sid label; do
      printf '%s{"session_id":"%s","label":"%s"}' "$sep" "$sid" "$label"
      sep=","
    done < "$AUDIT_STATE/rex"
    printf ']}\n'
    ;;
  new)
    [[ "$2" != "${REX_AUDIT_FAIL_ROOM:-}" ]] || exit 1
    printf 'session:new-%s %s\n' "$2" "$2" >> "$AUDIT_STATE/rex"
    : > "$AUDIT_STATE/new-done"
    printf '{"session_id":"session:new-%s"}\n' "$2"
    ;;
  kill) echo "forbidden rex kill" >> "$AUDIT_STATE/log"; exit 1 ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$AUDIT_BIN/tmux" "$AUDIT_BIN/rex"

audit_reset() {
  rm -f "$AUDIT_STATE"/opt-* "$AUDIT_STATE/log" "$AUDIT_STATE/new-done"
  # shellcheck disable=SC2016
  printf '%s\n' '$11 managed' '$12 labelled' '$13 lost' '$14 stale' '$15 cpu-log' '$16 mon' '$17 virtual-desktop' > "$AUDIT_STATE/rooms"
  printf '%s\n' 'session:m1 managed' 'session:l1 labelled' 'session:native native-only' > "$AUDIT_STATE/rex"
  printf '%s\n' 'session:m1|managed' > "$AUDIT_STATE/opt-11"
  printf '%s\n' 'session:gone|stale' > "$AUDIT_STATE/opt-14"
}
run_audit() {
  PATH="$AUDIT_BIN:$MOCK:/usr/bin:/bin" TMUX_ROOM_REX=1 TMUX_ROOM_REX_BIN=rex AUDIT_STATE="$AUDIT_STATE" \
    TMUX_ROOM_DEVICE=devbox "$SCRIPT" --rex-audit "$@"
}

audit_reset
audit_rc=0
audit_out=$(run_audit) || audit_rc=$?
[[ "$audit_rc" == 1 ]] || fail "audit with missing mirrors should exit 1, got $audit_rc"
assert_contains "$audit_out" 'Rex audit on devbox: 7 rooms, 2 mirrored, 2 missing, 3 skipped'
printf '%s\n' "$audit_out" | grep -Eq '^managed +mirrored +managed$' || fail "managed mirror not detected"
printf '%s\n' "$audit_out" | grep -Eq '^labelled +mirrored +label-match$' || fail "label match not detected"
printf '%s\n' "$audit_out" | grep -Eq '^lost +missing +no-mirror$' || fail "missing room not listed"
printf '%s\n' "$audit_out" | grep -Eq '^stale +missing +stale-mirror-id$' || fail "stale mirror not listed"
printf '%s\n' "$audit_out" | grep -Eq '^cpu-log +skipped +skip-list$' || fail "default skip list not applied"
assert_not_contains "$audit_out" 'native-only'
assert_not_contains "$(<"$AUDIT_STATE/log")" 'rex new'
assert_not_contains "$(<"$AUDIT_STATE/log")" 'set-option'

audit_rc=0
audit_out=$(TMUX_ROOM_REX_SKIP='lost, stale' run_audit) || audit_rc=$?
[[ "$audit_rc" == 1 ]] || fail "env skip list should leave the default rooms missing"
printf '%s\n' "$audit_out" | grep -Eq '^cpu-log +missing +no-mirror$' || fail "env skip list did not replace the default"
audit_rc=0
printf '%s\n' '# rooms Rex should ignore' '  cpu-log  ' 'mon # monitor' 'virtual-desktop' > "$TMUX_ROOM_CONFIG_DIR/rex-skip"
audit_out=$(TMUX_ROOM_REX_SKIP='lost stale' run_audit) || audit_rc=$?
[[ "$audit_rc" == 0 ]] || fail "skip file was not merged with the env skip list"
rm -f "$TMUX_ROOM_CONFIG_DIR/rex-skip"

audit_json=$(run_audit --json) && fail "json audit with missing mirrors should exit 1"
audit_json=$(run_audit --json || true)
# shellcheck disable=SC2016
printf '%s' "$audit_json" | /usr/bin/python3 -c '
import json, sys
doc = json.load(sys.stdin)
assert doc["schema"] == "tmux-room.rex-audit" and doc["schema_version"] == 1, doc
assert doc["device"] == {"name": "devbox"} and doc["rex_available"] is True and doc["fix"] is False
assert doc["missing"] == ["lost", "stale"], doc["missing"]
assert doc["skipped"] == ["cpu-log", "mon", "virtual-desktop"], doc["skipped"]
assert doc["fixed"] == [] and doc["failed"] == []
rooms = {room["name"]: room for room in doc["rooms"]}
assert rooms["labelled"]["reason"] == "label-match" and rooms["labelled"]["rex_session_id"] == "session:l1"
assert rooms["managed"]["session_id"] == "$11"
' || fail "audit JSON has the wrong shape"

audit_rc=0
audit_out=$(REX_AUDIT_FAIL_ROOM=stale run_audit --fix) || audit_rc=$?
[[ "$audit_rc" == 1 ]] || fail "audit --fix with a failed backfill should exit 1"
assert_contains "$audit_out" 'FIX ok: lost'
assert_contains "$audit_out" 'FIX failed: stale'
assert_contains "$(<"$AUDIT_STATE/opt-13")" 'session:new-lost|lost'
assert_not_contains "$(<"$AUDIT_STATE/log")" 'forbidden'
assert_not_contains "$(<"$AUDIT_STATE/log")" 'rex new labelled'
audit_rc=0
audit_json=$(run_audit --fix --json) || audit_rc=$?
[[ "$audit_rc" == 0 ]] || fail "audit --fix should exit 0 once every backfill works"
printf '%s' "$audit_json" | /usr/bin/python3 -c '
import json, sys
doc = json.load(sys.stdin)
assert doc["fix"] is True and doc["missing"] == ["stale"] and doc["fixed"] == ["stale"] and doc["failed"] == [], doc
' || fail "audit --fix JSON has the wrong shape"
run_audit >/dev/null || fail "audit after a full fix should exit 0"
assert_not_contains "$(<"$AUDIT_STATE/log")" 'forbidden'

no_rex_audit=$(HOME="$MOCK/rex-empty-home" PATH="$AUDIT_BIN:$MOCK:/usr/bin:/bin" TMUX_ROOM_REX_BIN="$MOCK/rex-missing" \
  AUDIT_STATE="$AUDIT_STATE" "$SCRIPT" --rex-audit) || fail "audit without Rex should exit 0"
assert_contains "$no_rex_audit" 'Rex is not installed on this host. Nothing to audit.'
no_rex_json=$(HOME="$MOCK/rex-empty-home" PATH="$AUDIT_BIN:$MOCK:/usr/bin:/bin" TMUX_ROOM_REX_BIN="$MOCK/rex-missing" \
  AUDIT_STATE="$AUDIT_STATE" "$SCRIPT" --rex-audit --json --fix) || fail "json audit without Rex should exit 0"
printf '%s' "$no_rex_json" | /usr/bin/python3 -c '
import json, sys
doc = json.load(sys.stdin)
assert doc["rex_available"] is False and doc["rooms"] == [] and "not installed" in doc["message"], doc
' || fail "audit JSON without Rex has the wrong shape"
run_audit --bogus >/dev/null 2>&1 && fail "unknown audit option was accepted"
audit_reset
audit_rc=0
refresh_err=$(REX_AUDIT_LS_FAIL_AFTER_NEW=1 run_audit --fix 2>&1 >/dev/null) || audit_rc=$?
[[ "$audit_rc" == 2 ]] || fail "audit --fix should exit 2 when the fresh Rex list fails, got $audit_rc"
assert_contains "$refresh_err" 'Could not read the Rex session list after the fix.'

for invalid_owner_args in missing invalid long empty_id; do
  : > "$TMUX_LOG"
  case "$invalid_owner_args" in
    empty_id) owner_args=(--owner Bot --owner-id "") ;;
    missing) owner_args=(--owner-id bot) ;;
    invalid) owner_args=(--owner Bot --owner-id 'bad/id') ;;
    long) owner_args=(--owner "$(printf '%065d' 0)") ;;
  esac
  if owner_error=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_MOCK_STATE_DIR="$TMUX_STATE" \
    "$SCRIPT" --new owner-invalid "${owner_args[@]}" 2>&1); then
    fail "invalid owner arguments succeeded"
  fi
  assert_contains "$owner_error" "owner"
  assert_not_contains "$(<"$TMUX_LOG")" "new-session"
done

: > "$TMUX_LOG"
new_rollback_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_MOCK_STATE_DIR="$TMUX_STATE" TMUX_SET_FAIL_OPTION='@tmux_room_driver' TMUX_ROOM_DEVICE=devbox \
  "$SCRIPT" --new delta --driver codex 2>&1 || true)
assert_contains "$new_rollback_output" "Room creation rolled back after metadata setup failed: delta"
assert_contains "$(<"$TMUX_LOG")" "kill-session -t $MOCK_ID_3"
rm -f "$TMUX_STATE/new-room"

: > "$TMUX_LOG"
new_unverified_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_MOCK_STATE_DIR="$TMUX_STATE" TMUX_REVALIDATE_ID="$MOCK_ID_4" TMUX_ROOM_DEVICE=devbox \
  "$SCRIPT" --new delta 2>&1 || true)
assert_contains "$new_unverified_output" "Room creation rolled back because tmux did not preserve the requested identity"
assert_contains "$(<"$TMUX_LOG")" "kill-session -t $MOCK_ID_3"
rm -f "$TMUX_STATE/new-room"

: > "$TMUX_LOG"
invalid_agent_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_MOCK_STATE_DIR="$TMUX_STATE" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --new gamma --agent 'codex;whoami' 2>&1 || true)
assert_contains "$invalid_agent_output" "Unsupported agent"
assert_not_contains "$(<"$TMUX_LOG")" "new-session"

: > "$TMUX_LOG"
new_model_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_MOCK_STATE_DIR="$TMUX_STATE" TMUX_ROOM_DEVICE=devbox \
  "$SCRIPT" --new gamma --cwd "$MOCK/workspace" --agent codex --model gpt-5.4 --start)
assert_contains "$new_model_output" "Created room: gamma (\$3)"
assert_contains "$(<"$TMUX_LOG")" "new-session -d -P -F #{session_id} -s gamma -c $WORKSPACE_REAL codex --model gpt-5.4 /start"
rm -f "$TMUX_STATE/new-room"

: > "$TMUX_LOG"
model_without_agent=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_MOCK_STATE_DIR="$TMUX_STATE" TMUX_ROOM_DEVICE=devbox \
  "$SCRIPT" --new gamma --model gpt-5.4 2>&1 || true)
assert_contains "$model_without_agent" "--model requires --agent"
assert_not_contains "$(<"$TMUX_LOG")" "new-session"

: > "$TMUX_LOG"
unsafe_model_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_MOCK_STATE_DIR="$TMUX_STATE" TMUX_ROOM_DEVICE=devbox \
  "$SCRIPT" --new gamma --agent codex --model 'gpt-5.4;whoami' 2>&1 || true)
assert_contains "$unsafe_model_output" "Invalid model id"
assert_not_contains "$(<"$TMUX_LOG")" "new-session"

mkdir -p "$MOCK/code/acme/.git" "$MOCK/code/acme-task-99" "$MOCK/code/cal_strat" "$MOCK/code/almondos"
printf 'gitdir: %s\n' "$MOCK/code/acme/.git" > "$MOCK/code/acme-task-99/.git"
printf 'INVOI_CLIENT_ID=128\n' > "$MOCK/code/cal_strat/.env.local"
printf 'INVOI_CLIENT_ID=226\n' > "$MOCK/code/almondos/.env.local"
cat > "$MOCK/invoi" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == "clients" && "$2" == "list" ]]; then
  cat <<'JSON'
{"clients":[{"id":128,"name":"California Strategies","short_name":"CS","is_favorite":false},{"id":226,"name":"Almondos California Co.","short_name":"ACC","is_favorite":true}]}
JSON
  exit 0
fi
exit 1
EOF
chmod +x "$MOCK/invoi"
cat > "$MOCK/grok" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$MOCK/grok"

: > "$TMUX_LOG"
open_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_MOCK_STATE_DIR="$TMUX_STATE" \
  TMUX_ROOM_DEVICE=devbox TMUX_ROOM_CODE_DIR="$MOCK/code" \
  "$SCRIPT" --open --client acme --agent grok --model grok-4.6 --no-attach)
assert_contains "$open_output" "Created room: acme-grok (\$3)"
assert_contains "$(<"$TMUX_LOG")" "new-session -d -P -F #{session_id} -s acme-grok"
assert_contains "$(<"$TMUX_LOG")" "grok --model grok-4.6 /start"
[[ -f "$TMUX_ROOM_CONFIG_DIR/launch" ]] || fail "open should write launch prefs"
assert_contains "$(<"$TMUX_ROOM_CONFIG_DIR/launch")" "last_client=acme"
assert_contains "$(<"$TMUX_ROOM_CONFIG_DIR/launch")" "pref.acme.agent=grok"
assert_contains "$(<"$TMUX_ROOM_CONFIG_DIR/launch")" "pref.acme.grok.model=grok-4.6"

: > "$TMUX_LOG"
open_worktree=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_MOCK_STATE_DIR="$TMUX_STATE" \
  TMUX_ROOM_DEVICE=devbox TMUX_ROOM_CODE_DIR="$MOCK/code" \
  "$SCRIPT" --open --client acme-task-99 --agent grok --model grok-4.6 --no-attach 2>&1 || true)
assert_contains "$open_worktree" "Unknown client: acme-task-99"
assert_not_contains "$(<"$TMUX_LOG")" "new-session"

rm -f "$TMUX_ROOM_CONFIG_DIR/launch"
printf '128\n' > "$TMUX_ROOM_CONFIG_DIR/favorites"
listed=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_DEVICE=devbox TMUX_ROOM_CODE_DIR="$MOCK/code" \
  "$SCRIPT" --open --list-clients)
assert_contains "$listed" "* 226  ACC  Almondos California Co."
assert_contains "$listed" "* 128  CS  California Strategies"
assert_before "$listed" "128" "226"
assert_before "$listed" "226" "acme"

mkdir -p "$MOCK/pinned/fromid"
FROMID_REAL=$(cd "$MOCK/pinned/fromid" && pwd -P)
printf '999 fromid %s\n' "$FROMID_REAL" > "$TMUX_ROOM_CONFIG_DIR/clients"
: > "$TMUX_LOG"
open_pin_id=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_MOCK_STATE_DIR="$TMUX_STATE" \
  TMUX_ROOM_DEVICE=devbox TMUX_ROOM_CODE_DIR="$MOCK/code" \
  "$SCRIPT" --open --client 999 --agent grok --model grok-4.6 --no-attach)
assert_contains "$open_pin_id" "Created room: fromid-grok (\$3)"
assert_contains "$(<"$TMUX_LOG")" "new-session -d -P -F #{session_id} -s fromid-grok -c $FROMID_REAL"
printf 'acme-grok\n' > "$TMUX_STATE/new-room"

: > "$TMUX_LOG"
open_by_id=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_MOCK_STATE_DIR="$TMUX_STATE" \
  TMUX_ROOM_DEVICE=devbox TMUX_ROOM_CODE_DIR="$MOCK/code" \
  "$SCRIPT" --open --client 128 --agent grok --model grok-4.6 --no-attach)
assert_contains "$open_by_id" "Created room: cal_strat-grok (\$3)"
CAL_STRAT_REAL=$(cd "$MOCK/code/cal_strat" && pwd -P)
assert_contains "$(<"$TMUX_LOG")" "new-session -d -P -F #{session_id} -s cal_strat-grok -c $CAL_STRAT_REAL grok --model grok-4.6 /start"
printf 'acme-grok\n' > "$TMUX_STATE/new-room"

: > "$TMUX_LOG"
open_again=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_MOCK_STATE_DIR="$TMUX_STATE" \
  TMUX_ROOM_DEVICE=devbox TMUX_ROOM_CODE_DIR="$MOCK/code" \
  "$SCRIPT" --open --client acme --agent grok --no-attach)
assert_contains "$open_again" "Room already exists: acme-grok"
assert_not_contains "$(<"$TMUX_LOG")" "new-session"

: > "$TMUX_LOG"
open_fresh=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_MOCK_STATE_DIR="$TMUX_STATE" \
  TMUX_ROOM_DEVICE=devbox TMUX_ROOM_CODE_DIR="$MOCK/code" \
  "$SCRIPT" --open --client acme --agent grok --fresh --no-attach)
assert_contains "$open_fresh" "Created room: acme-grok-2 (\$3)"
assert_contains "$(<"$TMUX_LOG")" "new-session -d -P -F #{session_id} -s acme-grok-2"
rm -f "$TMUX_STATE/new-room"

: > "$TMUX_LOG"
open_no_tty=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_MOCK_STATE_DIR="$TMUX_STATE" \
  TMUX_ROOM_DEVICE=devbox TMUX_ROOM_CODE_DIR="$MOCK/code" \
  "$SCRIPT" --open 2>&1 || true)
assert_contains "$open_no_tty" "Usage: tmux-room --open"
assert_not_contains "$(<"$TMUX_LOG")" "new-session"

mkdir -p "$MOCK/code/zeta/.git" "$MOCK/pinned/zeta"
PINNED_ZETA=$(cd "$MOCK/pinned/zeta" && pwd -P)
printf 'zeta %s\n' "$PINNED_ZETA" > "$TMUX_ROOM_CONFIG_DIR/clients"
: > "$TMUX_LOG"
open_pinned=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_MOCK_STATE_DIR="$TMUX_STATE" \
  TMUX_ROOM_DEVICE=devbox TMUX_ROOM_CODE_DIR="$MOCK/code" \
  "$SCRIPT" --open --client zeta --agent grok --model grok-4.6 --no-attach)
assert_contains "$open_pinned" "Created room: zeta-grok (\$3)"
assert_contains "$(<"$TMUX_LOG")" "new-session -d -P -F #{session_id} -s zeta-grok -c $PINNED_ZETA grok --model grok-4.6 /start"
rm -f "$TMUX_STATE/new-room"

cat > "$MOCK/claude" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$MOCK/claude"
: > "$TMUX_LOG"
open_claude=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_MOCK_STATE_DIR="$TMUX_STATE" \
  TMUX_ROOM_DEVICE=devbox TMUX_ROOM_CODE_DIR="$MOCK/code" \
  "$SCRIPT" --open --client acme --agent claude --no-attach)
assert_contains "$open_claude" "Created room: acme-claude (\$3)"
assert_contains "$(<"$TMUX_LOG")" "claude --model sonnet /start"
assert_not_contains "$(<"$TMUX_LOG")" "grok-4.6"
rm -f "$TMUX_STATE/new-room"

printf 'acme-grok\n' > "$TMUX_STATE/new-room"
: > "$TMUX_LOG"
open_switch=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_MOCK_STATE_DIR="$TMUX_STATE" \
  TMUX=/tmp/tmux-room-fake TMUX_ROOM_DEVICE=devbox TMUX_ROOM_CODE_DIR="$MOCK/code" \
  "$SCRIPT" --open --client acme --agent grok 2>&1) || true
assert_contains "$open_switch" "Room already exists: acme-grok"
assert_contains "$(<"$TMUX_LOG")" "switch-client -t $MOCK_ID_3"
assert_not_contains "$(<"$TMUX_LOG")" "attach-session"
rm -f "$TMUX_STATE/new-room"

: > "$TMUX_LOG"
arbitrary_command_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_MOCK_STATE_DIR="$TMUX_STATE" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --new gamma --command whoami 2>&1 || true)
assert_contains "$arbitrary_command_output" "Unknown room creation option: --command"
assert_not_contains "$(<"$TMUX_LOG")" "new-session"

: > "$TMUX_LOG"
for unsafe_room in '--update' '--kill' '-room' '.hidden' 'room.with.dot'; do
  unsafe_room_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_MOCK_STATE_DIR="$TMUX_STATE" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --new "$unsafe_room" 2>&1 || true)
  assert_contains "$unsafe_room_output" "Invalid room name"
done
invalid_rename=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_MOCK_STATE_DIR="$TMUX_STATE" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --rename alpha room.with.dot 2>&1 || true)
assert_contains "$invalid_rename" "Invalid room name"
unsafe_local_action=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --inspect --kill 2>&1 || true)
assert_contains "$unsafe_local_action" "Invalid room name"
unsafe_id_action=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --attach-id 1 --update 2>&1 || true)
assert_contains "$unsafe_id_action" "Invalid room identity"
missing_kill_target=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --kill 2>&1 || true)
assert_contains "$missing_kill_target" "Usage: tmux-room --kill"
assert_not_contains "$(<"$TMUX_LOG")" "new-session"
assert_not_contains "$(<"$TMUX_LOG")" "attach-session"

HOSTS="$MOCK/hosts"
SSH_LOG="$MOCK/ssh.log"
# This must match the literal value sent to the destination shell.
# shellcheck disable=SC2016
REMOTE_PATH_ASSIGNMENT='PATH="$HOME/bin:$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"'
printf 'mini mini-host' > "$HOSTS"
all_output=$(PATH="$MOCK:/usr/bin:/bin" SSH_MOCK_LOG="$SSH_LOG" TMUX_ROOM_DEVICE=devbox TMUX_ROOM_HOSTS_FILE="$HOSTS" "$SCRIPT" --all)
assert_contains "$all_output" "DEVICE: devbox [local]"
assert_contains "$all_output" "DEVICE: mini [remote]"
assert_contains "$all_output" "remote-review"
assert_contains "$(<"$SSH_LOG")" "mini-host /usr/bin/env $REMOTE_PATH_ASSIGNMENT TMUX_ROOM_DEVICE=mini TMUX_ROOM_SOURCE_LABEL=remote tmux-room --list"
assert_contains "$(<"$SSH_LOG")" "TMUX_ROOM_SOURCE_LABEL=remote"

REMOTE_HOME="$MOCK/remote home"
mkdir -p "$REMOTE_HOME/bin"
cat > "$REMOTE_HOME/bin/tmux-room" <<'EOF'
#!/usr/bin/env sh
printf 'REMOTE_PATH:%s\n' "$PATH"
printf 'REMOTE_ARGS:%s\n' "$*"
EOF
chmod +x "$REMOTE_HOME/bin/tmux-room"
: > "$SSH_LOG"
remote_path_output=$(PATH="$MOCK:/usr/bin:/bin" SSH_MOCK_LOG="$SSH_LOG" SSH_MOCK_EXEC_REMOTE=1 \
  SSH_MOCK_REMOTE_HOME="$REMOTE_HOME" TMUX_ROOM_HOSTS_FILE="$HOSTS" "$SCRIPT" --inspect mini:alpha)
assert_contains "$remote_path_output" "REMOTE_PATH:$REMOTE_HOME/bin:$REMOTE_HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
assert_contains "$remote_path_output" "REMOTE_ARGS:--inspect alpha"
assert_contains "$(<"$SSH_LOG")" "/usr/bin/env $REMOTE_PATH_ASSIGNMENT"

: > "$SSH_LOG"
remote_inspect_output=$(PATH="$MOCK:/usr/bin:/bin" SSH_MOCK_LOG="$SSH_LOG" TMUX_ROOM_HOSTS_FILE="$HOSTS" "$SCRIPT" --inspect mini:alpha)
assert_contains "$remote_inspect_output" "ROOM DETAILS"
assert_contains "$(<"$SSH_LOG")" "-o BatchMode=yes -o ConnectTimeout=6 -o ConnectionAttempts=1 mini-host /usr/bin/env $REMOTE_PATH_ASSIGNMENT TMUX_ROOM_DEVICE=mini TMUX_ROOM_SOURCE_LABEL=remote tmux-room --inspect alpha"
assert_not_contains "$(<"$SSH_LOG")" "ssh -t"

: > "$SSH_LOG"
remote_json_output=$(PATH="$MOCK:/usr/bin:/bin" SSH_MOCK_LOG="$SSH_LOG" TMUX_ROOM_HOSTS_FILE="$HOSTS" "$SCRIPT" --json mini:alpha)
printf '%s' "$remote_json_output" | /usr/bin/python3 -c 'import json,sys; doc=json.load(sys.stdin); assert doc["schema_version"] == 1; assert doc["device"]["source"] == "remote"'
assert_contains "$(<"$SSH_LOG")" "/usr/bin/env $REMOTE_PATH_ASSIGNMENT TMUX_ROOM_DEVICE=mini TMUX_ROOM_SOURCE_LABEL=remote tmux-room --json alpha"

: > "$SSH_LOG"
PATH="$MOCK:/usr/bin:/bin" SSH_MOCK_LOG="$SSH_LOG" TMUX_ROOM_HOSTS_FILE="$HOSTS" "$SCRIPT" mini:alpha >/dev/null
assert_contains "$(<"$SSH_LOG")" "-t mini-host /usr/bin/env $REMOTE_PATH_ASSIGNMENT tmux-room alpha"

: > "$SSH_LOG"
unsafe_remote=$(PATH="$MOCK:/usr/bin:/bin" SSH_MOCK_LOG="$SSH_LOG" TMUX_ROOM_HOSTS_FILE="$HOSTS" "$SCRIPT" --inspect 'mini:--kill' 2>&1 || true)
assert_contains "$unsafe_remote" "Invalid device or room name"
unsafe_remote=$(PATH="$MOCK:/usr/bin:/bin" SSH_MOCK_LOG="$SSH_LOG" TMUX_ROOM_HOSTS_FILE="$HOSTS" "$SCRIPT" 'mini:--update' 2>&1 || true)
assert_contains "$unsafe_remote" "Invalid device or room name"
unsafe_remote=$(PATH="$MOCK:/usr/bin:/bin" SSH_MOCK_LOG="$SSH_LOG" TMUX_ROOM_HOSTS_FILE="$HOSTS" "$SCRIPT" 'mini:room.with.dot' 2>&1 || true)
assert_contains "$unsafe_remote" "Invalid device or room name"
assert_not_contains "$(<"$SSH_LOG")" "mini-host"

AT_HOSTS="$MOCK/at-hosts"
printf '%s\n' 'mini@bad mini-host' > "$AT_HOSTS"
at_all_output=$(PATH="$MOCK:/usr/bin:/bin" SSH_MOCK_LOG="$SSH_LOG" TMUX_ROOM_DEVICE=devbox TMUX_ROOM_HOSTS_FILE="$AT_HOSTS" "$SCRIPT" --all)
assert_contains "$at_all_output" "DEVICE: mini@bad [invalid host entry]"
: > "$SSH_LOG"
at_direct_output=$(PATH="$MOCK:/usr/bin:/bin" SSH_MOCK_LOG="$SSH_LOG" TMUX_ROOM_HOSTS_FILE="$AT_HOSTS" "$SCRIPT" --inspect 'mini@bad:alpha' 2>&1 || true)
assert_contains "$at_direct_output" "Invalid device or room name"
assert_not_contains "$(<"$SSH_LOG")" "mini-host"
at_fleet_json=$(PATH="$MOCK:/usr/bin:/bin" SSH_MOCK_LOG="$SSH_LOG" TMUX_ROOM_DEVICE=devbox TMUX_ROOM_HOSTS_FILE="$AT_HOSTS" "$SCRIPT" --fleet-json)
printf '%s' "$at_fleet_json" | /usr/bin/python3 -c 'import json,sys; device=json.load(sys.stdin)["devices"][1]; assert device["status"] == "invalid"; assert device["error"] == "invalid_host_entry"'
assert_not_contains "$(<"$SSH_LOG")" "mini-host"
invalid_local_label=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_DEVICE='mini@bad' "$SCRIPT" --json)
printf '%s' "$invalid_local_label" | /usr/bin/python3 -c 'import json,sys; assert json.load(sys.stdin)["device"]["name"] == "local"'
tainted_local_label=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_DEVICE=$'mini\n' "$SCRIPT" --json)
printf '%s' "$tainted_local_label" | /usr/bin/python3 -c 'import json,sys; assert json.load(sys.stdin)["device"]["name"] == "local"'
TAINTED_ROOM_HOSTS="$MOCK/tainted-room-hosts"
: > "$TAINTED_ROOM_HOSTS"
tainted_room_json=$(PATH="$MOCK:/usr/bin:/bin" TMUX_TWO_ROOMS=1 TMUX_MOCK_ROOM_NAME="unsafe${BIDI}room" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --json)
printf '%s' "$tainted_room_json" | /usr/bin/python3 -c 'import json,sys; assert [room["name"] for room in json.load(sys.stdin)["rooms"]] == ["beta"]'
tainted_room_fleet=$(PATH="$MOCK:/usr/bin:/bin" TMUX_TWO_ROOMS=1 TMUX_MOCK_ROOM_NAME="unsafe${BIDI}room" TMUX_ROOM_DEVICE=devbox TMUX_ROOM_HOSTS_FILE="$TAINTED_ROOM_HOSTS" "$SCRIPT" --fleet-json)
printf '%s' "$tainted_room_fleet" | /usr/bin/python3 -c 'import json,sys; device=json.load(sys.stdin)["devices"][0]; assert device["status"] == "reachable" and [room["name"] for room in device["rooms"]] == ["beta"]'

FLEET_HOSTS="$MOCK/fleet-hosts"
printf '%s\n' \
  'mini mini-host' \
  'down down-host' \
  'badjson badjson-host' \
  'tainted tainted-host' \
  'hugeint hugeint-host' \
  'large large-host' \
  'error error-host' > "$FLEET_HOSTS"
: > "$SSH_LOG"
fleet_json=$(PATH="$MOCK:/usr/bin:/bin" SSH_MOCK_LOG="$SSH_LOG" TMUX_ROOM_REMOTE_MAX_BYTES=1024 TMUX_ROOM_DEVICE=devbox TMUX_ROOM_HOSTS_FILE="$FLEET_HOSTS" "$SCRIPT" --fleet-json)
# shellcheck disable=SC2016
printf '%s' "$fleet_json" | /usr/bin/python3 -c '
import json
import sys
import unicodedata

document = json.load(sys.stdin)
assert document["schema"] == "tmux-room.fleet"
assert document["schema_version"] == 1
assert document["complete"] is False
devices = {device["name"]: device for device in document["devices"]}
assert list(devices) == ["devbox", "mini", "down", "badjson", "tainted", "hugeint", "large", "error"]
assert devices["devbox"]["status"] == "reachable"
assert devices["mini"]["status"] == "reachable"
assert devices["mini"]["source"] == "remote"
assert devices["mini"]["rooms"][0]["id"] == "$9"
assert devices["mini"]["rooms"][0]["name"] == "remote-review"
assert devices["mini"]["rooms"][0]["metadata"]["state"] == "needs_input"
assert devices["down"]["status"] == "unreachable"
assert devices["down"]["error"] == "connection_failed"
assert devices["badjson"]["status"] == "unsupported"
assert devices["badjson"]["error"] == "unsupported_schema"
assert devices["tainted"]["status"] == "invalid"
assert devices["tainted"]["error"] == "invalid_inventory"
assert devices["tainted"]["rooms"] == []
assert devices["hugeint"]["status"] == "invalid"
assert devices["hugeint"]["error"] == "invalid_inventory"
assert devices["large"]["status"] == "invalid"
assert devices["large"]["error"] == "inventory_too_large"
assert devices["large"]["rooms"] == []
assert devices["error"]["status"] == "unsupported"
assert devices["error"]["error"] == "remote_command_failed"

def strings(value):
    if isinstance(value, str):
        yield value
    elif isinstance(value, dict):
        for key, item in value.items():
            yield from strings(key)
            yield from strings(item)
    elif isinstance(value, list):
        for item in value:
            yield from strings(item)

for value in strings(document):
    assert all(ch.isprintable() and not unicodedata.category(ch).startswith("C") for ch in value)
'
assert_not_contains "$fleet_json" "forged-device-name"
assert_not_contains "$fleet_json" "mini-host"
assert_not_contains "$fleet_json" "down-host"
assert_not_contains "$fleet_json" "badjson-host"
assert_not_contains "$fleet_json" "tainted-host"
assert_not_contains "$fleet_json" "hugeint-host"
assert_not_contains "$fleet_json" "large-host"
assert_not_contains "$fleet_json" "error-host"
assert_not_contains "$fleet_json" "must-not-leak"
assert_not_contains "$fleet_json" "unsafe"
assert_contains "$(<"$SSH_LOG")" "mini-host /usr/bin/env $REMOTE_PATH_ASSIGNMENT TMUX_ROOM_DEVICE=mini TMUX_ROOM_SOURCE_LABEL=remote tmux-room --json"

fleet_alias=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_REMOTE_MAX_BYTES=1024 TMUX_ROOM_DEVICE=devbox TMUX_ROOM_HOSTS_FILE="$FLEET_HOSTS" "$SCRIPT" --all --json)
printf '%s' "$fleet_alias" | /usr/bin/python3 -c 'import json,sys; document=json.load(sys.stdin); assert document["schema"] == "tmux-room.fleet"; assert len(document["devices"]) == 8'

fleet_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_REMOTE_MAX_BYTES=1024 TMUX_ROOM_COLUMNS=72 TMUX_ROOM_DEVICE=devbox TMUX_ROOM_HOSTS_FILE="$FLEET_HOSTS" "$SCRIPT" --fleet)
assert_contains "$fleet_output" "FLEET: 8 devices, 2 reachable, 6 unavailable"
assert_contains "$fleet_output" "🍎 mini"
assert_contains "$fleet_output" "remote-review"
assert_contains "$fleet_output" "!needs_input"
assert_contains "$fleet_output" "! down: unreachable"
assert_not_contains "$fleet_output" "mini-host"
assert_not_contains "$fleet_output" "must-not-leak"
assert_before "$fleet_output" "remote-review" "alpha"
assert_max_display_width "$fleet_output" 72
assert_not_contains "$fleet_output" "0|0|1"

local_fleet_picker_output=$(printf '/alpha\n\nn\nq' | PATH="$MOCK:/usr/bin:/bin" SSH_MOCK_LOG="$SSH_LOG" \
  TMUX_ROOM_FORCE_ARROW=1 TMUX_ROOM_REMOTE_MAX_BYTES=1024 TMUX_ROOM_COLUMNS=80 \
  TMUX_ROOM_DEVICE=devbox TMUX_ROOM_HOSTS_FILE="$FLEET_HOSTS" "$SCRIPT" --fleet)
assert_contains "$local_fleet_picker_output" "ROOM DETAILS"
assert_contains "$local_fleet_picker_output" "Attachment cancelled"
assert_not_contains "$local_fleet_picker_output" "display-only"

: > "$TMUX_LOG"
local_fleet_switch_output=$(printf '/alpha\n\ny\nq' | PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" \
  TMUX='/tmp/tmux-test/default,1,0' TMUX_ROOM_FORCE_ARROW=1 TMUX_ROOM_REMOTE_MAX_BYTES=1024 TMUX_ROOM_COLUMNS=80 \
  TMUX_ROOM_DEVICE=devbox TMUX_ROOM_HOSTS_FILE="$FLEET_HOSTS" "$SCRIPT" --fleet)
assert_contains "$(<"$TMUX_LOG")" "switch-client -t $MOCK_ID_1"
assert_not_contains "$(<"$TMUX_LOG")" "attach-session -t $MOCK_ID_1"
assert_contains "$local_fleet_switch_output" "FLEET:"

narrow_fleet_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_REMOTE_MAX_BYTES=1024 TMUX_ROOM_COLUMNS=34 TMUX_ROOM_DEVICE=devbox TMUX_ROOM_HOSTS_FILE="$FLEET_HOSTS" "$SCRIPT" --fleet)
for unavailable_device in down badjson tainted hugeint large error; do
  assert_contains "$narrow_fleet_output" "! $unavailable_device:"
done
assert_max_display_width "$narrow_fleet_output" 34

HANG_HOSTS="$MOCK/hang-hosts"
printf '%s\n' 'hang hang-host' > "$HANG_HOSTS"
SECONDS=0
timeout_fleet_json=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_REMOTE_TIMEOUT_SECONDS=1 TMUX_ROOM_DEVICE=devbox TMUX_ROOM_HOSTS_FILE="$HANG_HOSTS" "$SCRIPT" --fleet-json)
((SECONDS <= 4)) || fail "fleet wall-clock timeout took too long"
printf '%s' "$timeout_fleet_json" | /usr/bin/python3 -c '
import json, sys
device = json.load(sys.stdin)["devices"][1]
assert device["name"] == "hang"
assert device["status"] == "unreachable"
assert device["error"] == "collection_timeout"
'

: > "$SSH_LOG"
fleet_picker_output=$(printf '/remote-review\n\nn\nq' | PATH="$MOCK:/usr/bin:/bin" SSH_MOCK_LOG="$SSH_LOG" \
  TMUX_ROOM_FORCE_ARROW=1 TMUX_ROOM_REMOTE_MAX_BYTES=1024 TMUX_ROOM_COLUMNS=80 \
  TMUX_ROOM_DEVICE=devbox TMUX_ROOM_HOSTS_FILE="$FLEET_HOSTS" "$SCRIPT" --fleet)
assert_contains "$fleet_picker_output" "SEARCH: remote-review"
assert_contains "$fleet_picker_output" "ROOM DETAILS"
assert_contains "$fleet_picker_output" "Attachment cancelled"
assert_contains "$(<"$SSH_LOG")" "-o BatchMode=yes -o ConnectTimeout=6 -o ConnectionAttempts=1"
assert_contains "$(<"$SSH_LOG")" "mini-host /usr/bin/env $REMOTE_PATH_ASSIGNMENT tmux-room --inspect-id 9 remote-review"
assert_not_contains "$(<"$SSH_LOG")" "-t mini-host /usr/bin/env $REMOTE_PATH_ASSIGNMENT tmux-room --inspect-id"

MIXED_LOOKUP_HOSTS="$MOCK/mixed-lookup-hosts"
printf '%s\n' 'broken too many fields' 'mini mini-host' > "$MIXED_LOOKUP_HOSTS"
: > "$SSH_LOG"
mixed_lookup_picker=$(printf '/remote-review\n\nn\nq' | PATH="$MOCK:/usr/bin:/bin" SSH_MOCK_LOG="$SSH_LOG" \
  TMUX_ROOM_FORCE_ARROW=1 TMUX_ROOM_REMOTE_MAX_BYTES=1024 TMUX_ROOM_COLUMNS=80 \
  TMUX_ROOM_DEVICE=devbox TMUX_ROOM_HOSTS_FILE="$MIXED_LOOKUP_HOSTS" "$SCRIPT" --fleet)
assert_contains "$mixed_lookup_picker" "ROOM DETAILS"
assert_contains "$mixed_lookup_picker" "Attachment cancelled"
assert_not_contains "$mixed_lookup_picker" "Device is no longer configured"
assert_contains "$(<"$SSH_LOG")" "/usr/bin/env $REMOTE_PATH_ASSIGNMENT tmux-room --inspect-id 9 remote-review"

: > "$SSH_LOG"
fleet_attach_return_output=$(printf '/remote-review\n\ny\nq' | PATH="$MOCK:/usr/bin:/bin" SSH_MOCK_LOG="$SSH_LOG" \
  TMUX_ROOM_FORCE_ARROW=1 TMUX_ROOM_REMOTE_MAX_BYTES=1024 TMUX_ROOM_COLUMNS=80 \
  TMUX_ROOM_DEVICE=devbox TMUX_ROOM_HOSTS_FILE="$FLEET_HOSTS" "$SCRIPT" --fleet)
assert_contains "$(<"$SSH_LOG")" "-t -o BatchMode=yes -o ConnectTimeout=6 -o ConnectionAttempts=1 mini-host /usr/bin/env $REMOTE_PATH_ASSIGNMENT tmux-room --attach-id 9 remote-review"
fleet_screen_count=$(printf '%s' "$fleet_attach_return_output" | /usr/bin/python3 -c 'import sys; text=sys.stdin.read(); marker="Attaching to remote-review on mini."; print(text.split(marker,1)[1].count("FLEET:") if marker in text else 0)')
((fleet_screen_count >= 1)) || fail "fleet picker did not return after attached room exited"

# --- fleet picker close key ---

# The hint line has to advertise the key, or nobody finds it.
assert_contains "$local_fleet_picker_output" "x close"

# A configured host registry makes the fleet picker the default command, so the
# update notice has to reach it too. It never did before 0.7.1.
rm -f "$TMUX_ROOM_CONFIG_DIR/update-check"
fleet_update_output=$(printf 'q' | PATH="$MOCK:/usr/bin:/bin" CURL_MOCK_LOG="$CURL_LOG" \
  TMUX_ROOM_FORCE_ARROW=1 TMUX_ROOM_REMOTE_MAX_BYTES=1024 TMUX_ROOM_COLUMNS=120 \
  TMUX_ROOM_DEVICE=devbox TMUX_ROOM_HOSTS_FILE="$FLEET_HOSTS" "$SCRIPT" --fleet)
assert_contains "$fleet_update_output" "UPDATE: v9.9.9 available"
assert_contains "$fleet_update_output" "configured devices need attention. | UPDATE:"

# The non-interactive table stays clean; the notice belongs in the picker.
rm -f "$TMUX_ROOM_CONFIG_DIR/update-check"
fleet_update_table=$(PATH="$MOCK:/usr/bin:/bin" CURL_MOCK_LOG="$CURL_LOG" \
  TMUX_ROOM_REMOTE_MAX_BYTES=1024 TMUX_ROOM_COLUMNS=120 \
  TMUX_ROOM_DEVICE=devbox TMUX_ROOM_HOSTS_FILE="$FLEET_HOSTS" "$SCRIPT" --fleet)
assert_not_contains "$fleet_update_table" "UPDATE: v9.9.9"
rm -f "$TMUX_ROOM_CONFIG_DIR/update-check"

# A local room closes through the same two confirmations as --kill.
: > "$TMUX_LOG"
fleet_close_local=$(printf '/alpha\nxalpha\nKILL\n\nq' | PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" \
  TMUX_ROOM_FORCE_ARROW=1 TMUX_ROOM_REMOTE_MAX_BYTES=1024 TMUX_ROOM_COLUMNS=80 \
  TMUX_ROOM_DEVICE=devbox TMUX_ROOM_HOSTS_FILE="$FLEET_HOSTS" "$SCRIPT" --fleet 2>&1)
# bash suppresses a read -p prompt when stdin is a pipe, so the confirmations
# are proven by what each answer does, not by the prompt text.
assert_contains "$fleet_close_local" "WARNING: Killing this room"
assert_contains "$fleet_close_local" "Killed room: alpha"
assert_contains "$(<"$TMUX_LOG")" "kill-session -t $MOCK_ID_1"
# The snapshot is stale after a kill, so the picker must collect the fleet again.
fleet_reload_count=$(printf '%s' "$fleet_close_local" | /usr/bin/python3 -c 'import sys; text=sys.stdin.read(); marker="Killed room: alpha"; print(text.split(marker,1)[1].count("FLEET:") if marker in text else 0)')
((fleet_reload_count >= 1)) || fail "fleet picker did not reload after closing a local room"

# A wrong first answer cancels and never reaches tmux.
: > "$TMUX_LOG"
fleet_close_cancel=$(printf '/alpha\nxwrong-name\n\nq' | PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" \
  TMUX_ROOM_FORCE_ARROW=1 TMUX_ROOM_REMOTE_MAX_BYTES=1024 TMUX_ROOM_COLUMNS=80 \
  TMUX_ROOM_DEVICE=devbox TMUX_ROOM_HOSTS_FILE="$FLEET_HOSTS" "$SCRIPT" --fleet 2>&1)
assert_contains "$fleet_close_cancel" "Kill cancelled"
assert_not_contains "$(<"$TMUX_LOG")" "kill-session"

# The right room name alone is not enough; the second answer must be KILL.
: > "$TMUX_LOG"
fleet_close_half=$(printf '/alpha\nxalpha\nNO\n\nq' | PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" \
  TMUX_ROOM_FORCE_ARROW=1 TMUX_ROOM_REMOTE_MAX_BYTES=1024 TMUX_ROOM_COLUMNS=80 \
  TMUX_ROOM_DEVICE=devbox TMUX_ROOM_HOSTS_FILE="$FLEET_HOSTS" "$SCRIPT" --fleet 2>&1)
assert_contains "$fleet_close_half" "Kill cancelled"
assert_not_contains "$(<"$TMUX_LOG")" "kill-session"

# A protected room refuses the key outright.
: > "$TMUX_LOG"
fleet_close_protected=$(printf '/alpha\nx\nq' | PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_META_PROTECTED=1 \
  TMUX_ROOM_FORCE_ARROW=1 TMUX_ROOM_REMOTE_MAX_BYTES=1024 TMUX_ROOM_COLUMNS=80 \
  TMUX_ROOM_DEVICE=devbox TMUX_ROOM_HOSTS_FILE="$FLEET_HOSTS" "$SCRIPT" --fleet 2>&1)
assert_contains "$fleet_close_protected" "Kill refused: room is protected"
assert_not_contains "$(<"$TMUX_LOG")" "kill-session"

# A remote room hands both confirmations to the device that owns it.
: > "$SSH_LOG"
fleet_close_remote=$(printf '/remote-review\nx\nq' | PATH="$MOCK:/usr/bin:/bin" SSH_MOCK_LOG="$SSH_LOG" \
  TMUX_ROOM_FORCE_ARROW=1 TMUX_ROOM_REMOTE_MAX_BYTES=1024 TMUX_ROOM_COLUMNS=80 \
  TMUX_ROOM_DEVICE=devbox TMUX_ROOM_HOSTS_FILE="$FLEET_HOSTS" "$SCRIPT" --fleet)
assert_contains "$fleet_close_remote" "Both confirmations are asked by mini"
# The immutable ID travels with the name, so a replacement room cannot be hit,
# and a dead host cannot hang the picker.
assert_contains "$(<"$SSH_LOG")" "-t -o BatchMode=yes -o ConnectTimeout=6 -o ConnectionAttempts=1 mini-host /usr/bin/env $REMOTE_PATH_ASSIGNMENT tmux-room --kill-id 9 remote-review"

# --kill-id refuses when the name now belongs to a different session.
: > "$TMUX_LOG"
kill_id_mismatch=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --kill-id 999 alpha 2>&1 || true)
assert_contains "$kill_id_mismatch" "Kill aborted: room identity changed after selection"
assert_not_contains "$(<"$TMUX_LOG")" "kill-session"

kill_id_bad_args=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --kill-id notanumber alpha 2>&1 || true)
assert_contains "$kill_id_bad_args" "Invalid room identity"

: > "$TMUX_LOG"
protected_kill_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_META_PROTECTED="${ESC}1${BIDI}" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --kill alpha 2>&1 || true)
assert_contains "$protected_kill_output" "Kill refused: room is protected"
assert_not_contains "$(<"$TMUX_LOG")" "kill-session"

: > "$TMUX_LOG"
conservative_protected=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_META_PROTECTED=off TMUX_ROOM_DEVICE=devbox "$SCRIPT" --kill alpha 2>&1 || true)
assert_contains "$conservative_protected" "Kill refused: room is protected"
assert_not_contains "$(<"$TMUX_LOG")" "kill-session"

: > "$TMUX_LOG"
PROTECTED_COUNTER="$MOCK/protected-counter"
rm -f "$PROTECTED_COUNTER"
protected_after_confirmation=$(printf 'alpha\nKILL\n' | PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_PROTECTED_COUNTER="$PROTECTED_COUNTER" TMUX_PROTECTED_AFTER=3 TMUX_ROOM_DEVICE=devbox "$SCRIPT" --kill alpha 2>&1 || true)
assert_contains "$protected_after_confirmation" "Kill aborted: room became protected after confirmation"
assert_not_contains "$(<"$TMUX_LOG")" "kill-session"

: > "$TMUX_LOG"
rm -f "$PROTECTED_COUNTER"
protected_during_snapshot=$(printf 'alpha\nKILL\n' | PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_PROTECTED_COUNTER="$PROTECTED_COUNTER" TMUX_PROTECTED_AFTER=4 TMUX_ROOM_DEVICE=devbox "$SCRIPT" --kill alpha 2>&1 || true)
assert_contains "$protected_during_snapshot" "Kill aborted: room became protected during final snapshot"
assert_not_contains "$(<"$TMUX_LOG")" "kill-session"

: > "$TMUX_LOG"
guard_read_failure=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_GUARD_READ_FAIL=1 TMUX_ROOM_DEVICE=devbox "$SCRIPT" --kill alpha 2>&1 || true)
assert_contains "$guard_read_failure" "Kill refused: unable to verify the room protection state"
assert_not_contains "$(<"$TMUX_LOG")" "atomic-kill"

: > "$TMUX_LOG"
atomic_blocked=$(printf 'alpha\nKILL\n' | PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ATOMIC_BLOCK=1 TMUX_ROOM_DEVICE=devbox "$SCRIPT" --kill alpha 2>&1 || true)
assert_contains "$atomic_blocked" "final tmux protection predicate blocked termination"
assert_contains "$(<"$TMUX_LOG")" "if-shell -F -t $MOCK_ID_1:"
assert_not_contains "$(<"$TMUX_LOG")" "atomic-kill"

: > "$TMUX_LOG"
atomic_failure=$(printf 'alpha\nKILL\n' | PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ATOMIC_FAIL=1 TMUX_ROOM_DEVICE=devbox "$SCRIPT" --kill alpha 2>&1 || true)
assert_contains "$atomic_failure" "tmux could not evaluate the final protection predicate"
assert_not_contains "$(<"$TMUX_LOG")" "atomic-kill"

: > "$TMUX_LOG"
cancel_one=$(printf 'wrong-room\n' | PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --kill alpha)
assert_contains "$cancel_one" "Kill cancelled"
assert_not_contains "$(<"$TMUX_LOG")" "kill-session"

: > "$TMUX_LOG"
cancel_two=$(printf 'alpha\nNO\n' | PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --kill alpha)
assert_contains "$cancel_two" "Kill cancelled"
assert_not_contains "$(<"$TMUX_LOG")" "kill-session"

: > "$TMUX_LOG"
kill_output=$(printf 'alpha\nKILL\n' | PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --kill alpha)
assert_contains "$kill_output" "Killed room: alpha"
assert_contains "$(<"$TMUX_LOG")" "kill-session -t \$1"
assert_contains "$(<"$TMUX_LOG")" "if-shell -F -t $MOCK_ID_1:"
assert_contains "$(<"$TMUX_LOG")" '#{||:#{==:#{@tmux_room_protected},},#{==:#{@tmux_room_protected},0}}'
assert_contains "$(<"$TMUX_LOG")" "atomic-kill $MOCK_ID_1"
assert_contains "$(<"$TMUX_LOG")" "display-message -p -t $MOCK_ID_1: #{session_id}|#{session_name}"
assert_contains "$(<"$TMUX_LOG")" "list-panes -s -t $MOCK_ID_1 -F #{pane_pid}"
assert_not_contains "$(<"$TMUX_LOG")" '-t =alpha'

: > "$TMUX_LOG"
race_output=$(printf 'alpha\nKILL\n' | PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_REVALIDATE_ID="\$2" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --kill alpha || true)
assert_contains "$race_output" "Kill aborted: room identity changed"
assert_not_contains "$(<"$TMUX_LOG")" "kill-session"

: > "$TMUX_LOG"
ID_COUNTER="$MOCK/id-counter"
snapshot_race_output=$(printf 'alpha\nKILL\n' | PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ID_COUNTER="$ID_COUNTER" TMUX_SECOND_REVALIDATE_ID="\$2" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --kill alpha || true)
assert_contains "$snapshot_race_output" "Kill aborted: room identity changed during final snapshot"
assert_not_contains "$(<"$TMUX_LOG")" "kill-session"

: > "$TMUX_LOG"
arrow_close_output=$(printf '\033[Bxbeta\nKILL\n' | PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_FORCE_ARROW=1 TMUX_TWO_ROOMS=1 TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox "$SCRIPT")
assert_contains "$arrow_close_output" "Killed room: beta"
assert_contains "$(<"$TMUX_LOG")" "kill-session -t \$2"

watch_error_output=$(printf 'w\nq' | PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_FORCE_ARROW=1 TMUX_TWO_ROOMS=1 TMUX_ROOM_DEVICE=devbox "$SCRIPT" 2>&1)
assert_contains "$watch_error_output" "Watch requires an interactive terminal."
assert_contains "$watch_error_output" "Press Enter to return to the room list:"
fleet_watch_error_output=$(printf 'w\nq' | PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_FORCE_ARROW=1 TMUX_ROOM_DEVICE=devbox TMUX_ROOM_HOSTS_FILE="$FLEET_HOSTS" "$SCRIPT" --fleet 2>&1)
assert_contains "$fleet_watch_error_output" "Press Enter to return to the fleet:"

search_output=$(printf '/beta\nq' | PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_FORCE_ARROW=1 TMUX_TWO_ROOMS=1 TMUX_ROOM_DEVICE=devbox "$SCRIPT")
assert_contains "$search_output" "SEARCH: beta"
assert_filtered_screen "$search_output" "beta" "beta" "alpha"

note_search_output=$(printf '/review requested\nq' | PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_FORCE_ARROW=1 TMUX_TWO_ROOMS=1 TMUX_ATTENTION_FIXTURE=1 TMUX_ROOM_DEVICE=devbox "$SCRIPT")
assert_filtered_screen "$note_search_output" "review requested" "beta" "alpha"

driver_search_output=$(printf '/claude\nq' | PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_FORCE_ARROW=1 TMUX_TWO_ROOMS=1 TMUX_ATTENTION_FIXTURE=1 TMUX_ROOM_DEVICE=devbox "$SCRIPT")
assert_filtered_screen "$driver_search_output" "claude" "beta" "alpha"

state_search_output=$(printf '/needs_input\nq' | PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_FORCE_ARROW=1 TMUX_TWO_ROOMS=1 TMUX_ATTENTION_FIXTURE=1 TMUX_ROOM_DEVICE=devbox "$SCRIPT")
assert_filtered_screen "$state_search_output" "needs_input" "beta" "alpha"

clear_output=$(printf '/beta\ncq' | PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_FORCE_ARROW=1 TMUX_TWO_ROOMS=1 TMUX_ROOM_DEVICE=devbox "$SCRIPT")
assert_filtered_screen "$clear_output" "beta" "beta" "alpha"
assert_cleared_screen "$clear_output" "alpha" "beta"

: > "$TMUX_LOG"
no_match_output=$(printf '/missing-room\nxq' | PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_FORCE_ARROW=1 TMUX_TWO_ROOMS=1 TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox "$SCRIPT")
assert_contains "$no_match_output" "No rooms match this search."
assert_not_contains "$(<"$TMUX_LOG")" "kill-session"

dirty_search_output=$(printf '/beta%s\nq' "$BIDI" | PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_FORCE_ARROW=1 TMUX_TWO_ROOMS=1 TMUX_ROOM_DEVICE=devbox "$SCRIPT")
assert_not_contains "$dirty_search_output" "$BIDI"

SECONDS=0
delayed_escape_output=$({ printf '\033'; sleep 2; printf 'q'; } | PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_FORCE_ARROW=1 TMUX_ROOM_DEVICE=devbox "$SCRIPT")
((SECONDS <= 4)) || fail "local picker blocked on a lone Escape key"
assert_not_contains "$delayed_escape_output" "ROOM DETAILS"

EMPTY_HOSTS="$MOCK/empty-hosts"
: > "$EMPTY_HOSTS"
fleet_escape_output=$(printf '\033q' | PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_FORCE_ARROW=1 TMUX_ROOM_DEVICE=devbox TMUX_ROOM_HOSTS_FILE="$EMPTY_HOSTS" "$SCRIPT" --fleet)
assert_not_contains "$fleet_escape_output" "ROOM DETAILS"

: > "$TMUX_LOG"
for invalid_days in 0 36501 abc; do
  invalid_days_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox \
    "$SCRIPT" --cleanup-stale --days "$invalid_days" 2>&1 || true)
  assert_contains "$invalid_days_output" "--days must be between 1 and 36500"
done
assert_not_contains "$(<"$TMUX_LOG")" "kill-session"

: > "$TMUX_LOG"
cleanup_cancel_output=$(printf 'NO\n' | PATH="$MOCK:/usr/bin:/bin" TMUX_TWO_ROOMS=1 TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --cleanup-stale --days 7)
assert_contains "$cleanup_cancel_output" "STALE ROOM REVIEW"
assert_contains "$cleanup_cancel_output" "beta"
assert_contains "$cleanup_cancel_output" "Cleanup cancelled"
assert_not_contains "$(<"$TMUX_LOG")" "kill-session"

: > "$TMUX_LOG"
cleanup_output=$(printf 'CLEANUP 1\nKILL STALE\n' | PATH="$MOCK:/usr/bin:/bin" TMUX_TWO_ROOMS=1 TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --cleanup-stale --days 7)
assert_contains "$cleanup_output" "Cleaned stale room: beta"
assert_contains "$cleanup_output" "Cleanup complete: 1 cleaned, 0 skipped"
assert_contains "$(<"$TMUX_LOG")" "display-message -p -t $MOCK_ID_2: #{session_id}|#{session_attached}|#{session_activity}|#{@tmux_room_pinned}|#{@tmux_room_protected}"
assert_contains "$(<"$TMUX_LOG")" "if-shell -F -t $MOCK_ID_2:"
assert_contains "$(<"$TMUX_LOG")" '#{==:#{session_attached},0}'
assert_contains "$(<"$TMUX_LOG")" '#{||:#{==:#{@tmux_room_pinned},},#{==:#{@tmux_room_pinned},0}}'
assert_contains "$(<"$TMUX_LOG")" '#{==:#{session_activity},1700003600}'
assert_contains "$(<"$TMUX_LOG")" "atomic-kill $MOCK_ID_2"
assert_contains "$(<"$TMUX_LOG")" "kill-session -t $MOCK_ID_2"

: > "$TMUX_LOG"
SNAPSHOT_COUNTER="$MOCK/cleanup-snapshot-counter"
rm -f "$SNAPSHOT_COUNTER"
cleanup_attach_race=$(printf 'CLEANUP 1\nKILL STALE\n' | PATH="$MOCK:/usr/bin:/bin" TMUX_TWO_ROOMS=1 TMUX_MOCK_LOG="$TMUX_LOG" TMUX_SNAPSHOT_COUNTER="$SNAPSHOT_COUNTER" TMUX_FINAL_ATTACHED=1 TMUX_ROOM_DEVICE=devbox "$SCRIPT" --cleanup-stale --days 7)
assert_contains "$cleanup_attach_race" "Skipped room changed during final snapshot: beta"
assert_contains "$cleanup_attach_race" "Cleanup complete: 0 cleaned, 1 skipped"
assert_not_contains "$(<"$TMUX_LOG")" "kill-session"

: > "$TMUX_LOG"
rm -f "$SNAPSHOT_COUNTER"
cleanup_activity_race=$(printf 'CLEANUP 1\nKILL STALE\n' | PATH="$MOCK:/usr/bin:/bin" TMUX_TWO_ROOMS=1 TMUX_MOCK_LOG="$TMUX_LOG" TMUX_SNAPSHOT_COUNTER="$SNAPSHOT_COUNTER" TMUX_FINAL_ACTIVITY="$(date +%s)" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --cleanup-stale --days 7)
assert_contains "$cleanup_activity_race" "Skipped room changed during final snapshot: beta"
assert_not_contains "$(<"$TMUX_LOG")" "kill-session"

cleanup_pinned=$(PATH="$MOCK:/usr/bin:/bin" TMUX_TWO_ROOMS=1 TMUX_META_PINNED="${ESC}1${BIDI}" TMUX_ROOM_DEVICE=devbox "$SCRIPT" --cleanup-stale --days 7)
assert_contains "$cleanup_pinned" "No stale rooms are eligible for cleanup"

cleanup_conservative_pinned=$(PATH="$MOCK:/usr/bin:/bin" TMUX_TWO_ROOMS=1 TMUX_META_PINNED=off TMUX_ROOM_DEVICE=devbox "$SCRIPT" --cleanup-stale --days 7)
assert_contains "$cleanup_conservative_pinned" "No stale rooms are eligible for cleanup"

cleanup_guard_failure=$(PATH="$MOCK:/usr/bin:/bin" TMUX_TWO_ROOMS=1 TMUX_GUARD_READ_FAIL=1 TMUX_ROOM_DEVICE=devbox "$SCRIPT" --cleanup-stale --days 7)
assert_contains "$cleanup_guard_failure" "No stale rooms are eligible for cleanup"

: > "$TMUX_LOG"
cleanup_atomic_block=$(printf 'CLEANUP 1\nKILL STALE\n' | PATH="$MOCK:/usr/bin:/bin" TMUX_TWO_ROOMS=1 TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ATOMIC_BLOCK=1 TMUX_ROOM_DEVICE=devbox "$SCRIPT" --cleanup-stale --days 7)
assert_contains "$cleanup_atomic_block" "Skipped room blocked by the final tmux safety predicate: beta"
assert_contains "$cleanup_atomic_block" "Cleanup complete: 0 cleaned, 1 skipped"
assert_not_contains "$(<"$TMUX_LOG")" "atomic-kill"

: > "$TMUX_LOG"
cleanup_atomic_failure=$(printf 'CLEANUP 1\nKILL STALE\n' | PATH="$MOCK:/usr/bin:/bin" TMUX_TWO_ROOMS=1 TMUX_MOCK_LOG="$TMUX_LOG" TMUX_ATOMIC_FAIL=1 TMUX_ROOM_DEVICE=devbox "$SCRIPT" --cleanup-stale --days 7)
assert_contains "$cleanup_atomic_failure" "tmux could not evaluate the final safety predicate: beta"
assert_contains "$cleanup_atomic_failure" "Cleanup complete: 0 cleaned, 1 skipped"
assert_not_contains "$(<"$TMUX_LOG")" "atomic-kill"

: > "$SSH_LOG"
PATH="$MOCK:/usr/bin:/bin" SSH_MOCK_LOG="$SSH_LOG" TMUX_ROOM_HOSTS_FILE="$HOSTS" "$SCRIPT" --kill mini:alpha >/dev/null
assert_contains "$(<"$SSH_LOG")" "-t mini-host /usr/bin/env $REMOTE_PATH_ASSIGNMENT tmux-room --kill alpha"

BAD_HOSTS="$MOCK/bad-hosts"
printf 'bad -oProxyCommand\n' > "$BAD_HOSTS"
bad_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_DEVICE=devbox TMUX_ROOM_HOSTS_FILE="$BAD_HOSTS" "$SCRIPT" --all)
assert_contains "$bad_output" "DEVICE: bad [invalid host entry]"

ESC=$(printf '\033')
C1=$(printf '\302\233')
BIDI=$(printf '\342\200\256')
dirty_output=$(PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_DEVICE="dev${ESC}]0;owned${C1}spoof${BIDI}rtl" "$SCRIPT" --list)
assert_contains "$dirty_output" "DEVICE: local [local]"
assert_not_contains "$dirty_output" "$ESC"
assert_not_contains "$dirty_output" "$C1"
assert_not_contains "$dirty_output" "$BIDI"

stale_output=$(printf '1\nn\n' | PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_RESOURCE_REAL=1 TMUX_ROOM_DEVICE=devbox "$SCRIPT")
assert_contains "$stale_output" "SUMMED RSS SNAPSHOT: 0 MB · PROCESSES SNAPSHOT: 0"

cat > "$MOCK/ps" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "$MOCK/ps"
unavailable_output=$(printf '1\nn\n' | PATH="$MOCK:/usr/bin:/bin" TMUX_ROOM_RESOURCE_REAL=1 TMUX_ROOM_DEVICE=devbox "$SCRIPT")
assert_contains "$unavailable_output" "RESOURCE SNAPSHOT: unavailable"
rm "$MOCK/ps"

EMPTY="$MOCK/empty"
mkdir "$EMPTY"
cat > "$EMPTY/tmux" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == "has-session" ]]; then exit 1; fi
exit 0
EOF
chmod +x "$EMPTY/tmux"
empty_output=$(PATH="$EMPTY:/usr/bin:/bin" TMUX_ROOM_DEVICE=empty "$SCRIPT" --list)
assert_contains "$empty_output" "DEVICE: empty [local]"
assert_contains "$empty_output" "No rooms are available."

command -v tmux >/dev/null 2>&1 || fail "real tmux is required for boundary tests"
REAL_TMUX_BIN=$(command -v tmux)
REAL_TMUX_SOCKET="tmux-room-test-$$"
REAL_BIN="$MOCK/real-bin"
mkdir -p "$REAL_BIN"
cat > "$REAL_BIN/tmux" <<'EOF'
#!/usr/bin/env bash
if [[ -n "${TMUX_REAL_FAIL_SET_ONCE_OPTION:-}" && "${1:-}" == "set-option" && \
      -n "${TMUX_REAL_FAIL_COUNTER:-}" && ! -f "$TMUX_REAL_FAIL_COUNTER" ]]; then
  for argument in "$@"; do
    if [[ "$argument" == "$TMUX_REAL_FAIL_SET_ONCE_OPTION" ]]; then
      : > "$TMUX_REAL_FAIL_COUNTER"
      exit 98
    fi
  done
fi
if [[ "${TMUX_REAL_PROTECT_ON_IF:-0}" == "1" && "${1:-}" == "if-shell" ]]; then
  previous=""
  target=""
  for argument in "$@"; do
    if [[ "$previous" == "-t" ]]; then
      target="${argument%:}"
      break
    fi
    previous="$argument"
  done
  [[ -n "$target" ]] || exit 97
  "$TMUX_REAL_BIN" -L "$TMUX_REAL_SOCKET" set-option -t "$target" @tmux_room_protected 1
fi
exec "$TMUX_REAL_BIN" -L "$TMUX_REAL_SOCKET" "$@"
EOF
chmod +x "$REAL_BIN/tmux"
"$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" -f /dev/null new-session -d -s live-room -c "$MOCK/workspace"
"$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" new-session -d -s 'a|b' -c "$MOCK/workspace"
"$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" new-session -d -s boundary-room -c "$MOCK/workspace"
real_dot_create=$(PATH="$REAL_BIN:/usr/bin:/bin" TMUX_REAL_BIN="$REAL_TMUX_BIN" TMUX_REAL_SOCKET="$REAL_TMUX_SOCKET" TMUX_ROOM_DISABLE_UPDATE_CHECK=1 \
  "$SCRIPT" --new 'room.with.dot' 2>&1 || true)
assert_contains "$real_dot_create" "Invalid room name"
"$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" has-session -t room_with_dot 2>/dev/null && fail "dotted room creation reached tmux"

real_pipe_json=$(PATH="$REAL_BIN:/usr/bin:/bin" TMUX_REAL_BIN="$REAL_TMUX_BIN" TMUX_REAL_SOCKET="$REAL_TMUX_SOCKET" TMUX_ROOM_DISABLE_UPDATE_CHECK=1 \
  "$SCRIPT" --json 'a|b')
printf '%s' "$real_pipe_json" | /usr/bin/python3 -c 'import json,sys; room=json.load(sys.stdin)["rooms"][0]; assert room["name"] == "a|b"; assert room["id"].startswith("$")'
real_pipe_inspect=$(PATH="$REAL_BIN:/usr/bin:/bin" TMUX_REAL_BIN="$REAL_TMUX_BIN" TMUX_REAL_SOCKET="$REAL_TMUX_SOCKET" TMUX_ROOM_DISABLE_UPDATE_CHECK=1 \
  "$SCRIPT" --inspect 'a|b')
assert_contains "$real_pipe_inspect" "ROOM: a|b"

"$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" set-option -t live-room @tmux_room_pinned ''
"$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" set-option -t live-room @tmux_room_protected ''
real_empty_flags_json=$(PATH="$REAL_BIN:/usr/bin:/bin" TMUX_REAL_BIN="$REAL_TMUX_BIN" TMUX_REAL_SOCKET="$REAL_TMUX_SOCKET" TMUX_ROOM_DISABLE_UPDATE_CHECK=1 \
  "$SCRIPT" --json live-room)
printf '%s' "$real_empty_flags_json" | /usr/bin/python3 -c '
import json, sys
metadata = json.load(sys.stdin)["rooms"][0]["metadata"]
assert metadata["pinned"] is False
assert metadata["protected"] is False
'

"$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" set-option -t live-room @tmux_room_driver claude
"$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" set-option -t live-room @tmux_room_state idle
"$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" set-option -t live-room @tmux_room_state_at 1700000000
"$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" set-option -t live-room @tmux_room_note $'old note\n'
"$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" set-option -t live-room @tmux_room_pinned 0
"$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" set-option -t live-room @tmux_room_protected 0
REAL_NOTE_BEFORE="$MOCK/real-note-before"
REAL_NOTE_AFTER="$MOCK/real-note-after"
"$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" show-options -v -t live-room @tmux_room_note > "$REAL_NOTE_BEFORE"
REAL_FAIL_COUNTER="$MOCK/real-set-fail-once"
real_metadata_failure=$(PATH="$REAL_BIN:/usr/bin:/bin" TMUX_REAL_BIN="$REAL_TMUX_BIN" TMUX_REAL_SOCKET="$REAL_TMUX_SOCKET" \
  TMUX_REAL_FAIL_SET_ONCE_OPTION='@tmux_room_protected' TMUX_REAL_FAIL_COUNTER="$REAL_FAIL_COUNTER" TMUX_ROOM_DISABLE_UPDATE_CHECK=1 \
  "$SCRIPT" --metadata live-room --driver codex --state needs_input --note "new note" --pinned --protected 2>&1 || true)
assert_contains "$real_metadata_failure" "restored the previous metadata snapshot"
[[ "$("$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" show-options -v -t live-room @tmux_room_driver)" == "claude" ]] || fail "real metadata rollback lost driver"
[[ "$("$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" show-options -v -t live-room @tmux_room_state)" == "idle" ]] || fail "real metadata rollback lost state"
[[ "$("$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" show-options -v -t live-room @tmux_room_state_at)" == "1700000000" ]] || fail "real metadata rollback lost state timestamp"
[[ "$("$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" show-options -v -t live-room @tmux_room_pinned)" == "0" ]] || fail "real metadata rollback lost pinned value"
[[ "$("$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" show-options -v -t live-room @tmux_room_protected)" == "0" ]] || fail "real metadata rollback lost protected value"
"$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" show-options -v -t live-room @tmux_room_note > "$REAL_NOTE_AFTER"
cmp "$REAL_NOTE_BEFORE" "$REAL_NOTE_AFTER" >/dev/null 2>&1 || fail "real metadata rollback lost the exact note value"

real_metadata=$(PATH="$REAL_BIN:/usr/bin:/bin" TMUX_REAL_BIN="$REAL_TMUX_BIN" TMUX_REAL_SOCKET="$REAL_TMUX_SOCKET" TMUX_ROOM_DISABLE_UPDATE_CHECK=1 \
  "$SCRIPT" --metadata live-room --driver codex --state idle --note "real tmux" --protected --owner "Changed | Bot" --owner-id bot.changed)
assert_contains "$real_metadata" "Updated room metadata: live-room"
real_json=$(PATH="$REAL_BIN:/usr/bin:/bin" TMUX_REAL_BIN="$REAL_TMUX_BIN" TMUX_REAL_SOCKET="$REAL_TMUX_SOCKET" TMUX_ROOM_DISABLE_UPDATE_CHECK=1 \
  "$SCRIPT" --json live-room)
printf '%s' "$real_json" | /usr/bin/python3 -c '
import json, sys
room = json.load(sys.stdin)["rooms"][0]
assert room["id"].startswith("$")
assert room["metadata"]["driver"] == "codex"
assert room["metadata"]["state"] == "idle"
assert room["metadata"]["fresh"] is True
assert room["metadata"]["protected"] is True
assert room["metadata"]["owner"] == "Changed | Bot"
assert room["metadata"]["owner_id"] == "bot.changed"
'
real_owner_inspect=$(PATH="$REAL_BIN:/usr/bin:/bin" TMUX_REAL_BIN="$REAL_TMUX_BIN" TMUX_REAL_SOCKET="$REAL_TMUX_SOCKET" TMUX_ROOM_DISABLE_UPDATE_CHECK=1 "$SCRIPT" --inspect live-room)
assert_contains "$real_owner_inspect" "Changed | Bot"
# Reasserting an owner preserves its ID; changing the owner cannot retain an old ID.
PATH="$REAL_BIN:/usr/bin:/bin" TMUX_REAL_BIN="$REAL_TMUX_BIN" TMUX_REAL_SOCKET="$REAL_TMUX_SOCKET" TMUX_ROOM_DISABLE_UPDATE_CHECK=1 "$SCRIPT" --metadata live-room --owner "Changed | Bot" >/dev/null
[[ "$("$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" show-options -v -t live-room @tmux_room_owner_id)" == "bot.changed" ]] || fail "unchanged owner lost its ID"
PATH="$REAL_BIN:/usr/bin:/bin" TMUX_REAL_BIN="$REAL_TMUX_BIN" TMUX_REAL_SOCKET="$REAL_TMUX_SOCKET" TMUX_ROOM_DISABLE_UPDATE_CHECK=1 "$SCRIPT" --metadata live-room --owner "Replacement Bot" >/dev/null
[[ "$("$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" show-options -v -t live-room @tmux_room_owner)" == "Replacement Bot" ]] || fail "owner change was not stored"
[[ -z "$("$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" show-options -v -t live-room @tmux_room_owner_id)" ]] || fail "owner change retained the old ID"
PATH="$REAL_BIN:/usr/bin:/bin" TMUX_REAL_BIN="$REAL_TMUX_BIN" TMUX_REAL_SOCKET="$REAL_TMUX_SOCKET" TMUX_ROOM_DISABLE_UPDATE_CHECK=1 "$SCRIPT" --metadata live-room --owner "Changed | Bot" --owner-id bot.changed >/dev/null
real_owner_list=$(PATH="$REAL_BIN:/usr/bin:/bin" TMUX_REAL_BIN="$REAL_TMUX_BIN" TMUX_REAL_SOCKET="$REAL_TMUX_SOCKET" TMUX_ROOM_DISABLE_UPDATE_CHECK=1 COLUMNS=200 "$SCRIPT" --list)
assert_contains "$real_owner_list" "owner: Changed | Bot"
for owner_width in 40 80; do
  compact_owner_list=$(PATH="$REAL_BIN:/usr/bin:/bin" TMUX_REAL_BIN="$REAL_TMUX_BIN" TMUX_REAL_SOCKET="$REAL_TMUX_SOCKET" TMUX_ROOM_DISABLE_UPDATE_CHECK=1 TMUX_ROOM_COLUMNS="$owner_width" "$SCRIPT" --list)
  assert_contains "$compact_owner_list" "owner: Changed | Bot"
  assert_max_display_width "$compact_owner_list" "$owner_width"
done
long_owner="$(printf '%064d' 0)"
PATH="$REAL_BIN:/usr/bin:/bin" TMUX_REAL_BIN="$REAL_TMUX_BIN" TMUX_REAL_SOCKET="$REAL_TMUX_SOCKET" TMUX_ROOM_DISABLE_UPDATE_CHECK=1 "$SCRIPT" --metadata live-room --owner "$long_owner" --note "NEED ACK" >/dev/null
for owner_width in 40 80 110 120 200; do
  long_owner_list=$(PATH="$REAL_BIN:/usr/bin:/bin" TMUX_REAL_BIN="$REAL_TMUX_BIN" TMUX_REAL_SOCKET="$REAL_TMUX_SOCKET" TMUX_ROOM_DISABLE_UPDATE_CHECK=1 TMUX_ROOM_COLUMNS="$owner_width" "$SCRIPT" --list)
  assert_contains "$long_owner_list" "owner: "
  if ((owner_width >= 110)); then
    assert_contains "$long_owner_list" "NEED ACK"
  fi
  if ((owner_width < 76)); then
    assert_contains "$long_owner_list" "…"
    assert_not_contains "$long_owner_list" "$long_owner"
  fi
  assert_max_display_width "$long_owner_list" "$owner_width"
done
PATH="$REAL_BIN:/usr/bin:/bin" TMUX_REAL_BIN="$REAL_TMUX_BIN" TMUX_REAL_SOCKET="$REAL_TMUX_SOCKET" TMUX_ROOM_DISABLE_UPDATE_CHECK=1 "$SCRIPT" --metadata live-room --owner "" --owner-id "" >/dev/null
real_owner_clear=$(PATH="$REAL_BIN:/usr/bin:/bin" TMUX_REAL_BIN="$REAL_TMUX_BIN" TMUX_REAL_SOCKET="$REAL_TMUX_SOCKET" TMUX_ROOM_DISABLE_UPDATE_CHECK=1 "$SCRIPT" --json live-room)
printf '%s' "$real_owner_clear" | /usr/bin/python3 -c 'import json,sys; m=json.load(sys.stdin)["rooms"][0]["metadata"]; assert m["owner"] == m["owner_id"] == ""'

real_rename=$(PATH="$REAL_BIN:/usr/bin:/bin" TMUX_REAL_BIN="$REAL_TMUX_BIN" TMUX_REAL_SOCKET="$REAL_TMUX_SOCKET" TMUX_ROOM_DISABLE_UPDATE_CHECK=1 \
  "$SCRIPT" --rename live-room renamed-room)
assert_contains "$real_rename" "Renamed room: live-room to renamed-room"
real_protected=$(PATH="$REAL_BIN:/usr/bin:/bin" TMUX_REAL_BIN="$REAL_TMUX_BIN" TMUX_REAL_SOCKET="$REAL_TMUX_SOCKET" TMUX_ROOM_DISABLE_UPDATE_CHECK=1 \
  "$SCRIPT" --kill renamed-room 2>&1 || true)
assert_contains "$real_protected" "Kill refused: room is protected"

"$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" set-option -g @tmux_room_pinned 1
"$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" set-option -g @tmux_room_protected 1
PATH="$REAL_BIN:/usr/bin:/bin" TMUX_REAL_BIN="$REAL_TMUX_BIN" TMUX_REAL_SOCKET="$REAL_TMUX_SOCKET" TMUX_ROOM_DISABLE_UPDATE_CHECK=1 \
  "$SCRIPT" --metadata renamed-room --unpinned --unprotected >/dev/null
[[ "$("$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" show-options -v -t renamed-room @tmux_room_pinned)" == "0" ]] || \
  fail "real unpinned flag inherited the global default"
[[ "$("$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" show-options -v -t renamed-room @tmux_room_protected)" == "0" ]] || \
  fail "real unprotected flag inherited the global default"
[[ "$("$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" show-options -gv @tmux_room_pinned)" == "1" ]] || \
  fail "real unpinned update changed the global default"
[[ "$("$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" show-options -gv @tmux_room_protected)" == "1" ]] || \
  fail "real unprotected update changed the global default"
"$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" set-option -gu @tmux_room_pinned
"$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" set-option -gu @tmux_room_protected
real_boundary=$(printf 'boundary-room\nKILL\n' | PATH="$REAL_BIN:/usr/bin:/bin" TMUX_REAL_BIN="$REAL_TMUX_BIN" \
  TMUX_REAL_SOCKET="$REAL_TMUX_SOCKET" TMUX_REAL_PROTECT_ON_IF=1 TMUX_ROOM_DISABLE_UPDATE_CHECK=1 \
  "$SCRIPT" --kill boundary-room 2>&1 || true)
assert_contains "$real_boundary" "final tmux protection predicate blocked termination"
"$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" has-session -t boundary-room 2>/dev/null || fail "real tmux boundary mutation did not preserve the room"
[[ "$("$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" show-options -v -t boundary-room @tmux_room_protected)" == "1" ]] || \
  fail "real tmux boundary mutation was not observed"
"$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" kill-session -t boundary-room

real_kill=$(printf 'renamed-room\nKILL\n' | PATH="$REAL_BIN:/usr/bin:/bin" TMUX_REAL_BIN="$REAL_TMUX_BIN" TMUX_REAL_SOCKET="$REAL_TMUX_SOCKET" TMUX_ROOM_DISABLE_UPDATE_CHECK=1 \
  "$SCRIPT" --kill renamed-room)
assert_contains "$real_kill" "Killed room: renamed-room"
real_pipe_kill=$(printf 'a|b\nKILL\n' | PATH="$REAL_BIN:/usr/bin:/bin" TMUX_REAL_BIN="$REAL_TMUX_BIN" TMUX_REAL_SOCKET="$REAL_TMUX_SOCKET" TMUX_ROOM_DISABLE_UPDATE_CHECK=1 \
  "$SCRIPT" --kill 'a|b')
assert_contains "$real_pipe_kill" "Killed room: a|b"

# --- client/project emoji map -------------------------------------------------
"$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" new-session -d -s natural-catch-pdp -c "$MOCK/workspace"
"$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" new-session -d -s naturalcatchers -c "$MOCK/workspace"
EMOJI_FILE="$MOCK/emoji-map"
cat > "$EMOJI_FILE" <<'EMOJI'
# comment line is ignored
natural-catch  🐟
airline        ✈   # a trailing inline comment must not join the glyph
   
bad-line-without-glyph
EMOJI

emoji_run() {
  PATH="$REAL_BIN:/usr/bin:/bin" TMUX_REAL_BIN="$REAL_TMUX_BIN" TMUX_REAL_SOCKET="$REAL_TMUX_SOCKET"     TMUX_ROOM_DISABLE_UPDATE_CHECK=1 TMUX_ROOM_EMOJI_FILE="$1" COLUMNS=200 "$SCRIPT" --list
}

"$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" new-session -d -s airline-ops -c "$MOCK/workspace"
emoji_listing=$(emoji_run "$EMOJI_FILE")
assert_contains "$emoji_listing" "🐟 natural-catch-pdp"
# a bare ambiguous-width glyph is pinned to emoji presentation so columns hold
assert_contains "$emoji_listing" "✈️ airline-ops"
# every rendered row must put the MODEL column in the same place
printf '%s' "$emoji_listing" | /usr/bin/python3 -c '
import sys, unicodedata
VS16 = "️"
ZERO = frozenset([0x200D, 0x20E3] + list(range(0xFE00, 0xFE10)) + list(range(0x1F3FB, 0x1F400)))

def width(value):
    total = 0
    for i, ch in enumerate(value):
        point = ord(ch)
        if unicodedata.combining(ch) or point in ZERO:
            continue
        if value[i + 1:i + 2] == VS16 or unicodedata.east_asian_width(ch) in ("W", "F"):
            total += 2
        else:
            total += 2 if 0x1F300 <= point <= 0x1FAFF else 1
    return total

starts = {width(l[:l.index("unknown")]) for l in sys.stdin.read().splitlines() if "unknown" in l}
if len(starts) != 1:
    raise SystemExit("emoji rows misaligned the MODEL column: %r" % sorted(starts))
' || fail "emoji rows misaligned the table columns"
# prefix must end on a non-alphanumeric boundary, so naturalcatchers stays bare
case "$emoji_listing" in
  *"🐟 naturalcatchers"*) fail "emoji prefix matched across a word boundary";;
esac
assert_contains "$emoji_listing" "naturalcatchers"
assert_max_display_width "$emoji_listing" 200

# the emoji is display only: json and inspect keep the real room name
emoji_json=$(PATH="$REAL_BIN:/usr/bin:/bin" TMUX_REAL_BIN="$REAL_TMUX_BIN" TMUX_REAL_SOCKET="$REAL_TMUX_SOCKET"   TMUX_ROOM_DISABLE_UPDATE_CHECK=1 TMUX_ROOM_EMOJI_FILE="$EMOJI_FILE" "$SCRIPT" --json natural-catch-pdp)
printf '%s' "$emoji_json" | /usr/bin/python3 -c 'import json,sys; assert json.load(sys.stdin)["rooms"][0]["name"] == "natural-catch-pdp"'

# a missing map file renders plain names instead of failing
emoji_missing=$(emoji_run "$MOCK/no-such-emoji-file")
assert_contains "$emoji_missing" "natural-catch-pdp"
case "$emoji_missing" in
  *"🐟"*) fail "missing emoji map still produced a glyph";;
esac

"$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" kill-session -t airline-ops
"$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" kill-session -t natural-catch-pdp
"$REAL_TMUX_BIN" -L "$REAL_TMUX_SOCKET" kill-session -t naturalcatchers

REAL_TMUX_SOCKET=""

python3 "$(dirname "$SCRIPT")/../tests/test_watch.py"

python3 "$ROOT/tests/test_picker.py"

echo "tests passed"
