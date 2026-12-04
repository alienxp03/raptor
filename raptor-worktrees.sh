#!/bin/bash
# Raptor worktree list for the focused pane's repository. The raptor_worktrees
# action in init.lua runs it in a split below that pane, on the machine that
# owns the pane: this Mac, or a remote Rex host (passed inline, nothing to install).
# Usage: raptor-worktrees.sh <dir>
# Needs bash, git and jq; opening a worktree also needs the rex CLI.
# RAPTOR_REX_CLI overrides the Rex CLI path.
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:${PATH:-}"
REX=${RAPTOR_REX_CLI:-"$HOME/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex"}
[ -x "$REX" ] || REX=$(command -v rex || echo rex)
origin_dir=${1:-}
client_kind=${2:-single}
client_ref=${3:-}
if [[ -z ${2:-} && -n ${REX_CLIENT:-} ]]; then client_kind=id; client_ref=$REX_CLIENT; fi

host_name=$(hostname -s 2>/dev/null || hostname)
where_label=$host_name; [ "$(uname -s)" = Darwin ] && where_label="This Mac"

# Inside a Rex pane, REX_SERVER already names this host's server.
rexcli() { "$REX" --autostart=false "$@"; }
app_client() {
  local kind=$1 reference=$2
  rexcli api call client.list '{"kinds":["app"]}' | jq -er --arg kind "$kind" --arg ref "$reference" '
    [.clients[]? | select(.info.kind == "app") |
      select(if $kind == "id" then .client_id == $ref
             elif $kind == "label" then .info.label == $ref
             else $kind == "single" end)] |
    select(length == 1 and .[0].connection_state != "lost") | .[0].client_id | select(length > 0)'
}

