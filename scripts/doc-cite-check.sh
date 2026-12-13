#!/bin/sh
# doc-cite-check.sh -- every doc cite in prism resolves. A doc is cited by its BARE filename (`views.md`, never
# a path to it), so a doc can move without touching a citer; a bare name must be a tracked .md of this
# repository, and a name carrying a `/` is a FAIL (the rule is checked, not just stated;
# the tracker-rendered TODO.md, whose cites come from tracker bodies, is exempt from the `/` rule only). A cite of an Enix doc names
# Enix on the same line before it (`Enix's semantic-ui.md`), and is not resolved here. Scans the tracked .md, .zig, .h,
# .cs, .sh, .mjs, .cjs, .js, .py and .ps1 files; exit 0 when every cite resolves.
set -u
cd "$(dirname "$0")/.." || exit 2
mkdir -p .zig-cache || exit 2
out=$(mktemp ".zig-cache/doc-cite-check.XXXXXX") || exit 2
trap 'rm -f "$out"' EXIT
own=$(git ls-files '*.md' | sed 's|.*/||' | sort -u | tr '\n' ' ')
git ls-files '*.md' '*.zig' '*.h' '*.cs' '*.sh' '*.mjs' '*.cjs' '*.js' '*.py' '*.ps1' | grep -v '^\.tracker/' | while IFS= read -r f; do
  awk -v own=" $own" -v f="$f" '
    {
      line = $0; pre = ""
      while (match(line, /[A-Za-z0-9_.\/-]+\.md/)) {
        name = substr(line, RSTART, RLENGTH); before = pre substr(line, 1, RSTART - 1)
        n = split(name, parts, "/"); base = parts[n]
        if (index(before, "Enix") == 0) {
          if (n > 1 && f !~ /(^|\/)TODO\.md$/)
            printf "FAIL %s:%d  %s is a path: cite the bare name %s (a doc is never cited by its directory)\n", f, FNR, name, base
          else if (index(own, " " base " ") == 0)
            printf "FAIL %s:%d  %s resolves to no doc of prism (an Enix doc names Enix before it)\n", f, FNR, name
        }
        pre = before name; line = substr(line, RSTART + RLENGTH)
      }
    }' "$f"
done > "$out"
bad=$(grep -c '^FAIL' "$out")
cat "$out"
[ "$bad" -eq 0 ] && echo "doc-cite-check: every doc cite resolves" && exit 0
echo "doc-cite-check: $bad unresolved cite(s)"; exit 1
