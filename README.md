# worker-wan-i2v — thin ComfyUI serverless image for ETAPA #08 (WAN 2.2 I2V)

Build artifact for **ETAPA #08 video generation** (Phase 2 of
`plans/video-gen-serverless.md`). RunPod builds this image **from GitHub** (no local
Docker) and runs it as a scale-to-zero serverless endpoint that renders the WAN 2.2
I2V **2.6 canonical graph** on demand, replacing the manual video-pod ritual.

Precedent: `serverless/worker-pony-theme/` (the Pony `/theme-experiment` image). This
image replays the same pattern; the differences are documented below.

## What it is

A thin layer on top of the official RunPod ComfyUI worker:

- `FROM runpod/worker-comfyui:5.8.6-base` — ComfyUI + the `/run|/status` handler.
- Installs the **three** custom-node packs the 2.6 graph needs beyond core:
  | Pack | Source | Node the graph uses |
  |------|--------|---------------------|
  | ComfyUI-NAG | Comfy registry (`comfyui-nag`) | `KSamplerWithNAG (Advanced)` |
  | ComfyUI-VFI (GACLove) | **git clone** — not in registry | `RIFEInterpolation` |
  | ComfyUI-VideoHelperSuite | Comfy registry (`comfyui-videohelpersuite`) | `VHS_VideoCombine` |
- Installs VideoHelperSuite's Python deps explicitly (`opencv-python`,
  `imageio-ffmpeg`). NAG needs none; VFI's (`torch/torchvision/numpy/requests`) are in
  the base.
- **Bakes the RIFE `flownet.pkl`** by committing the 24.6 MB file next to the Dockerfile
  and `COPY`-ing it into the pack's `rife/train_log/` (the pack otherwise downloads it on
  first use — fragile on a cold, scale-to-zero worker). Build try #1 tried the pack's own
  `download_rife.py`, but the RunPod builder hangs on the HF Xet CDN redirect and the
  build times out — so the download is removed and the file is shipped in the repo. It is
  the exact `flownet.pkl` from the WAN 2.2 volume's ComfyUI-VFI pack (pod lockstep).
- Runs `verify_nodes.py` at build time — asserts the three node sources landed, their
  runtime deps import, **and** `flownet.pkl` is present, and **fails the build**
  otherwise.
- Copies `extra_model_paths.yaml` so ComfyUI reads the WAN 2.2 weights from the
  attached **WAN 2.2** network volume at runtime.

**No models are baked into the image.** The ~55 GB of WAN weights stay on the volume;
only node code (and the 24.6 MB flownet interpolation net) ship in the image.

> **The build files in this dir must sit at the build repo's ROOT** (`Dockerfile`,
> `extra_model_paths.yaml`, `verify_nodes.py`, and now `flownet.pkl` — 24.6 MB, `COPY`-ed
> by the Dockerfile; this `README.md` is reference only) — RunPod builds from the GitHub
> repo root, not from this content repo. Do **not** add a `.dockerignore` that excludes
> `*.pkl`, or the flownet drops out of the build context and `verify_nodes.py` fails.

## How this differs from the Pony precedent

- **3 packs, decided by recon + graph extraction** (not the plan's original 4). KJNodes
  dropped — 2.6 uses core `ImageScaleBy`, not `ImageResizeKJv2`. See `volume-recon.md`.
- **One pack is git-cloned, not registry-installed.** `comfyui-vfi` returns 404 from
  `api.comfy.org`; GACLove's ComfyUI-VFI is the pack whose `RIFEInterpolation` signature
  matches the pod graph (distinct from Fannovel16's registry pack, which exposes a
  different `RIFE VFI` node).
- **flownet.pkl is baked** (committed + `COPY`, not downloaded), because GACLove/ComfyUI-VFI
  resolves it from its own pack dir / `folder_paths.models_dir` — **not** via
  `extra_model_paths`, so the volume mapping cannot serve it.

### Why the build-time guard exists

`comfy-node-install` (and a bare `git clone` + `pip install`) can leave a broken install
that only surfaces at job time as `Node '<name>' not found`. On the Pony image this bit
twice (missing source, then missing deps). `verify_nodes.py` checks all three layers —
node source, runtime deps, flownet weights — so a broken build fails the RunPod build
instead of shipping.

## Why a custom image at all

`worker-comfyui` **cannot load custom nodes from a network volume** — they must live in
the image. So even though the WAN 2.2 volume carries a full runpod-slim ComfyUI install
(including its own copy of these packs), the serverless worker uses the image's packs,
and this thin image is the *only* viable path.

## Deploy (RunPod console — GitHub build)

GitHub-built serverless endpoints are **console-only** (no API/CLI for creation). This
is **Phase 3** of the plan; recorded here for continuity. One time:

1. Create a dedicated GitHub build repo, copy `Dockerfile`, `extra_model_paths.yaml`,
   `verify_nodes.py` to its **root**, push.
2. RunPod → Settings → Connections → **GitHub** → authorize that repo.
3. Serverless → **New Endpoint** → *Import Git Repository* → pick it.
   - Branch: `main`  ·  Dockerfile path: `Dockerfile` (repo root).
4. Post-configure via REST (`PATCH https://rest.runpod.io/v1/endpoints/<id>`):
   - **Network volume:** `WAN 2.2` (`9gof82m00o`) → region auto-locks to `EU-RO-1`.
   - **GPU:** `RTX 4090` (primary) / `RTX 5090` / `RTX A6000` — all present in EU-RO-1.
     **Not RTX PRO 4500** (pod-only enum); **not A5000/3090** (absent from EU-RO-1).
   - **Workers:** min `0` (scale to zero), max `3`  ·  **FlashBoot:** on.
5. Record the handshake in `.secrets/runpod-wan.json`
   (`{api_key, endpoint_id, network_volume_id, region}`) — leaving `.secrets/runpod.json`
   and its two Pony consumers untouched.

## Open follow-ups

- **VFI version pin (Phase 5 / visual lockstep).** The Dockerfile clones ComfyUI-VFI
  `main`. To stay byte-equivalent to the pod, pin to the commit matching the version in
  the volume's `custom_nodes/ComfyUI-VFI`.
- **Cold start.** Each cold worker reads ~55 GB from the volume before its first job
  (minutes). FlashBoot + max 3 workers bound it.
