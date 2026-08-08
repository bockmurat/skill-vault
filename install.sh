#!/bin/bash
# Install skill-vault. Magic mode: vaults every existing skill immediately,
# registers a SessionStart hook so future skills are vaulted automatically,
# and shows a usage audit so you can purge dead skills.
set -euo pipefail

SKILLS="${CLAUDE_SKILLS_DIR:-$HOME/.claude/skills}"
VAULT="${CLAUDE_VAULT_DIR:-$HOME/.claude/skill-vault}"
SETTINGS="${CLAUDE_SETTINGS_FILE:-$HOME/.claude/settings.json}"
SRC="$(cd "$(dirname "$0")" && pwd 2>/dev/null || echo /nonexistent)/skill"
HOOK_CMD="bash \"$SKILLS/skill-vault/vault.sh\" sweep"

# curl|bash mode: no repo next to us — fetch it
if [ ! -d "$SRC" ]; then
  TMP=$(mktemp -d)
  echo "Fetching skill-vault..."
  curl -fsSL https://codeload.github.com/bockmurat/skill-vault/tar.gz/refs/heads/main \
    | tar -xz -C "$TMP" --strip-components=1
  SRC="$TMP/skill"
fi

mkdir -p "$SKILLS" "$VAULT"
cp -R "$SRC" "$SKILLS/skill-vault.tmp"
rm -rf "$SKILLS/skill-vault"
mv "$SKILLS/skill-vault.tmp" "$SKILLS/skill-vault"
chmod +x "$SKILLS/skill-vault/vault.sh"

# SessionStart hook: auto-vault any skill that appears later. Needs jq.
if command -v jq >/dev/null; then
  [ -f "$SETTINGS" ] || echo '{}' > "$SETTINGS"
  if ! grep -q 'skill-vault/vault.sh" sweep' "$SETTINGS"; then
    jq --arg cmd "$HOOK_CMD" \
      '.hooks.SessionStart = ((.hooks.SessionStart // []) + [{hooks: [{type: "command", command: $cmd}]}])' \
      "$SETTINGS" > "$SETTINGS.tmp" && mv "$SETTINGS.tmp" "$SETTINGS"
  fi
else
  echo "warn: jq not found — auto-vault hook not registered; new skills need 'vault.sh sweep' manually"
fi

bash "$SKILLS/skill-vault/vault.sh" add --all

echo
bash "$SKILLS/skill-vault/vault.sh" audit || true
echo
echo "Done. All skills and plugin skills vaulted; new ones auto-vault each session."
echo "Plugins stay enabled — their MCP servers, hooks, and commands are untouched."
echo "Purge dead skills:    bash $SKILLS/skill-vault/vault.sh purge <name>"
echo "Pin one as always-on: bash $SKILLS/skill-vault/vault.sh restore <name>"
echo "Undo everything:      bash $SKILLS/skill-vault/vault.sh uninstall"
