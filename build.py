#!/usr/bin/env python3
"""GD Tools paketleyici.

src/ klasörünü dist/GDTools.rbz (ve dist/releases/GDTools-SÜRÜM.rbz) olarak paketler ve version.json'u günceller.
Sürüm numarası src/gd_tools.rb içindeki VERSION satırından okunur.

Kullanım:
    python3 build.py "Bu sürümde neler değişti"
"""
import json
import re
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent
SRC = ROOT / 'src'
DIST = ROOT / 'dist' / 'GDTools.rbz'

version = re.search(r"VERSION = '([\d.]+)'", (SRC / 'gd_tools.rb').read_text(encoding='utf-8')).group(1)
notes = sys.argv[1] if len(sys.argv) > 1 else ''

files = [SRC / 'gd_tools.rb'] + sorted((SRC / 'gd_tools').glob('*.rb'))
DIST.parent.mkdir(exist_ok=True)
with zipfile.ZipFile(DIST, 'w', zipfile.ZIP_DEFLATED) as z:
    folder = zipfile.ZipInfo('gd_tools/', date_time=(2026, 1, 1, 0, 0, 0))
    folder.external_attr = (0o40755 << 16) | 0x10
    z.writestr(folder, b'')
    for f in files:
        info = zipfile.ZipInfo(str(f.relative_to(SRC)), date_time=(2026, 1, 1, 0, 0, 0))
        info.compress_type = zipfile.ZIP_DEFLATED
        info.external_attr = 0o644 << 16
        z.writestr(info, f.read_bytes())

# Sürüme özel kopya: GitHub önbelleği (~5 dk) eski dosyayı vermesin diye
# güncelleyici her sürümü yeni bir adresten indirir. Eskiler silinir.
REL = ROOT / 'dist' / 'releases'
REL.mkdir(exist_ok=True)
for old in REL.glob('GDTools-*.rbz'):
    old.unlink()
(REL / f'GDTools-{version}.rbz').write_bytes(DIST.read_bytes())

meta = {
    'version': version,
    'rbz': f'dist/releases/GDTools-{version}.rbz',
    'size': DIST.stat().st_size,
    'notes': notes,
}
(ROOT / 'version.json').write_text(json.dumps(meta, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
print(f'GDTools.rbz {version} ({meta["size"]} bayt), {len(files)} dosya')
