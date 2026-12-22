"""Check the static site against the simulator's city list and local files."""
from html.parser import HTMLParser
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parent
PUBLIC = ROOT / "public"
sys.path.insert(0, str(ROOT.parent / "scripts"))
from policy import CITIES


class Page(HTMLParser):
    def __init__(self):
        super().__init__()
        self.ids = set()
        self.links = set()
        self.cities = []

    def handle_starttag(self, tag, attrs):
        fields = dict(attrs)
        if fields.get("property") == "og:image":
            self.links.add(fields["content"].removeprefix("https://airspace.pbio.xyz/"))
        if "id" in fields:
            self.ids.add(fields["id"])
        if "data-country" in fields:
            self.cities.append(fields["href"])
        for key in ("href", "src", "poster"):
            if key in fields:
                self.links.add(fields[key])


page = Page()
page.feed((PUBLIC / "index.html").read_text())
page.close()
if sorted(page.cities) != sorted(f"assets/{city}.webp" for city in CITIES):
    raise SystemExit("Each Metro city needs one screenshot link in the atlas")
page.links.update(re.findall(r"""url\(['"]?([^'")]+)""", (PUBLIC / "style.css").read_text()))
for target in sorted(page.links):
    if target.startswith("#"):
        if target[1:] not in page.ids:
            raise SystemExit(f"Missing anchor {target}")
    elif not target.startswith("https://") and not (PUBLIC / target).is_file():
        raise SystemExit(f"Missing file {target}")
print(f"Checked {len(page.cities)} cities and {len(page.links)} link targets")
