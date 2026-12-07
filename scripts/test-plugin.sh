#!/bin/bash
# Exercise the packaged plugin against disposable Git, Rex and install targets.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
repo="$work/repo"
tree="$work/project"
git init -q "$repo"
commit() { git -C "$1" -c user.name=Test -c user.email=test@example.invalid -c commit.gpgsign=false commit -qm fixture --allow-empty; }
commit "$repo"
git -C "$repo" worktree add -q --detach "$tree" HEAD
commit "$tree"

mkdir "$work/bin"
export RAPTOR_REX_CLI="$work/bin/rex" FIXTURE_TREE="$tree" FIXTURE_LOG="$work/rex.log"
cat > "$RAPTOR_REX_CLI" <<'SH'
#!/bin/bash
printf '%s\n' "$*" >> "$FIXTURE_LOG"
shift
case "$1 $2" in
  "api call")
    case "$3" in
      client.list) echo '{"clients":[{"client_id":"C1","info":{"kind":"app","label":"other"}},{"client_id":"C2","info":{"kind":"app","label":"studio"}}]}' ;;
      com.superlogical.terminal.process) jq -nc --arg d "$FIXTURE_TREE" --arg p "$4" '{foreground:{cwd:(if ($p|fromjson).session_id=="right" then $d else "/elsewhere/project" end)}}' ;;
      *) exit 1 ;;
    esac ;;
  "ls --json") echo '{"sessions":[{"session_id":"wrong","label":"project"},{"session_id":"right","label":"project"}]}' ;;
  "session inspect") echo '{"active_window_id":"W","windows":[{"window_id":"W","focused_block_id":"B"}]}' ;;
  "-C C2") exit 0 ;;
  *) exit 1 ;;
esac
SH
chmod +x "$RAPTOR_REX_CLI"
run_helper() { TERM=dumb bash "$root/raptor-worktrees.sh" "$repo" "$@" > "$work/response" 2>&1; }
run_helper id C2 <<< $'delete 2\ny\n\n'
test -d "$tree"
grep -q 'has no branch or tag' "$work/response"
for kind in id label; do
  ref=C2
  [[ $kind != label ]] || ref=studio
  run_helper "$kind" "$ref" <<< '2'
  grep -q -- '-C C2 do session.select session_id=right' "$FIXTURE_LOG"
  if grep -q -- 'new --json\|-C C1 do' "$FIXTURE_LOG"; then exit 1; fi
  : > "$FIXTURE_LOG"
done
run_helper label unknown <<< $'2\n\n\n'
grep -q 'Could not identify the requesting Rex app' "$work/response"
if grep -q -- 'session.select\|new --json' "$FIXTURE_LOG"; then exit 1; fi
git -C "$tree" tag saved
mkdir "$tree/scratch"
printf 'original contents\n' > "$tree/scratch/old"
: > "$work/response"
run_helper id C2 < <(
  printf 'delete 2\n'
  for ((attempt = 0; attempt < 100; attempt++)); do
    if grep -qF '?? scratch/' "$work/response"; then
      printf 'added during confirmation\n' > "$tree/scratch/new"
      break
    fi
    sleep 0.05
  done
  printf 'DELETE\n\n\n'
)
grep -q 'Worktree changed during confirmation' "$work/response"
test -f "$tree/scratch/new"
run_helper id C2 <<< $'delete 2\nDELETE\n\n'
test ! -e "$tree"

src="$work/source"
plugin="$work/plugin"
mkdir -p "$src/scripts/lib" "$src/dist" "$work/home" "$plugin"
cp "$root/scripts/install-macos.sh" "$src/scripts/"
cp "$root/scripts/lib/macos-common.sh" "$src/scripts/lib/"
cp "$root/init.lua" "$root/raptor-worktrees.sh" "$src/"
touch "$src/dist/raptor"
for command in launchctl pkill; do
  printf '#!/bin/sh\nexit 0\n' > "$work/bin/$command"
  chmod +x "$work/bin/$command"
done
install_fixture() {
  env HOME="$work/home" PATH="$work/bin:$PATH" PREFIX="$work/prefix" DIST_DIR="$src/dist" \
    REX_PLUGIN_DIR="$1" bash "$src/scripts/install-macos.sh" > "$work/install.log"
}
install_fixture "$plugin"
cmp "$src/init.lua" "$plugin/init.lua"
printf '\n-- upgraded\n' >> "$src/init.lua"
install_fixture "$plugin"
cmp "$src/init.lua" "$plugin/init.lua"
printf 'user changes\n' > "$plugin/init.lua"
install_fixture "$plugin"
grep -qx 'user changes' "$plugin/init.lua"
mkdir "$work/unmarked"
printf 'keep me\n' > "$work/unmarked/init.lua"
ln -s "$work/unmarked/init.lua" "$work/unmarked/raptor-worktrees.sh"
install_fixture "$work/unmarked"
grep -qx 'keep me' "$work/unmarked/init.lua"
test -L "$work/unmarked/raptor-worktrees.sh"
mkdir "$work/links"
ln -s "$work/unmarked/init.lua" "$work/links/init.lua"
ln -s "$work/unmarked/init.lua" "$work/links/.raptor-worktrees-installed-sha256"
install_fixture "$work/links"
test -L "$work/links/init.lua"
test ! -e "$work/links/raptor-worktrees.sh"
grep -qx 'keep me' "$work/unmarked/init.lua"
install_fixture "$src"
test ! -e "$src/.raptor-installed-sha256"
test ! -e "$src/.raptor-worktrees-installed-sha256"
printf 'Plugin checks passed for worktree deletion, session selection and installer ownership.\n'
