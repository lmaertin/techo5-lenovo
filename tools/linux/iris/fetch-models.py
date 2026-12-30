#!/usr/bin/env python3
"""Fetch the wake word models for the Iris into <inputs>/iris/models.

The same models, from the same pinned commits and checked against the same sha256, as every techo5 image
carries: the lists are read from tools/fetch-inputs.py of the techo5 that echod is built from. What is
there already and right is not downloaded again. build-echod.sh runs this.

  fetch-models.py --tree <techo5> --out <inputs>/iris/models
"""
import argparse
import importlib.util
import json
import os
import sys

ap = argparse.ArgumentParser()
ap.add_argument('--tree', required=True, help='the techo5 source')
ap.add_argument('--out', required=True, help='where the models go')
a = ap.parse_args()

# techo5's tree has to stay clean (techo5-tree.sh).
sys.dont_write_bytecode = True
tools = os.path.join(os.path.abspath(a.tree), 'tools')
sys.path.insert(0, tools)
spec = importlib.util.spec_from_file_location('fetch_inputs', os.path.join(tools, 'fetch-inputs.py'))
fi = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fi)


def main():
    os.makedirs(a.out, exist_ok=True)
    for m in fi.MODELS:
        for ext in ('json', 'tflite'):
            name = '%s.%s' % (m, ext)
            fi.download_checked('%s/%s' % (fi.MODELS_REPO, name), os.path.join(a.out, name), fi.MODEL_SHA256[name])
    for m, (path, phrase) in fi.EXTRA_MODELS.items():
        name = '%s.tflite' % m
        fi.download_checked('%s/%s' % (fi.EXTRA_MODELS_REPO, path), os.path.join(a.out, name), fi.MODEL_SHA256[name])
        # These come without a manifest: it is written here, as fetch-inputs.py does.
        with open(os.path.join(a.out, '%s.json' % m), 'w') as f:
            json.dump({'wake_word': phrase, 'model': name, 'trained_languages': ['en']}, f, indent=2)
    print('fetch-models: %d wake words in %s' % (len(fi.MODELS) + len(fi.EXTRA_MODELS), a.out))


fi.run_main(main)
