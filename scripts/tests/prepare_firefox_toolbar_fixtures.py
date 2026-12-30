"""Prepare reviewed, local Firefox packages for the opt-in iOS action tests."""
import argparse
import hashlib
import json
from pathlib import Path
import tempfile

SPEC = Path(__file__).resolve().parents[2] / 'docs/qa/fixtures/firefox-toolbar-actions.json'


def prepare(source: Path, destination: Path) -> None:
    entries = json.loads(SPEC.read_text(encoding='utf-8'))
    # Publish the test input only after checking every package. Keep the originals
    # read-only, never install a package just because its filename matches.
    with tempfile.TemporaryDirectory(dir=destination.parent) as folder:
        staging = Path(folder)
        for entry in entries:
            name = entry['filename']
            if name != f"{int(entry['id'])}.xpi":
                raise ValueError(f'Invalid fixture name: {name}')
            data = (source / name).read_bytes()
            if hashlib.sha256(data).hexdigest() != entry.pop('sha256'):
                raise ValueError(f'Unreviewed package: {name}')
            (staging / name).write_bytes(data)
        (staging / 'input.json').write_text(json.dumps(entries), encoding='utf-8')
        if destination.exists():
            raise FileExistsError(destination)
        staging.rename(destination)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('packages', type=Path, help='directory containing reviewed numbered XPI files')
    parser.add_argument('output', type=Path, help='new isolated matrix directory')
    args = parser.parse_args()
    prepare(args.packages, args.output)
