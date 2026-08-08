#!/bin/bash
# e2e.sh — the one scenario that matters, end-user premise:
# "install and it just works, like magic."
#
#   1. User has skills + a plugin. Runs install.sh once.
#      -> everything vaulted automatically, index built, stubs left, hook set.
#   2. Later a NEW skill gets installed. Next session starts (hook fires).
#      -> new skill vaulted automatically. No user action.
#   3. Agent gets a matching task (or user types /skill-alpha).
#      -> stub preserves slash usage; index resolves open tasks by description.
#   4. User uninstalls.
#      -> world restored byte-identical, as if skill-vault never existed.
set -uo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d)
export CLAUDE_SKILLS_DIR="$T/skills"
export CLAUDE_VAULT_DIR="$T/vault"
export CLAUDE_SETTINGS_FILE="$T/settings.json"
export CLAUDE_PROJECTS_DIR="$T/projects"
export CLAUDE_INSTALLED_PLUGINS_FILE="$T/installed_plugins.json"
FAIL=0
step() { echo; echo "== $1"; }
ok()   { echo "   ok: $1"; }
die()  { echo "   FAIL: $1"; FAIL=1; }
assert() { if eval "$2"; then ok "$1"; else die "$1"; fi; }

# --- the user's starting world (generic fixture skills) --------------------
mkdir -p "$CLAUDE_SKILLS_DIR" "$CLAUDE_PROJECTS_DIR"
mk() { mkdir -p "$CLAUDE_SKILLS_DIR/$1"; printf -- '---\nname: %s\ndescription: %s\n---\n%s\n' "$1" "$2" "$3" > "$CLAUDE_SKILLS_DIR/$1/SKILL.md"; }
mk skill-alpha  "Does alpha things. Use when the user asks for an alpha task." "ALPHA-BODY-MARKER: step one."
mk skill-beta   "Does beta things."                                            "BETA-BODY-MARKER"
mk skill-unused "An abandoned skill nobody invokes."                           "UNUSED-BODY-MARKER"

echo '{"enabledPlugins":{"example@marketplace":true}}' > "$CLAUDE_SETTINGS_FILE"
PLUG="$T/plugcache/example/1.0.0"
mkdir -p "$PLUG/skills/plugin-skill"
printf -- '---\nname: plugin-skill\ndescription: A skill shipped by a plugin.\n---\nPLUGIN-BODY-MARKER\n' > "$PLUG/skills/plugin-skill/SKILL.md"
jq -n --arg p "$PLUG" '{version:2,plugins:{"example@marketplace":[{installPath:$p}]}}' > "$CLAUDE_INSTALLED_PLUGINS_FILE"

# transcripts: skill-alpha used recently, skill-unused never
mkdir -p "$CLAUDE_PROJECTS_DIR/p1"
echo '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Skill","input":{"skill":"skill-alpha"}}]}}' > "$CLAUDE_PROJECTS_DIR/p1/s.jsonl"

# --- 1. install: one command, zero decisions -------------------------------
step "install.sh (the only thing the user runs)"
INSTALL_OUT=$(bash "$REPO/install.sh" 2>&1)
assert "all 3 skills auto-vaulted" \
  '[ -d "$CLAUDE_VAULT_DIR/skill-alpha" ] && [ -d "$CLAUDE_VAULT_DIR/skill-beta" ] && [ -d "$CLAUDE_VAULT_DIR/skill-unused" ]'
assert "plugin skills auto-vaulted too — no per-plugin decisions" \
  '[ -d "$CLAUDE_VAULT_DIR/_plugins/example@marketplace/plugin-skill" ] && [ ! -d "$PLUG/skills/plugin-skill" ]'
assert "plugin was NOT disabled (MCP/hooks/commands untouched)" \
  '[ "$(jq -r ".enabledPlugins[\"example@marketplace\"]" "$CLAUDE_SETTINGS_FILE")" = "true" ]'
assert "plugin skill has a stub (/plugin-skill works)" \
  'grep -q "skill-vault-stub" "$CLAUDE_SKILLS_DIR/plugin-skill/SKILL.md"'
assert "plugin skill in index with attribution" \
  'grep -q "^## plugin-skill" "$CLAUDE_VAULT_DIR/INDEX.md" && grep -q "from plugin example@marketplace" "$CLAUDE_VAULT_DIR/INDEX.md"'
assert "each left a same-name stub (slash usage intact)" \
  'grep -q "skill-vault-stub" "$CLAUDE_SKILLS_DIR/skill-alpha/SKILL.md" && grep -q "skill-vault-stub" "$CLAUDE_SKILLS_DIR/skill-beta/SKILL.md"'
assert "stub is generic — no copied skill description (unbiased)" \
  '! grep -q "alpha things" "$CLAUDE_SKILLS_DIR/skill-alpha/SKILL.md"'
assert "stub points to the real skill in the vault" \
  'grep -q "$CLAUDE_VAULT_DIR/skill-alpha/SKILL.md" "$CLAUDE_SKILLS_DIR/skill-alpha/SKILL.md"'
assert "SessionStart auto-vault hook registered" \
  'jq -e ".hooks.SessionStart[].hooks[].command | select(contains(\"vault.sh\\\" sweep\"))" "$CLAUDE_SETTINGS_FILE" >/dev/null'
assert "audit already told user skill-unused is dead" \
  'echo "$INSTALL_OUT" | grep "skill-unused" | grep -q "never used"'

