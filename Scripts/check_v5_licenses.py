"""Verify the offline documents in one or more built Irodori V5 sample apps."""
import argparse
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
FILES = ('LICENSES/FastDecoder-NOTICE.txt', 'LICENSES/PDD2-NOTICE.txt', 'LICENSES/PDD2-provenance.json',
         'LICENSES/DeNA-NOTICE.txt', 'LICENSES/DeNA-PDD2.txt', 'LICENSES/DeNA-PDD4.txt',
         'LICENSES/DeNA-Decoder.txt', 'LICENSE', 'NOTICE', 'THIRD_PARTY_NOTICES.md', 'LICENSES/Apache-2.0.txt',
         'LICENSES/AudioSeal-MIT.txt', 'LICENSES/MIT.txt', 'LICENSES/ModernBERT-MIT.txt',
         'LICENSES/Descript-MIT.txt', 'V5/NOTICE', 'V5/provenance.json')


def verify(app):
    resources = app / 'Contents/Resources' if (app / 'Contents').is_dir() else app
    for name in FILES:
        source = ROOT / 'Distribution' / name if name.startswith('V5/') else ROOT / name
        data = (resources / name).read_bytes()
        if not data.decode('utf-8').strip() or data != source.read_bytes():
            raise ValueError(f'{app}: invalid or outdated {name}')
    print(f'{app}: {len(FILES)} license and attribution files verified')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('apps', type=Path, nargs='+')
    for bundle in parser.parse_args().apps:
        verify(bundle)
