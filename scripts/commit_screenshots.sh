#!/bin/bash
# Commits new screenshots back to the branch so they can be reviewed in the repository.
set -e
[ -d appstore/screenshots ] || exit 0
git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
git add appstore/screenshots
git diff --cached --quiet && exit 0
git commit -m "Update App Store screenshots [skip ci]"
git pull --rebase origin "$GITHUB_REF_NAME" || true
git push origin "HEAD:$GITHUB_REF_NAME"
