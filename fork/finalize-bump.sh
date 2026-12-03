#!/usr/bin/env bash
# Mac: bash fork/finalize-bump.sh <tag> [<branch>]; branch defaults to claude/bump-gemini-notebook-<tag> (first run: see fork/BUMP.md)
# Verifies the release and the branch, moves main to it, reinstalls through the lock, deletes the bump branch.
set -euo pipefail
# run from a copy: the script switches branches, and on the first run only the bump branch has it
if [ -z "${FB_REPO:-}" ]; then
  FB_REPO=$(git rev-parse --show-toplevel) && export FB_REPO && t=$(mktemp) && cp "$0" "$t" && exec bash "$t" "$@"
fi
cd "$FB_REPO"
tag=${1:?usage: finalize-bump.sh <tag> [<branch>]}; branch=${2:-claude/bump-gemini-notebook-$tag}
# supported interpreters only (locked wheels, e.g. pyyaml, lag behind new CPython); never download one
export UV_PYTHON=">=3.11,<3.15" UV_PYTHON_DOWNLOADS=never
UP=jacob-bd/gemini-notebook-mcp-cli
[ -z "$(git status --porcelain)" ] || { echo "finalize: working tree not clean"; exit 1; }
git fetch -q origin "$branch"
# forced: upstream sometimes moves a tag; the API SHA check below guards it
git fetch -q "https://github.com/$UP.git" "+refs/tags/$tag:refs/tags/$tag" || { echo "finalize: cannot fetch tag $tag"; exit 1; }
# release check (the cloud cannot reach the API): published, not a draft or prerelease, tag matches the fetched one
read -r draft pre <<<"$(gh release view "$tag" -R "$UP" --json isDraft,isPrerelease -q '"\(.isDraft) \(.isPrerelease)"')"
[ "$draft $pre" = "false false" ] || { echo "finalize: $tag is a draft or prerelease"; exit 1; }
[ "$(gh api "repos/$UP/commits/$tag" -q .sha)" = "$(git rev-parse "$tag^{commit}")" ] || { echo "finalize: tag SHA mismatch"; exit 1; }
git switch -q main && git merge --ff-only -q origin/main
git merge-base --is-ancestor "$tag" "origin/$branch" || { echo "finalize: branch lacks $tag"; exit 1; }
git merge-base --is-ancestor origin/main "origin/$branch" || { echo "finalize: branch is not based on origin/main"; exit 1; }
git merge-base --is-ancestor main "origin/$branch" || { echo "finalize: local main has commits that are not on the branch:"; git log --oneline "origin/$branch..main"; exit 1; }
git switch -q --detach "origin/$branch"
bash fork/verify.sh
git switch -q main && git merge --ff-only -q "origin/$branch" && git push -q origin main
# install through the lock (CLAUDE.md); --require-build-hashes only where this uv has it
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
h=--require-build-hashes; uv tool install --help | grep -q -- "$h" || { h=; echo "finalize: uv lacks --require-build-hashes, installing without it"; }
uv export --frozen --no-dev --no-emit-project -o "$T/c.txt" -q
uv venv -q "$T/dry"
uv pip install --dry-run --python "$T/dry" . -c "$T/c.txt" --build-constraints build-constraints.txt $h
uv tool install . --force -c "$T/c.txt" --build-constraints build-constraints.txt $h
# only main stays
git push -q origin --delete "$branch" || true
# standing rule: only main stays on origin (other branches are reported if they hold unmerged commits)
git fetch -q --prune origin
for r in $(git for-each-ref --format='%(refname)' refs/remotes/origin | sed 's#^refs/remotes/##' | grep -vE '^origin/(main|HEAD)$'); do
  if ! git merge-base --is-ancestor "$r" main; then
    # superseded = every non-merge commit already on main as an equivalent patch
    git cherry main "$r" | grep -q '^+' && { echo "finalize: keeping $r (unmerged commits)"; continue; }
    bk="$HOME/.local/share/fork-backups/gemini-notebook"; mkdir -p "$bk"
    git format-patch -q --stdout "main..$r" > "$bk/$(echo "${r#origin/}" | tr / _)-$(date +%Y%m%d).patch"
  fi
  git push -q origin --delete "${r#origin/}"
done
git branch -D "$branch" 2>/dev/null || true
git tag -d "$tag" >/dev/null
echo "finalize: main is at $(git rev-parse --short HEAD), $tag installed"
