#!/usr/bin/env bash
# Maintainer helper for gentooplusplus: regenerate the hardened-mode
# documentation of app-misc/claude-desktop from its Markdown source
#   app-misc/claude-desktop/files/claude-desktop-hardened.md
# into the man page (claude-desktop.1), the About page (hardened.html) and the
# text printed after installation (README.gentoo). Needs app-text/pandoc.
# Run it after editing the Markdown file and commit the generated files.
set -euo pipefail
export LC_ALL=C

command -v pandoc >/dev/null || { echo "ERROR: pandoc (app-text/pandoc) is required" >&2; exit 1; }

dir=$(cd "$(dirname "${BASH_SOURCE[0]}")/../app-misc/claude-desktop/files" && pwd)
src="${dir}/claude-desktop-hardened.md"
date=$(date '+%B %Y')

work=$(mktemp -d)
trap 'rm -rf "${work}"' EXIT

# Man pages use upper-case section titles.
cat >"${work}/upper.lua" <<'LUA'
function Header(h)
  if h.level == 1 then
    return pandoc.walk_block(h, {
      Str = function(s) return pandoc.Str(pandoc.text.upper(s.text)) end
    })
  end
end
LUA

cat >"${work}/style.html" <<'HTML'
<style>
:root { color-scheme: light dark; --fg: #1f1f1f; --bg: #fbfaf7; --muted: #5f5f5f;
  --rule: #ddd8cf; --accent: #b4552d; --code: #f0ede6; }
@media (prefers-color-scheme: dark) {
  :root { --fg: #e8e6e1; --bg: #1c1b19; --muted: #a8a49c; --rule: #3a3833;
    --accent: #e08a62; --code: #2a2926; } }
html { background: var(--bg); color: var(--fg); }
body { font: 16px/1.6 system-ui, -apple-system, "Segoe UI", Roboto, sans-serif;
  max-width: 50rem; margin: 2.5rem auto; padding: 0 1.25rem; }
h1.title { font-size: 2rem; margin-bottom: 0.25rem; }
header p.subtitle { color: var(--muted); margin-top: 0; }
h1 { font-size: 1.35rem; margin-top: 2.5rem; padding-bottom: 0.3rem;
  border-bottom: 1px solid var(--rule); }
a { color: var(--accent); }
nav#TOC { border: 1px solid var(--rule); border-radius: 8px; padding: 0.75rem 1.25rem;
  margin: 1.5rem 0 2rem; }
nav#TOC ul { columns: 2; margin: 0; padding-left: 1.1rem; }
dt { font-weight: 600; margin-top: 0.9rem; }
dd { margin-left: 1.5rem; }
code, pre { font-family: ui-monospace, "JetBrains Mono", Menlo, monospace; font-size: 0.92em;
  background: var(--code); border-radius: 4px; }
code { padding: 0.05rem 0.3rem; }
pre { padding: 0.75rem 1rem; overflow-x: auto; }
table { border-collapse: collapse; width: 100%; font-size: 0.93rem; margin: 1rem 0; }
th, td { border: 1px solid var(--rule); padding: 0.4rem 0.6rem; text-align: left;
  vertical-align: top; }
th { background: var(--code); }
</style>
HTML

pandoc -s -f markdown -t man --lua-filter "${work}/upper.lua" \
	-M title=CLAUDE-DESKTOP -M section=1 -M header="Claude Desktop hardened mode" \
	-M footer=gentooplusplus -M date="${date}" \
	-o "${dir}/claude-desktop.1" "${src}"
# Constant-width font name that both groff and mandoc understand.
sed -i 's/\\f\[C\]/\\f[CR]/g' "${dir}/claude-desktop.1"

pandoc -s -f markdown -t html5 --toc --toc-depth=1 \
	-M title="Claude Desktop - hardened mode" \
	-M subtitle="How the app is confined on this computer (app-misc/claude-desktop, USE=hardened)" \
	-M lang=en -M pagetitle="Claude Desktop - hardened mode" \
	-H "${work}/style.html" \
	-o "${dir}/hardened.html" "${src}"

{
	echo "Claude Desktop - hardened mode (USE=hardened)"
	echo "============================================="
	echo
	echo "The same text: man claude-desktop, or right-click the Claude icon and"
	echo "choose \"About hardened mode\"."
	echo
	pandoc -f markdown -t plain --columns=76 "${src}"
} >"${dir}/README.gentoo"

echo "Regenerated in ${dir}: claude-desktop.1 hardened.html README.gentoo"
