# Pushing this to github.com/ITMarco

This folder is already a git repository with one commit on `main`. Nothing to initialise.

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

The commit is currently authored as `Claudeviool <tjabbo@gmail.com>`. If your org
requires a different identity, fix it before pushing:

```powershell
git -c user.name="Your Name" -c user.email="you@itmarco.example" commit --amend --reset-author --no-edit
```

CI runs automatically on push: engine tests on Ubuntu and Windows, PSScriptAnalyzer, and
a module-manifest check. See `.github/workflows/test.yml`.

## Suggested repo settings

- **Description**: Inventory, govern and deploy Microsoft Foundry / Azure OpenAI models across an Azure tenant.
- **Topics**: `azure`, `powershell`, `azure-openai`, `ai-foundry`, `governance`, `finops`
- **Branch protection** on `main`: require the `tests` workflow to pass before merging.
- Leave **Issues** on — the GUI phase is still open work worth tracking.

## What NOT to commit later

`.gitignore` already excludes these, but worth knowing why:

- `audit.csv`, `logs/`, `settings.json` — runtime output containing your tenant's
  subscription IDs, resource names and owner identities.
- `*.csv` / `*.html` — inventory and health reports are tenant data.

Nothing in the committed source contains secrets, subscription IDs or tenant names.
