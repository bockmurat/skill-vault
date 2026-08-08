#!/bin/bash
# vault.sh — lazy-load ALL Claude Code skills and plugin skills.
#
# Everything is automatic: `sweep` (run by a SessionStart hook) moves every
# user skill AND every enabled plugin's skills into the vault, leaves a
# ~10-token same-name stub so /name keeps working, and rebuilds INDEX.md —
# the lookup database the agent consults for open tasks. Plugins are NEVER
# disabled: their MCP servers, hooks, and commands keep working; only their
# skill descriptions leave the session context.
#
# Usage:
#   vault.sh sweep                 # vault everything (SessionStart hook runs this)
#   vault.sh restore <skill-name>  # pin a skill back to always-loaded (sweep skips it)
#   vault.sh purge <skill-name>    # DELETE a dead skill permanently
#   vault.sh list                  # show vaulted skills
#   vault.sh reindex               # rebuild INDEX.md + stubs
#   vault.sh audit                 # per-skill last-use, to find dead skills
#   vault.sh uninstall             # restore everything, remove hook + dispatcher
set -euo pipefail

SKILLS="${CLAUDE_SKILLS_DIR:-$HOME/.claude/skills}"
VAULT="${CLAUDE_VAULT_DIR:-$HOME/.claude/skill-vault}"
SETTINGS="${CLAUDE_SETTINGS_FILE:-$HOME/.claude/settings.json}"
INSTALLED="${CLAUDE_INSTALLED_PLUGINS_FILE:-$HOME/.claude/plugins/installed_plugins.json}"
DISPATCHER="$SKILLS/skill-vault/SKILL.md"
INDEX="$VAULT/INDEX.md"
KEEP_FILE="$VAULT/KEEP.txt"
MANIFEST="$VAULT/PLUGIN_SKILLS.tsv"   # original-path <TAB> vault-path (for restore)
PVAULT="$VAULT/_plugins"

mkdir -p "$VAULT"

STUB_MARK='<!-- skill-vault-stub -->'

is_stub() { grep -q "$STUB_MARK" "$1/SKILL.md" 2>/dev/null; }

mtime() { stat -f %m "$1" 2>/dev/null || stat -c %Y "$1" 2>/dev/null; }

kept() { grep -qx "$1" "$KEEP_FILE" 2>/dev/null; }

# Extract one frontmatter field (name|description) from a SKILL.md.
# Handles: plain, quoted, and block-scalar (>-, |) YAML values.
frontmatter() { # $1=file $2=field
  awk -v field="$2" '
    /^---[ ]*$/ { fence++; if (fence > 1) exit; next }
    fence != 1 { next }
    $0 ~ "^" field ":" {
      val = $0; sub("^" field ":[ ]*", "", val)
      if (val ~ /^[>|][+-]?[ ]*$/) { grab = 1; val = ""; next }
      print val; exit
    }
    grab && /^[ ]/ { line = $0; gsub(/^[ ]+/, "", line); out = out (out == "" ? "" : " ") line; next }
    grab { print out; exit }
    END { if (grab && out != "") print out }
  ' "$1" | sed -e 's/^"//' -e 's/"$//' -e "s/^'//" -e "s/'\$//"
}

# ---------------------------------------------------------------------------
# ASCII snake spinner: green snake slithers toward a red apple, then chomps.
# Body wave pattern scrolls each frame so it visibly slithers, not a line.
snake_spin() {
  local i=0 j gap body c mouth
  printf '\033[?25l' >&2
  while :; do
    gap=$(( 11 - i % 12 ))
    body=""
    for (( j = 0; j < 9; j++ )); do
      case $(( (j + i) % 4 )) in
        0) c='_' ;; 1) c='.' ;; 2) c='~' ;; 3) c='.' ;;
      esac
      body="$body$c"
    done
    if [ "$gap" -eq 0 ]; then
      printf '\r  \033[1;32m%sO<\033[0m\033[1;31m@\033[0m *chomp*  scanning...\033[K' "$body" >&2
    else
      if [ $(( i % 2 )) -eq 0 ]; then mouth='<'; else mouth='-'; fi
      printf '\r  \033[1;32m%so%s\033[0m%*s\033[1;31m@\033[0m  scanning...\033[K' "$body" "$mouth" "$gap" '' >&2
    fi
    sleep 0.12
    i=$(( i + 1 ))
  done
}

spin_start() {
  SPIN_PID=""
  [ -t 2 ] || return 0
  snake_spin &
  SPIN_PID=$!
}