# --- 2. future skill appears; next session start vaults it -----------------
step "new skill installed later + plugin update + session starts (hook fires)"
mk skill-later "Added after install." "LATER-BODY-MARKER"
# plugin update resurrects its skill dir with newer content
mkdir -p "$PLUG/skills/plugin-skill"
printf -- '---\nname: plugin-skill\ndescription: A skill shipped by a plugin (v2).\n---\nPLUGIN-BODY-V2\n' > "$PLUG/skills/plugin-skill/SKILL.md"
HOOK=$(jq -r '.hooks.SessionStart[].hooks[].command | select(contains("sweep"))' "$CLAUDE_SETTINGS_FILE")
eval "$HOOK"
assert "new skill auto-vaulted by the hook, no user action" \
  '[ -d "$CLAUDE_VAULT_DIR/skill-later" ]'
assert "updated plugin skill re-vaulted, newest version wins" \
  '[ ! -d "$PLUG/skills/plugin-skill" ] && grep -q "PLUGIN-BODY-V2" "$CLAUDE_VAULT_DIR/_plugins/example@marketplace/plugin-skill/SKILL.md"'
assert "hook left a stub so /skill-later still works" \
  'grep -q "skill-vault-stub" "$CLAUDE_SKILLS_DIR/skill-later/SKILL.md"'
assert "hook does not re-vault stubs (stable state)" \
  'eval "$HOOK"; grep -q "skill-vault-stub" "$CLAUDE_SKILLS_DIR/skill-later/SKILL.md" && [ -d "$CLAUDE_VAULT_DIR/skill-later" ]'
assert "hook is quiet when nothing changed (no session noise)" \
  '[ -z "$(eval "$HOOK")" ]'

# --- 3. agent resolves a task through the door -----------------------------
step "agent gets an alpha task (or user types /skill-alpha)"
STUB_TARGET=$(grep -o "$CLAUDE_VAULT_DIR/skill-alpha/SKILL.md" "$CLAUDE_SKILLS_DIR/skill-alpha/SKILL.md" | head -1)
assert "stub resolves to real skill body" \
  '[ -n "$STUB_TARGET" ] && grep -q "ALPHA-BODY-MARKER: step one." "$STUB_TARGET"'
SKILL_PATH=$(awk '/^## skill-alpha$/{f=1} f && /^- path: /{sub(/^- path: /,""); print; exit}' "$CLAUDE_VAULT_DIR/INDEX.md")
assert "index resolves skill by name to a real file" '[ -f "$SKILL_PATH" ]'
assert "full original instructions load from vault" 'grep -q "ALPHA-BODY-MARKER: step one." "$SKILL_PATH"'
assert "index carries full description for relevance check" \
  'grep -A2 "^## skill-alpha" "$CLAUDE_VAULT_DIR/INDEX.md" | grep -q "Use when the user asks for an alpha task."'

# plugin skill resolves through the same door
PSTUB_TARGET=$(grep -o "$CLAUDE_VAULT_DIR/_plugins/example@marketplace/plugin-skill/SKILL.md" "$CLAUDE_SKILLS_DIR/plugin-skill/SKILL.md" | head -1)
assert "plugin-skill stub resolves to vaulted body" \
  '[ -n "$PSTUB_TARGET" ] && grep -q "PLUGIN-BODY-V2" "$PSTUB_TARGET"'

# --- 4. uninstall: world restored, as if nothing happened ------------------
step "uninstall"
bash "$CLAUDE_SKILLS_DIR/skill-vault/vault.sh" uninstall >/dev/null 2>&1
assert "all 4 skills back in ~/.claude/skills" \
  '[ -d "$CLAUDE_SKILLS_DIR/skill-alpha" ] && [ -d "$CLAUDE_SKILLS_DIR/skill-beta" ] && [ -d "$CLAUDE_SKILLS_DIR/skill-unused" ] && [ -d "$CLAUDE_SKILLS_DIR/skill-later" ]'
assert "skill content untouched" 'grep -q "ALPHA-BODY-MARKER: step one." "$CLAUDE_SKILLS_DIR/skill-alpha/SKILL.md"'
assert "plugin skill moved back into the plugin dir" \
  'grep -q "PLUGIN-BODY-V2" "$PLUG/skills/plugin-skill/SKILL.md"'
assert "plugin still enabled, never touched" '[ "$(jq -r ".enabledPlugins[\"example@marketplace\"]" "$CLAUDE_SETTINGS_FILE")" = "true" ]'
assert "hook removed from settings" '! grep -q sweep "$CLAUDE_SETTINGS_FILE"'
assert "settings still valid json" 'jq . "$CLAUDE_SETTINGS_FILE" >/dev/null'
assert "vault dir and dispatcher gone" '[ ! -d "$CLAUDE_VAULT_DIR" ] && [ ! -d "$CLAUDE_SKILLS_DIR/skill-vault" ]'
assert "no stubs left behind" '! grep -rl "skill-vault-stub" "$CLAUDE_SKILLS_DIR" >/dev/null 2>&1'
assert "restored skills are the real files, not stubs" '! grep -q "skill-vault-stub" "$CLAUDE_SKILLS_DIR/skill-alpha/SKILL.md"'

rm -rf "$T"
echo
[ "$FAIL" -eq 0 ] && echo "E2E: PASS (magic holds)" || echo "E2E: FAIL"
exit "$FAIL"
