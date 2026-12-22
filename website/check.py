"""Check the static site's install commands, city list and local links."""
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
        self.commands = ""
        self.in_commands = False

    def handle_starttag(self, tag, attrs):
        fields = dict(attrs)
        if fields.get("id") == "commands":
            self.in_commands = True
        if fields.get("property") == "og:image":
            self.links.add(fields["content"].removeprefix("https://airspace.pbio.xyz/"))
        if "id" in fields:
            self.ids.add(fields["id"])
        if "data-country" in fields:
            self.cities.append(fields["href"])
        for key in ("href", "src", "poster"):
            if key in fields:
                self.links.add(fields[key])

    def handle_data(self, data):
        if self.in_commands:
            self.commands += data

    def handle_endtag(self, tag):
        if tag == "code":
            self.in_commands = False


page = Page()
page.feed((PUBLIC / "index.html").read_text())
page.close()
readme = (ROOT.parent / "README.md").read_text()
if not page.commands.strip() or f"```sh\n{page.commands}\n```" not in readme:
    raise SystemExit("Keep the website's install commands and README.md quick start identical")
if sorted(page.cities) != sorted(f"assets/{city}.webp" for city in CITIES):
    raise SystemExit("Each Metro city needs one screenshot link in the atlas")
page.links.update(re.findall(r"""url\(['"]?([^'")]+)""", (PUBLIC / "style.css").read_text()))
for target in sorted(page.links):
    if target.startswith("#"):
        if target[1:] not in page.ids:
            raise SystemExit(f"Missing anchor {target}")
    elif not target.startswith("https://") and not (PUBLIC / target).is_file():
        raise SystemExit(f"Missing file {target}")
print(f"Checked install commands, {len(page.cities)} cities and {len(page.links)} link targets")
