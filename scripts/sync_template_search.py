"""Embed a shared search style in portable, independently installable market HTML."""
import argparse
from pathlib import Path
import re

EXAMPLES = Path(__file__).resolve().parents[1] / "examples"
MARKER = '<style id="soulo-search-style">'


def sync(check):
    css = (EXAMPLES / "shared/search.css").read_text()
    block = f"{MARKER}\n{css}</style>\n"
    changed = []
    for folder in ("home", "new-tab"):
        for path in sorted((EXAMPLES / folder).glob("*.html")):
            original = path.read_text()
            if "data-soulo-search-controls" not in original:
                continue  # The Soulo template uses the native home search surface.
            source = re.sub(MARKER + r".*?</style>\n?", "", original, flags=re.S)
            if source.count("</head>") != 1:
                raise ValueError(f"Missing or ambiguous head in {path}")
            updated = source.replace("</head>", block + "</head>")
            if updated != original:
                changed.append(path.name)
                if not check:
                    path.write_text(updated)
    if check and changed:
        raise SystemExit("Run scripts/sync_template_search.py for " + ", ".join(changed))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    sync(parser.parse_args().check)
