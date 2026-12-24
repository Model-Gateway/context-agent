#!/usr/bin/env bash
# Creates a throwaway git repository for browser-preview checks (never point
# the preview at a real working tree: the Changes page stages, commits,
# discards and pushes for real). Usage:
#
#   scripts/make-demo-repo.sh [--clean] <new-dir>
#
# The working tree has one of everything the Changes page shows: staged,
# unstaged, half-staged, renamed, deleted, new and binary files and a
# 900-line change; `--clean` leaves it without changes. `main` has two commits
# to push to `origin`, a bare repository beside it (<new-dir>-origin.git),
# which also has a branch that is not here yet.
set -euo pipefail
usage="usage: make-demo-repo.sh [--clean] <new-dir>"
clean=0
if [ "${1:-}" = "--clean" ]; then clean=1; shift; fi
dest="${1:?$usage}"
origin="$dest-origin.git"
here="$(cd "$(dirname "$0")/../../.." && pwd)"
src="$here/tests/repositories/polyglot"
for path in "$dest" "$origin"; do
  if [ -e "$path" ]; then echo "refusing to overwrite $path" >&2; exit 1; fi
done
mkdir -p "$dest"
origin="$(cd "$(dirname "$dest")" && pwd)/$(basename "$origin")"
(cd "$src" && tar --exclude='target' --exclude='__pycache__' -cf - .) | (cd "$dest" && tar -xf -)
cd "$dest"

now="$(date +%s)"
# commit <minutes ago> <message>: everything, as if made back then.
commit() {
  git add -A
  GIT_AUTHOR_DATE="$((now - $1 * 60)) +0000" GIT_COMMITTER_DATE="$((now - $1 * 60)) +0000" git commit -q -m "$2"
}

git init -q -b main
git config user.name "Demo"
git config user.email "demo@example.invalid"
git config commit.gpgsign false
git config core.autocrlf false
cat >> README.md <<'EOF'

## API

The API runs on the Python standard library.

- `GET /products` returns the whole catalogue.

## Tests

Run `make test` before you push.
EOF
printf '# Old notes\n\nNot needed.\n' > docs/remove-me.md
printf 'export const GREETING = "hello"\nexport const FAREWELL = "goodbye"\nexport const RETRIES = 3\n' > web/old-name.mjs
for i in $(seq 1 900); do echo "line $i of the big file"; done > big.txt
commit 4320 "Initial import of the polyglot service with a subject long enough to be cut off in the list"

git init -q --bare -b main "$origin"
git remote add origin "$origin"
git push -q -u origin main
git push -q origin main:refs/heads/feature/checkout
git fetch -q origin
git branch -q feature/rate-limits

printf '\n## Deployment\n\nRun `make deploy` after the tests pass.\n' >> README.md
commit 120 "Document deployment"
printf '\n.PHONY: deploy\n\ndeploy: test\n\t@echo "deploying"\n' >> Makefile
commit 35 "Add a deploy target"

if [ "$clean" = 1 ]; then echo "$dest"; exit 0; fi

# Staged: an edit with a line that has to wrap, a rename, half of app.py.
perl -0pi -e 's/- `GET \/products` returns the whole catalogue\.\n/- `GET \/products` returns the catalogue, up to 60 requests a minute per client.\n- Over the limit the server answers `429` with a `Retry-After` header, and this sentence goes on for quite a while so that the line has to wrap inside its card instead of scrolling sideways.\n/' README.md
git mv web/old-name.mjs web/new-name.mjs
perl -0pi -e '
  s/import json\nfrom http\.server import BaseHTTPRequestHandler, HTTPServer\n/import json\nimport time\nfrom http.server import BaseHTTPRequestHandler, ThreadingHTTPServer\n/;
  s/(DEFAULT_PORT = 8000\n)/$1\nWINDOW = 60\nLIMIT = 60\n_hits = {}\n\n\ndef allow(client, now=None):\n    now = time.time() if now is None else now\n/;
  s/server = HTTPServer\(/server = ThreadingHTTPServer(/;
' services/api/app.py
git add README.md services/api/app.py
# Not staged: more of app.py, plain edits, a deletion, new files, a binary, a large change.
perl -0pi -e 's/(    now = time\.time\(\) if now is None else now\n)/$1    return len(_hits.get(client, [])) < LIMIT\n/' services/api/app.py
perl -0pi -e 's/(    def test_unknown_path_is_404)/    def test_limit_is_a_minute(self):\n        self.assertEqual(app.WINDOW, 60)\n        self.assertEqual(app.LIMIT, 60)\n\n$1/' services/api/test_app.py
printf '\nexport const RETRY_LIMIT = 3;\n' >> web/index.mjs
rm docs/remove-me.md
for i in $(seq 1 900); do echo "line $i of the big file, changed"; done > big.txt
printf 'export const isNew = true\n' > "web/new file é.mjs"
printf '%s' 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==' | base64 -d > logo.png
echo "$dest"
