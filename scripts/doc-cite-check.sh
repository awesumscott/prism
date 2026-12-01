#!/bin/sh
# doc-cite-check.sh -- every doc cite in prism resolves. A doc is cited by its BARE filename (`views.md`, never
# `docs/views.md`), so a doc can move without touching a citer; a bare name must be a tracked .md of this
# repository. A cite of an Enix doc names Enix on the same line before it (`Enix's semantic-ui.md`), and is
# not resolved here. Scans the tracked .md, .zig, .h, .cs and .sh files; exit 0 when every cite resolves.
set -u
cd "$(dirname "$0")/.." || exit 2
own=$(git ls-files '*.md' | sed 's|.*/||' | sort -u | tr '\n' ' ')
git ls-files '*.md' '*.zig' '*.h' '*.cs' '*.sh' | grep -v '^\.tracker/' | while IFS= read -r f; do
  awk -v own=" $own" -v f="$f" '
    {
      line = $0; pre = ""
      while (match(line, /[A-Za-z0-9_.-]+\.md/)) {
        name = substr(line, RSTART, RLENGTH); before = pre substr(line, 1, RSTART - 1)
        n = split(name, parts, "/"); base = parts[n]
        if (index(own, " " base " ") == 0 && index(before, "Enix") == 0)
          printf "FAIL %s:%d  %s resolves to no doc of prism (an Enix doc names Enix before it)\n", f, FNR, name
        pre = before name; line = substr(line, RSTART + RLENGTH)
      }
    }' "$f"
done > "${TMPDIR:-.}/.doc-cite-check.$$"
bad=$(grep -c '^FAIL' "${TMPDIR:-.}/.doc-cite-check.$$")
cat "${TMPDIR:-.}/.doc-cite-check.$$"; rm -f "${TMPDIR:-.}/.doc-cite-check.$$"
[ "$bad" -eq 0 ] && echo "doc-cite-check: every doc cite resolves" && exit 0
echo "doc-cite-check: $bad unresolved cite(s)"; exit 1
