#!/usr/bin/env python3
"""Turns a clean stremio-web checkout into the Madar web UI. Run: apply.py <checkout>"""
import pathlib, shutil, sys

here = pathlib.Path(__file__).resolve().parent
web = pathlib.Path(sys.argv[1]).resolve()

def edit(path, old, new):
    file = web / path
    text = file.read_text()
    if old not in text:
        sys.exit(f'patch no longer applies: {path}: {old!r}')
    file.write_text(text.replace(old, new, 1))

shutil.copytree(here / 'NativePlayer', web / 'src/routes/NativePlayer', dirs_exist_ok=True)
shutil.copy(here / 'useMadarAddon.js', web / 'src/App/useMadarAddon.js')

edit('src/routes/index.js', "const Player = require('./Player');",
     "const Player = window.webkit?.messageHandlers?.madar ? require('./NativePlayer') : require('./Player');")
edit('src/App/App.js', "const styles = require('./styles');",
     "const styles = require('./styles');\nconst useMadarAddon = require('./useMadarAddon');")
edit('src/App/App.js', "    const core = useCore();\n    const profile = useProfile();",
     "    const core = useCore();\n    useMadarAddon();\n    const profile = useProfile();")

images = here.parent / 'brand'
for name in ('logo.png', 'stremio_symbol.png'):
    shutil.copy(images / name, web / 'assets/images' / name)
