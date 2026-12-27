"""Extract the pinned Aurora Omarchy system without mounting an image."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import zipfile


def extract(work):
    work.mkdir(parents=True, exist_ok=True)
    archive = work / 'omarchy.zip'
    part = work / 'part'
    with archive.open('wb') as out:
        for item in json.loads(Path(__file__).with_suffix('.json').read_text()):
            subprocess.run(['curl', '-fsSL', '--retry', '3', '-o', part, item['sourceURL']], check=True)
            with part.open('rb') as source:
                if 'sha256:' + hashlib.file_digest(source, 'sha256').hexdigest() != item['sha256']:
                    sys.exit('Omarchy download checksum mismatch')
                source.seek(0)
                shutil.copyfileobj(source, out, 8 << 20)
            part.unlink()
    with zipfile.ZipFile(archive) as image:
        with image.open('root.img') as source, (work / 'root.img').open('wb') as target:
            while block := source.read(1 << 20):
                if block.count(0) == len(block):
                    target.seek(len(block), 1)
                else:
                    target.write(block)
            target.truncate()
    archive.unlink()
    (work / 'tree').mkdir()
    subprocess.run(['btrfs', 'restore', '-S', '-m', '-x', work / 'root.img', work / 'tree'], check=True)
    (work / 'root.img').unlink()


if __name__ == '__main__':
    extract(Path(sys.argv[1]))
