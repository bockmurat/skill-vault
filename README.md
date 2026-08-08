# skill-vault

Lazy-load your Claude Code skills. Cut thousands of tokens of fixed context per session — with zero change to how you work.

## The problem

Claude Code injects **every installed skill's name + description into the system prompt of every session** — relevant or not. The skill *body* is lazy-loaded, but descriptions are not. With 40+ skills that's easily 3-5k tokens of fixed weight in every conversation.

No official fix yet: no `disabledSkills` setting, no deferred skill loading (tracked in [anthropics/claude-code#43816](https://github.com/anthropics/claude-code/issues/43816)).

## The fix

```bash
npx claude-skill-vault
```

or without npm:

```bash
curl -fsSL https://raw.githubusercontent.com/bockmurat/skill-vault/main/install.sh | bash
```

or from source: `git clone https://github.com/bockmurat/skill-vault.git && cd skill-vault && bash install.sh`

That's it. Install and it works:

- **Every skill is vaulted automatically** — user skills AND every enabled plugin's skills move to `~/.claude/skill-vault/`, which Claude Code doesn't scan. Plugins are never disabled: their MCP servers, hooks, and slash commands keep working untouched.
- **Every vaulted skill leaves a ~10-token stub** with the same name in `~/.claude/skills/`. Slash commands (`/your-skill`) and autocomplete keep working exactly as before — the stub lazy-loads the real skill from the vault on invocation. Stubs are generic and unbiased; they carry no description text.
- **Future skills vault themselves** — a SessionStart hook sweeps new skills in automatically, including skills a plugin update brings back (newest version wins).
- **An index sits at the door** — `~/.claude/skill-vault/INDEX.md` is generated from your own skills' frontmatter: every full description + path, like a lookup database. For open tasks, Claude consults the index to decide whether a vaulted skill helps — that's where relevance lives, not in per-skill context weight.
- **Install shows a usage audit** — which skills you haven't used in months (mined from your session transcripts), so you can purge dead ones.

Cost after install: one small manager skill + ~10 tokens per stub, instead of the full description of every skill.

## Uninstall

```bash
bash ~/.claude/skills/skill-vault/vault.sh uninstall
```

Everything restored: skills moved back, stubs and hook removed, vaulted plugins re-enabled, vault deleted. As if it was never there.

## Commands

```bash
V=~/.claude/skills/skill-vault/vault.sh
bash $V audit            # last-use per skill (from session transcripts) — find dead skills
bash $V purge <name>     # delete a dead skill permanently
bash $V restore <name>   # pin a skill back to always-loaded (auto-sweep skips it)
bash $V add <name>       # vault one skill manually
bash $V list             # what's vaulted
bash $V reindex          # rebuild index + stubs
```

Or in Claude Code: "audit my skills", "purge <name>", "restore <name>".

## How plugins are handled

Plugin skill dirs are moved out of the plugin's install path into the vault (tracked in `PLUGIN_SKILLS.tsv` for exact restore) — the plugin itself stays enabled, so **nothing else about it changes**: MCP servers, hooks, agents, and slash commands all keep working. If a plugin update restores its skill files, the next session's sweep re-vaults them, keeping the updated version.

Built-in skills shipped inside Claude Code itself (code-review, artifact tooling, etc.) cannot be vaulted — there is no disable mechanism ([#26838](https://github.com/anthropics/claude-code/issues/26838)).

## Verified behavior

Stub design follows documented Claude Code semantics: skill descriptions load upfront, bodies lazy-load on invocation, and a same-name skill provides the `/name` slash command ([skills docs](https://code.claude.com/docs/en/skills.md)). Command-file stubs were rejected — command bodies load upfront. Symlinked skills were rejected — known regressions ([#37590](https://github.com/anthropics/claude-code/issues/37590), [#38051](https://github.com/anthropics/claude-code/issues/38051)).

Test: `bash test/e2e.sh` — one end-to-end scenario covering the full lifecycle (install → auto-vault of a later-added skill → task resolution via stub and index → uninstall restores the world).

## Requirements

`bash`, `jq` (for the auto-vault hook and plugin ops), macOS or Linux.

## Env overrides

`CLAUDE_SKILLS_DIR`, `CLAUDE_VAULT_DIR`, `CLAUDE_SETTINGS_FILE`, `CLAUDE_PROJECTS_DIR`, `CLAUDE_INSTALLED_PLUGINS_FILE` — used by the e2e test to run against a sandbox.
