# Pushing this to github.com/ITMarco

This folder is already a git repository with **12 commits** on `main`, up to and
including `3ab33e6` (version 1.1.1). Nothing to initialise — it just needs pushing.

The development sandbox has no push rights to `github.com/ITMarco`, so every release so
far has been delivered as a zip and the commits have accumulated locally. They are all in
the zip: `git log --oneline` after extracting shows the full history.

## Option A - GitHub CLI (one command)

```powershell
cd path\to\FoundryAdmin
gh repo create ITMarco/FoundryAdmin --public --source=. --remote=origin --push
```

Use `--private` instead of `--public` if you'd rather keep it internal for now.

## Option B - web UI, then push

1. Create an **empty** repo at https://github.com/organizations/ITMarco/repositories/new
   named `FoundryAdmin`. Do **not** add a README, .gitignore or licence — this repo
   already has them and GitHub's versions would collide.
2. Then:

```powershell
cd path\to\FoundryAdmin
git remote add origin https://github.com/ITMarco/FoundryAdmin.git
git push -u origin main
```

## After the first push

Commits are authored as `Claudeviool <tjabbo@gmail.com>`. If your org requires a
different identity, rewrite the whole history before pushing rather than amending only
the tip:

```powershell
git -c user.name="Your Name" -c user.email="you@itmarco.example" `
    filter-branch --env-filter 'export GIT_AUTHOR_NAME="Your Name"; export GIT_AUTHOR_EMAIL="you@itmarco.example"; export GIT_COMMITTER_NAME="Your Name"; export GIT_COMMITTER_EMAIL="you@itmarco.example"' -- --all
```

CI runs automatically on push and covers all five suites on **both Ubuntu and Windows**,
plus PSScriptAnalyzer and a module-manifest check. See `.github/workflows/test.yml`.

`Test-WinFormsApi` is worth watching on the first Windows run: on Windows it reflects
over the **real** WinForms assemblies rather than the committed metadata snapshot, so it
is stricter there than anything that has run locally.

## Suggested repo settings

- **Description**: Inventory, govern and deploy Microsoft Foundry / Azure OpenAI models across an Azure tenant.
- **Topics**: `azure`, `powershell`, `azure-openai`, `ai-foundry`, `governance`, `finops`
- **Branch protection** on `main`: require the `tests` workflow to pass before merging.
- Leave **Issues** on. `HANDOVER.md` section 7 is a ready-made backlog: the untested-live
  areas and the approved-but-not-built items (cost in euro, quota headroom per region,
  PTU/RAI/private-endpoint columns, code signing, ETag concurrency).

## What NOT to commit later

`.gitignore` already excludes these, but worth knowing why:

- `audit.csv`, `logs/`, `settings.json` — runtime output containing your tenant's
  subscription IDs, resource names and owner identities.
- `*.csv` / `*.html` — inventory and health reports are tenant data.

Nothing in the committed source contains secrets, subscription IDs or tenant names.
