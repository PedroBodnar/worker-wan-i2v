#!/usr/bin/env python3
"""Build-time guard: fail the WAN 2.2 I2V worker image build LOUDLY if the required
custom nodes did not actually install, their runtime deps do not import, or the RIFE
flownet weights are missing.

Same rationale as the Pony precedent (serverless/worker-pony-theme/verify_nodes.py):
`comfy-node-install` can exit 0 without a working install, and a git-cloned pack can
land its source but skip its deps. Either way the broken image only surfaces at job
time as `Node '<name>' not found` — every render fails. This script turns that into a
BUILD failure instead.

Three checks, all cheap (no ComfyUI/GPU needed):
  1. Source presence  — grep custom_nodes/ for each required node class, proving the
     pack code was actually installed.
  2. Runtime deps     — import the deps VideoHelperSuite needs (cv2, imageio_ffmpeg);
     source presence is not enough, ComfyUI silently drops a node whose deps fail.
  3. RIFE weights     — assert flownet.pkl was baked, so the first cold render does not
     depend on a runtime network download.
"""
import importlib
import os
import sys

CUSTOM_NODES = "/comfyui/custom_nodes"

# class_type -> pack it comes from (for the error message).
# These are exactly the non-core class_types the 2.6 canonical graph keeps — the exact
# NODE_CLASS_MAPPINGS keys, quoted as they appear in the pack source. NB the NAG key is
# the FULL "KSamplerWithNAG (Advanced)" string, not the substring "KSamplerWithNAG":
# the Phase-4 tracer proved the registry fork (AkshayLaghate/ComfyUI-NAG) ships only
# "KSamplerWithNAG" and NOT the advanced node, yet passed a substring check. Asserting
# the exact advanced key makes a regression to the wrong NAG pack fail the build.
REQUIRED = {
    "KSamplerWithNAG (Advanced)": "ComfyUI-NAG (scottmudge, pinned)",
    "RIFEInterpolation": "ComfyUI-VFI (GACLove)",
    "VHS_VideoCombine": "ComfyUI-VideoHelperSuite",
}

# Runtime deps whose absence makes a pack fail to import (module -> pip name).
# NAG has no extra deps; VFI's (torch/torchvision/numpy/requests) ship in the base.
# VideoHelperSuite is the one that adds deps.
REQUIRED_IMPORTS = {
    "cv2": "opencv-python",
    "imageio_ffmpeg": "imageio-ffmpeg",
}

# RIFE flownet weights — must be baked (GACLove/ComfyUI-VFI otherwise fetches on first
# use). Search the same locations the pack's _get_or_load_model() checks.
FLOWNET_CANDIDATES = [
    "/comfyui/custom_nodes/ComfyUI-VFI/rife/train_log/flownet.pkl",
    "/comfyui/custom_nodes/ComfyUI-VFI/models/flownet.pkl",
    "/comfyui/models/rife/flownet.pkl",
]


def sources():
    for root, _dirs, files in os.walk(CUSTOM_NODES):
        for f in files:
            if f.endswith(".py"):
                yield os.path.join(root, f)


def main() -> int:
    if not os.path.isdir(CUSTOM_NODES):
        print(f"FATAL: {CUSTOM_NODES} does not exist", file=sys.stderr)
        return 1

    text_by_file = {}
    for path in sources():
        try:
            text_by_file[path] = open(path, encoding="utf-8", errors="ignore").read()
        except OSError:
            continue

    missing = []
    for cls, pack in REQUIRED.items():
        needle_class = f"class {cls}"
        needle_map = f'"{cls}"'
        hits = [p for p, t in text_by_file.items() if needle_class in t or needle_map in t]
        status = "OK" if hits else "MISSING"
        print(f"  [{status}] {cls} ({pack}) -> {len(hits)} source file(s)")
        if not hits:
            missing.append((cls, pack))

    if missing:
        print("\nFATAL: required custom node SOURCE not installed:", file=sys.stderr)
        for cls, pack in missing:
            print(f"  - {cls} (from {pack})", file=sys.stderr)
        print(
            "\nThe install step did not actually install these. Fix it before shipping "
            "— a missing node fails every job at runtime with \"Node '<name>' not "
            "found\".",
            file=sys.stderr,
        )
        try:
            present = sorted(os.listdir(CUSTOM_NODES))
            print(f"\ncustom_nodes/ contains: {present}", file=sys.stderr)
        except OSError:
            pass
        return 1

    # Source present is not enough — VideoHelperSuite also needs its deps to import.
    missing_deps = []
    for mod, pip_name in REQUIRED_IMPORTS.items():
        try:
            importlib.import_module(mod)
            print(f"  [OK] import {mod} ({pip_name})")
        except Exception as exc:  # ImportError, and anything a dep raises on import
            print(f"  [MISSING] import {mod} ({pip_name}) -> {type(exc).__name__}: {exc}")
            missing_deps.append((mod, pip_name))

    if missing_deps:
        print("\nFATAL: required runtime dependencies do not import:", file=sys.stderr)
        for mod, pip_name in missing_deps:
            print(f"  - {mod}  (pip install {pip_name})", file=sys.stderr)
        print(
            "\nThe node source is present but these deps are missing, so the pack fails "
            "to import at runtime and its node reports \"not found\". Install the deps "
            "in the image.",
            file=sys.stderr,
        )
        return 1

    # RIFE flownet must be baked so the first cold render does not depend on a network fetch.
    flownet = next((p for p in FLOWNET_CANDIDATES if os.path.isfile(p)), None)
    if flownet:
        size_mb = os.path.getsize(flownet) / 1e6
        print(f"  [OK] flownet.pkl baked -> {flownet} ({size_mb:.1f} MB)")
    else:
        print("\nFATAL: RIFE flownet.pkl is not baked into the image:", file=sys.stderr)
        for p in FLOWNET_CANDIDATES:
            print(f"  - checked {p}", file=sys.stderr)
        print(
            "\nThe download_rife.py build step did not land flownet.pkl. Without it the "
            "first cold render triggers a runtime network download (fragile on a "
            "scale-to-zero worker). Fix the build before shipping.",
            file=sys.stderr,
        )
        return 1

    print("\nAll required custom nodes present, runtime deps import, flownet baked.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
