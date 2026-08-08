# skill-vault

Claude Code loads the name and description of every installed skill into every session. With 40+ skills that is thousands of tokens wasted before you type a word. skill-vault fixes that. Install it once and every skill loads only when it is actually used.

## Install

```bash
npx claude-skill-vault
```

No npm? Use curl:

```bash
curl -fsSL https://raw.githubusercontent.com/bockmurat/skill-vault/main/install.sh | bash
```

Or from source:

```bash
git clone https://github.com/bockmurat/skill-vault.git
cd skill-vault && bash install.sh
```

That is all. Restart your Claude Code session and the token weight is gone.

## What the install does

1. Moves all your skills from `~/.claude/skills/` into `~/.claude/skill-vault/`. Claude Code does not scan that folder, so their descriptions stop loading into context.
2. Moves the skills of your enabled plugins there too. The plugins themselves stay enabled. Their MCP servers, hooks and slash commands keep working.
3. Leaves a tiny stub for every vaulted skill. The stub has the same name, so `/skill-name` and autocomplete work exactly like before. It costs about 10 tokens instead of the full description.
4. Builds an index file with every skill's full description and path. When Claude needs a capability, it looks it up there and loads the real skill.
5. Registers a session hook. Any skill you install later gets vaulted automatically. Plugin updates too.
6. Shows you which skills you have not used in months, based on your own session history, so you can delete dead ones.

## How it works day to day

You change nothing. Slash commands work. Skills trigger on matching tasks. The only difference: instead of carrying every description in every session, Claude reads the index when it needs it and loads only the skill it uses.

## Commands

```bash
V=~/.claude/skills/skill-vault/vault.sh

bash $V audit            # when was each skill last used
bash $V purge <name>     # delete a skill for good
bash $V restore <name>   # keep one skill always loaded (auto-vault skips it)
bash $V list             # what is in the vault
bash $V uninstall        # undo everything
```

Or ask Claude: "audit my skills", "purge <name>", "restore <name>".

## Uninstall

```bash
bash ~/.claude/skills/skill-vault/vault.sh uninstall
```

Puts every skill back where it was, removes the stubs and the hook, deletes the vault. Like it was never there.

## Limits

- Skills built into Claude Code itself (code-review and friends) cannot be vaulted. There is no off switch for them yet ([#26838](https://github.com/anthropics/claude-code/issues/26838)).
- Auto-triggering runs through the index now. Claude finds skills by name and index lookup instead of having every description in front of it. In practice this works, but it is one extra step for the model.

## Requirements

bash, jq, macOS or Linux.

## Test

```bash
bash test/e2e.sh
```

One scenario, full lifecycle: install, auto-vault of a later skill, task resolution, uninstall.

## License

MIT
