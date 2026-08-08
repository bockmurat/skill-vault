---
name: skill-vault
description: Gateway to all vaulted skills. Before any task that a skill might cover, read ~/.claude/skill-vault/INDEX.md to check for a matching vaulted skill, then follow its SKILL.md. Also manages the vault ("vault/restore/purge skill X", "list vaulted skills", "audit skill usage").
---

# skill-vault — lazy-load dispatcher

Vaulted skills live in `~/.claude/skill-vault/` instead of `~/.claude/skills/`, so their full descriptions are NOT loaded into every session. Each vaulted skill leaves a ~10-token stub skill with the same name behind: slash invocation, autocomplete, and auto-triggering keep working unchanged, and the stub body lazy-loads the real skill from the vault when invoked.

## Resolving a capability

The INDEX is the single generalized lookup — like a database of every vaulted skill's full description and path. Stubs carry no descriptions; they only preserve `/name` invocation.

1. Explicit `/name` invocation: the stub routes itself — read the vault path it names, then follow that SKILL.md exactly, resolving relative paths against its directory.
2. Any other task: read `~/.claude/skill-vault/INDEX.md` and check whether a vaulted skill (including skills of vaulted plugins) matches. If one matches, read its SKILL.md and follow it. If nothing matches, proceed without a skill.

## Managing the vault

Run `bash ~/.claude/skills/skill-vault/vault.sh`:

- `vault.sh sweep` — auto-vault every user skill AND every enabled plugin's skills (SessionStart hook runs this; new/updated skills get re-vaulted automatically)
- `vault.sh restore <name>` — pin a skill back to always-loaded with its full description (sweep will skip it from then on)
- `vault.sh purge <name>` — permanently delete a dead skill
- `vault.sh list` — list vaulted skills
- `vault.sh reindex` — rebuild INDEX.md + stubs
- `vault.sh audit` — last-use per skill from session transcripts; flags dead skills to purge
- `vault.sh uninstall` — full undo: everything moved back where it came from, hook and stubs removed, vault deleted

Recommended flow: `audit` → `purge` dead skills → everything else is automatic.

## Notes

- Plugins are never disabled: their MCP servers, hooks, and commands keep working. Only their skill dirs move into the vault (`_plugins/<plugin-id>/`), tracked in `PLUGIN_SKILLS.tsv` for exact restore.
- Never edit stub SKILL.md files (marked `<!-- skill-vault-stub -->`) — regenerated on every reindex.