spin_stop() {
  [ -n "${SPIN_PID:-}" ] || return 0
  kill "$SPIN_PID" 2>/dev/null; wait "$SPIN_PID" 2>/dev/null || true
  printf '\r\033[K\033[?25h' >&2
  SPIN_PID=""
}

# ---------------------------------------------------------------------------
# Stubs: a same-name skill with a generic description stays in ~/.claude/skills
# so /name invocation and autocomplete keep working. Relevance for open tasks
# lives in INDEX.md, never in the stub.
write_stub() { # $1=name $2=real-skill-path
  local dir="$SKILLS/$1"
  if [ -d "$dir" ] && ! is_stub "$dir"; then return 0; fi  # never clobber a real skill
  mkdir -p "$dir"
  cat > "$dir/SKILL.md" <<EOF
---
name: $1
description: Vaulted; loads on use.
---
$STUB_MARK
Vaulted skill. Read $2 and follow it exactly as this skill's instructions.
Resolve relative paths (scripts, references, assets) against $(dirname "$2")/.
User arguments, if any: \$ARGUMENTS
EOF
}

# ---------------------------------------------------------------------------
reindex() {
  local count=0 n d f pid
  # entries: name \t path \t description
  local entries=""
  for f in "$VAULT"/*/SKILL.md; do
    [ -f "$f" ] || continue
    n=$(frontmatter "$f" name); [ -n "$n" ] || n=$(basename "$(dirname "$f")")
    d=$(frontmatter "$f" description | cut -c1-400 | tr '\t' ' ')
    entries="$entries$n	$f	$d
"
  done
  for f in "$PVAULT"/*/*/SKILL.md; do
    [ -f "$f" ] || continue
    n=$(frontmatter "$f" name); [ -n "$n" ] || n=$(basename "$(dirname "$f")")
    d=$(frontmatter "$f" description | cut -c1-400 | tr '\t' ' ')
    pid=$(basename "$(dirname "$(dirname "$f")")")
    entries="$entries$n	$f	[from plugin $pid] $d
"
  done

  {
    echo "# Vaulted skills index"
    echo
    echo "Read the SKILL.md of a matching skill and follow it as if it were a loaded skill."
    echo
    printf '%s' "$entries" | while IFS=$'\t' read -r n f d; do
      [ -n "$n" ] || continue
      echo "## $n"
      echo "- path: $f"
      echo "- $d"
      echo
    done
  } > "$INDEX"

  # create/refresh stubs
  while IFS=$'\t' read -r n f d; do
    [ -n "$n" ] || continue
    write_stub "$n" "$f"
    count=$((count+1))
  done <<< "$entries"

  # drop stale stubs (vault entry gone)
  for dir in "$SKILLS"/*/; do
    [ -d "$dir" ] || continue
    n=$(basename "$dir")
    [ "$n" = "skill-vault" ] && continue
    is_stub "$dir" || continue
    printf '%s' "$entries" | cut -f1 | grep -qx "$n" || rm -rf "$dir"
  done

  echo "Indexed $count vaulted skill(s) -> $INDEX"
}

# ---------------------------------------------------------------------------
# Move every user skill into the vault. Skips the dispatcher, stubs, and
# pinned skills (KEEP.txt).
sweep_user() {
  local n d
  for d in "$SKILLS"/*/; do
    [ -f "$d/SKILL.md" ] || continue
    n=$(basename "$d")
    [ "$n" = "skill-vault" ] && continue
    is_stub "$SKILLS/$n" && continue
    kept "$n" && continue
    if [ -e "$VAULT/$n" ]; then
      rm -rf "${VAULT:?}/$n"   # skill reappeared (e.g. reinstalled): newest wins
    fi
    mv "$SKILLS/$n" "$VAULT/$n" && SWEPT=$((SWEPT+1))
  done
}

# Move every ENABLED plugin's skill dirs into the vault. The plugin itself
# stays enabled — MCP servers, hooks, and commands keep working. Only the
# skills leave the plugin dir (so their descriptions leave the context).
# A plugin update that brings files back is re-swept next session.
sweep_plugins() {
  command -v jq >/dev/null || return 0
  [ -f "$INSTALLED" ] || return 0
  local id ppath sdir n dest f
  while IFS=$'\t' read -r id ppath; do
    [ -n "$id" ] && [ -d "$ppath" ] || continue
    if [ -f "$SETTINGS" ]; then
      [ "$(jq -r --arg id "$id" '.enabledPlugins[$id] // true' "$SETTINGS")" = "false" ] && continue
    fi
    while IFS= read -r f; do
      sdir=$(dirname "$f")
      n=$(basename "$sdir")
      kept "$n" && continue
      dest="$PVAULT/$id/$n"
      mkdir -p "$PVAULT/$id"
      if [ -e "$dest" ]; then
        rm -rf "$dest"           # plugin updated: newest version wins
      else
        printf '%s\t%s\n' "$sdir" "$dest" >> "$MANIFEST"
      fi
      mv "$sdir" "$dest" && SWEPT=$((SWEPT+1))
    done < <(find "$ppath" -maxdepth 4 -name SKILL.md 2>/dev/null | sort)
  done < <(jq -r '.plugins | to_entries[] | "\(.key)\t\(.value[0].installPath // empty)"' "$INSTALLED" 2>/dev/null)
}