session_for_directory() {
  local path=$1 name=$2 listing candidates sid window block payload cwd requested
  listing=$(rexcli ls --json) || return 1
  candidates=$(jq -er --arg name "$name" '.sessions | arrays | map(select(.label == $name).session_id) | join("\n")' <<< "$listing") || return 1
  requested=$(cd -P -- "$path" && pwd -P) || return 1
  while IFS= read -r sid; do
    [[ -n $sid ]] || continue
    window=$(rexcli session inspect "$sid" --json) || continue
    block=$(jq -er '.active_window_id as $active | .windows[] | select(.window_id == $active) | .focused_block_id // empty' <<< "$window") || continue
    payload=$(jq -nc --arg s "$sid" --arg b "$block" '{session_id:$s, block_id:$b, args:{}}') || return 1
    cwd=$(rexcli api call com.superlogical.terminal.process "$payload" | jq -er '.foreground.cwd // empty') || continue
    [[ $cwd = /* ]] && [[ $(cd -P -- "$cwd" && pwd -P) == "$requested" ]] || continue
    printf '%s\n' "$sid"
    return 0
  done <<< "$candidates"
  return 0
}
pause() { read -rp "Press Enter to close. " _ || true; }
no_worktrees() { printf 'No git worktrees on %s in %s\n\n' "$host_name" "$origin_dir"; pause; exit 0; }

if [ -z "$origin_dir" ]; then printf 'Could not tell which folder this pane is in on %s.\n\n' "$host_name"; pause; exit 0; fi
cd "$origin_dir" 2>/dev/null && git rev-parse --show-toplevel >/dev/null 2>&1 || no_worktrees

rows=()
while IFS= read -r line; do rows+=("$line"); done < <(
  { git worktree list --porcelain; echo; } | awk '/^worktree /{p=substr($0,10)} /^branch /{b=substr($0,8); sub("refs/heads/","",b)} /^detached/{b="(detached)"} /^$/{if(p!=""){print p "\t" b "\t" (n++?"":"main")} p=""; b=""}')
[ ${#rows[@]} -le 1 ] && no_worktrees
repo_name=$(basename "${rows[0]%%$'\t'*}")

label() { local p b m short; IFS=$'\t' read -r p b m <<< "$1"
  short=$(printf '%s' "$p" | sed -E 's#^(/Users|/home)/[^/]+#~#')
  printf '%-26s %-22s %s%s' "$(basename "$p")" "[$b]" "$short" "${m:+  (main checkout)}"; }

checked_head() {
  local p=$1 head ref retained
  head=$(git -C "$p" rev-parse --verify 'HEAD^{commit}') || return 1
  if ref=$(git -C "$p" symbolic-ref -q HEAD); then
    [[ $ref == refs/heads/* ]] || return 1
  else
    [[ $? == 1 ]] || return 1
    retained=$(git -C "$p" for-each-ref --count=1 --contains="$head" --format='%(refname)' refs/heads refs/remotes refs/tags) || return 1
    if [[ -z $retained ]]; then
      printf 'Detached commit %s has no branch or tag. Save it to a branch before removing this worktree.\n' "$head" >&2
      return 1
    fi
    ref="(detached)"
  fi
  printf '%s\t%s\n' "$head" "$ref"
}

worktree_snapshot() (
  set -o pipefail
  cd -- "$1" || return 1
  # Capture staged contents and the raw files that the status lists. Archive
  # whole untracked directories so new files under an existing row are visible.
  git ls-files --stage -z | git hash-object --stdin || return 1
  git status --porcelain=v1 -z --ignored=matching --no-renames |
    while IFS= read -r -d '' row; do
      path=${row:3}
      path=${path%/}
      if [[ -e $path || -L $path ]]; then printf '%s\0' "$path"; fi
    done | tar -cf - --null -T - | git hash-object --stdin
)

delete_row() { # delete_row <row>
  local p b m main dirty force="" ans before after current_dirty snapshot="" current_snapshot=""
  IFS=$'\t' read -r p b m <<< "$1"
  if [ -n "$m" ]; then echo "That is the main checkout of its repository. Only extra worktrees can be deleted."; pause; return 1; fi
  main=${rows[0]%%$'\t'*}
  before=$(checked_head "$p") || { echo "Could not safely remove this worktree."; pause; return 1; }
  b=${before#*$'\t'}
  b=${b#refs/heads/}
  echo; printf 'Delete worktree %s on %s\n  branch: %s\n  repo:   %s\n' "$p" "$where_label" "$b" "$main"
  dirty=$(git -C "$p" status --porcelain --ignored=matching) || { pause; return 1; }
  if [ -n "$dirty" ]; then
    snapshot=$(worktree_snapshot "$p") || { echo "Could not read the worktree contents."; pause; return 1; }
    echo; echo "These modified, untracked or ignored files will be lost:"; printf '%s\n' "$dirty" | sed 's/^/  /'
    read -rp "Type DELETE to remove it anyway: " ans || return 1
    [ "$ans" = DELETE ] || { echo "Cancelled."; sleep 1; return 1; }
    force=--force
  else
    read -rp "Delete it? [y/N] " ans || return 1
    case "$ans" in y|Y|yes|YES) ;; *) echo "Cancelled."; sleep 1; return 1;; esac
  fi
  after=$(checked_head "$p") && current_dirty=$(git -C "$p" status --porcelain --ignored=matching) || { pause; return 1; }
  if [[ -n $force ]]; then
    current_snapshot=$(worktree_snapshot "$p") || { echo "Could not recheck the worktree contents."; pause; return 1; }
  fi
  if [[ $after != "$before" || $current_dirty != "$dirty" || $current_snapshot != "$snapshot" ]]; then
    echo "Worktree changed during confirmation. Review it again."; pause; return 1
  fi
  if ! git -C "$main" worktree remove $force "$p"; then pause; return 1; fi
  echo "Removed $p."
  case "$b" in ""|"(detached)") ;; *)
    read -rp "Also delete branch $b? Only works if it is merged. [y/N] " ans || ans=""
    case "$ans" in y|Y|yes|YES) git -C "$main" branch -d "$b" || echo "Branch kept.";; esac;;
  esac
  sleep 1
  return 0
}

query=""
while :; do
  matches=()
  for r in "${rows[@]}"; do
    line=$(label "$r"); ok=1
    for w in $query; do printf '%s' "$line" | grep -qiF -- "$w" || { ok=0; break; }; done
    [ $ok = 1 ] && matches+=("$r")
  done
  clear
  printf 'Worktrees of %s on %s  (%d of %d)\n' "$repo_name" "$where_label" "${#matches[@]}" "${#rows[@]}"
  [ -n "$query" ] && printf 'Search: %s\n' "$query"
  echo
  max=$(( $(tput lines 2>/dev/null || echo 24) - 7 )); [ $max -lt 5 ] && max=5
  i=0
  for r in "${matches[@]}"; do i=$((i+1)); [ $i -gt $max ] && { echo "   ... $(( ${#matches[@]} - max )) more, search to narrow"; break; }; printf '%3d  %s\n' "$i" "$(label "$r")"; done
  echo
  read -rp "Search, a number to open, delete <number> to delete, Enter to close: " input || exit 0
  [ -z "$input" ] && exit 0
  if [[ "$input" =~ ^[0-9]+$ ]] && [ "$input" -ge 1 ] && [ "$input" -le ${#matches[@]} ]; then
    p=${matches[$((input-1))]%%$'\t'*}
    name=$(basename "$p")
    printf 'Opening %s...\n' "$name"
    if ! client=$(app_client "$client_kind" "$client_ref"); then
      echo "Could not identify the requesting Rex app on this host."; pause; continue
    fi
    sid=$(session_for_directory "$p" "$name") || { echo "Could not inspect Rex sessions."; pause; continue; }
    if [[ -z $sid ]]; then
      sid=$(rexcli new --json -c "$p" "$name" | jq -er '.session_id // empty') || { echo "Could not create a session for $p."; pause; continue; }
    fi
    if ! rexcli -C "$client" do session.select session_id="$sid" >/dev/null; then echo "Could not select $p."; pause; continue; fi
    exit 0
  fi
  if [[ "$input" =~ ^[dD][eE][lL][eE][tT][eE][[:space:]]+([0-9]+)$ ]]; then
    n=${BASH_REMATCH[1]}
    if [ "$n" -ge 1 ] && [ "$n" -le ${#matches[@]} ]; then
      target=${matches[$((n-1))]}
      if delete_row "$target"; then
        kept=(); for r in "${rows[@]}"; do [ "$r" = "$target" ] || kept+=("$r"); done; rows=("${kept[@]}")
        [ ${#rows[@]} -le 1 ] && no_worktrees
      fi
    fi
    continue
  fi
  query=$input
done