sweep() { # $1 = "verbose" | "quiet"
  SWEPT=0
  sweep_user
  sweep_plugins
  if [ "$SWEPT" -gt 0 ] || [ "$1" = "verbose" ]; then
    [ "$1" = "verbose" ] && echo "Vaulted $SWEPT skill(s)."
    if [ "$1" = "verbose" ]; then reindex; else reindex >/dev/null; fi
  fi
}

# ---------------------------------------------------------------------------
audit() {
  # Scan Claude Code session transcripts for Skill invocations per skill.
  # Approximation: last-use = mtime of newest transcript mentioning the skill.
  # Single pass over all transcripts, then per-file mtime for the few that match.
  local proj="${CLAUDE_PROJECTS_DIR:-$HOME/.claude/projects}" now n days
  now=$(date +%s)
  [ -d "$proj" ] || { echo "no transcripts dir: $proj"; return 1; }
  echo "Skill usage (from session transcripts in $proj):"
  echo

  # name<TAB>newest-mtime for every skill ever invoked, one grep pass total
  local summary f
  spin_start
  trap spin_stop EXIT INT TERM
  summary=$(grep -ro --include='*.jsonl' -E '"skill" ?: ?"[^"]+"' "$proj" 2>/dev/null \
    | sed -E 's/^(.*):"skill" ?: ?"([^"]+)"$/\1\t\2/' | sort -u \
    | while IFS=$'\t' read -r f n; do
        [ -n "$f" ] && [ -n "$n" ] || continue
        printf '%s\t%s\n' "$n" "$(mtime "$f")"
      done \
    | awk -F'\t' '$2 > max[$1] { max[$1] = $2 } END { for (k in max) print k "\t" max[k] }')
  spin_stop

  for d in "$SKILLS"/*/ "$VAULT"/*/ "$PVAULT"/*/*/; do
    [ -f "$d/SKILL.md" ] || continue
    n=$(basename "$d")
    [ "$n" = "skill-vault" ] && continue
    is_stub "$d" && continue
    local newest
    newest=$(printf '%s\n' "$summary" | awk -F'\t' -v n="$n" '$1 == n { print $2 }')
    newest=${newest:-0}
    if [ "$newest" -eq 0 ]; then
      printf '%s\tnever used\n' "$n"
    else
      days=$(( (now - newest) / 86400 ))
      printf '%s\tlast used %sd ago\n' "$n" "$days"
    fi
  done | sort -t$'\t' -k2 | awk -F'\t' '{
    mark = ""
    if ($2 == "never used") mark = "  <- purge candidate"
    else { d = $2; gsub(/[^0-9]/, "", d); if (d + 0 > 30) mark = "  <- purge candidate" }
    printf "  %-28s %s%s\n", $1, $2, mark
  }'
  echo
  echo "Delete dead skills with: vault.sh purge <name> (everything else is already lazy)"
  echo "Note: transcripts only go back as far as your retained session history."
}

# ---------------------------------------------------------------------------
restore_plugin_skill() { # $1=name -> 0 if handled
  [ -f "$MANIFEST" ] || return 1
  local orig dest
  while IFS=$'\t' read -r orig dest; do
    [ "$(basename "$dest")" = "$1" ] || continue
    [ -d "$dest" ] || continue
    mkdir -p "$(dirname "$orig")"
    if [ -e "$orig" ]; then rm -rf "$dest"; else mv "$dest" "$orig"; fi
    grep -v "	$dest\$" "$MANIFEST" > "$MANIFEST.tmp" || true
    mv "$MANIFEST.tmp" "$MANIFEST"
    return 0
  done < "$MANIFEST"
  return 1
}

case "${1:-}" in
  sweep)
    sweep quiet
    ;;
  add)
    # kept for compatibility; sweep is the real mechanism
    if [ "${2:-}" = "--all" ]; then sweep verbose; else
      [ -n "${2:-}" ] || { echo "usage: vault.sh add <skill-name>|--all"; exit 1; }
      [ -d "$SKILLS/$2" ] || { echo "no such skill: $SKILLS/$2"; exit 1; }
      [ "$2" = "skill-vault" ] && { echo "refusing to vault the dispatcher"; exit 1; }
      is_stub "$SKILLS/$2" && { echo "already vaulted (stub present): $2"; exit 1; }
      mv "$SKILLS/$2" "$VAULT/$2"
      grep -vx "$2" "$KEEP_FILE" 2>/dev/null > "$KEEP_FILE.tmp" || true
      mv "$KEEP_FILE.tmp" "$KEEP_FILE"
      reindex
    fi
    ;;
  restore)
    [ -n "${2:-}" ] || { echo "usage: vault.sh restore <skill-name>"; exit 1; }
    if [ -d "$VAULT/$2" ]; then
      is_stub "$SKILLS/$2" && rm -rf "${SKILLS:?}/$2"
      mv "$VAULT/$2" "$SKILLS/$2"
    elif restore_plugin_skill "$2"; then
      is_stub "$SKILLS/$2" && rm -rf "${SKILLS:?}/$2"
    else
      echo "not vaulted: $2"; exit 1
    fi
    kept "$2" || echo "$2" >> "$KEEP_FILE"
    reindex
    ;;
  purge)
    [ -n "${2:-}" ] || { echo "usage: vault.sh purge <skill-name>"; exit 1; }
    [ "$2" = "skill-vault" ] && { echo "refusing to purge the dispatcher"; exit 1; }
    if [ -d "$VAULT/$2" ]; then
      rm -rf "${VAULT:?}/$2"
    elif ls -d "$PVAULT"/*/"$2" >/dev/null 2>&1; then
      rm -rf "$PVAULT"/*/"$2"
      [ -f "$MANIFEST" ] && { grep -v "/$2\$" "$MANIFEST" > "$MANIFEST.tmp" || true; mv "$MANIFEST.tmp" "$MANIFEST"; }
    elif [ -d "$SKILLS/$2" ] && ! is_stub "$SKILLS/$2"; then
      rm -rf "${SKILLS:?}/$2"
    else
      echo "no such skill: $2"; exit 1
    fi
    is_stub "$SKILLS/$2" && rm -rf "${SKILLS:?}/$2"
    echo "Purged: $2"
    reindex
    ;;
  list)
    { ls -1 "$VAULT" 2>/dev/null | grep -vE '^(INDEX\.md|PLUGIN_SKILLS\.tsv|KEEP\.txt|_plugins)$'
      [ -d "$PVAULT" ] && find "$PVAULT" -mindepth 2 -maxdepth 2 -type d -exec basename {} \; ; } | sort -u
    ;;
  reindex)
    reindex
    ;;
  audit)
    audit
    ;;
  uninstall)
    # Put every plugin skill back where it came from, restore user skills,
    # remove stubs + hook + dispatcher. Full magic-undo. Plugins were never
    # disabled, so there is nothing to re-enable.
    if [ -f "$MANIFEST" ]; then
      while IFS=$'\t' read -r orig dest; do
        [ -d "$dest" ] || continue
        mkdir -p "$(dirname "$orig")"
        [ -e "$orig" ] && rm -rf "$orig"
        mv "$dest" "$orig"
      done < "$MANIFEST"
    fi
    for d in "$VAULT"/*/; do
      [ -f "$d/SKILL.md" ] || continue
      n=$(basename "$d")
      is_stub "$SKILLS/$n" && rm -rf "${SKILLS:?}/$n"
      [ -e "$SKILLS/$n" ] && { echo "conflict, left in vault: $n"; continue; }
      mv "$VAULT/$n" "$SKILLS/$n"
    done
    for d in "$SKILLS"/*/; do
      is_stub "$d" && rm -rf "$d"
    done
    if command -v jq >/dev/null && [ -f "$SETTINGS" ]; then
      jq '(.hooks.SessionStart // []) |= map(select((.hooks // []) | any((.command // "") | contains("skill-vault/vault.sh") and contains("sweep")) | not))' \
        "$SETTINGS" > "$SETTINGS.tmp" && mv "$SETTINGS.tmp" "$SETTINGS"
    fi
    rm -rf "$VAULT" "$SKILLS/skill-vault"
    echo "skill-vault uninstalled; all skills restored."
    ;;
  *)
    echo "usage: vault.sh sweep|restore|purge|list|reindex|audit|uninstall [skill-name]"
    exit 1
    ;;
esac
