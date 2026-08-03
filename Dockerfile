# Thin worker-comfyui image for ETAPA #08 video generation (WAN 2.2 I2V serverless).
#
# Base = official RunPod ComfyUI serverless worker (ComfyUI + the /run|/status job
# handler baked in). We add ONLY the THREE custom-node packs the 2.6 canonical graph
# needs beyond core ComfyUI. Models are NEVER baked — they are served at runtime from
# the WAN 2.2 network volume (`9gof82m00o`) via extra_model_paths.yaml.
#
# Pack surface decided by Phase-1 recon + graph class extraction (3 packs, NOT 4 —
# KJNodes dropped because 2.6 uses core ImageScaleBy; PenInsert/rgthree dropped):
#   ComfyUI-NAG          -> KSamplerWithNAG (Advanced)  (low-noise sampler)
#   GACLove/ComfyUI-VFI  -> RIFEInterpolation           (RIFE 16->24 fps)
#   VideoHelperSuite     -> VHS_VideoCombine            (h264 mp4 encode)
#
# Why a custom image at all: worker-comfyui CANNOT load custom nodes from a network
# volume — they must live in the image. Same constraint as the Pony precedent
# (serverless/worker-pony-theme/). Only the packs' node CODE ships here; the ~55 GB
# of WAN weights stay on the volume.
FROM runpod/worker-comfyui:5.8.6-base

# --- VideoHelperSuite: from the Comfy registry (this one is the canonical pack) ---
# comfy-node-install resolves a version compatible with the bundled ComfyUI and
# surfaces install errors (comfy-cli hides them).
RUN comfy-node-install comfyui-videohelpersuite

# comfy-node-install copies node SOURCE but can silently skip Python deps (the exact
# Pony failure: source present, deps missing, node dropped at runtime). Install
# VideoHelperSuite's deps explicitly so VHS_VideoCombine can encode mp4.
RUN pip install --no-cache-dir opencv-python imageio-ffmpeg

# --- ComfyUI-NAG (git clone, pinned) — NOT the Comfy registry ---
# The Phase-4 tracer (2026-07-09) proved the registry's `comfyui-nag` resolves to a
# STALE FORK (AkshayLaghate/ComfyUI-NAG v1.0.0) that registers only `KSamplerWithNAG`
# and `NAGCFGGuider` — it does NOT ship the `KSamplerWithNAG (Advanced)` node the 2.6
# graph's low-noise sampler uses. Job failed at runtime with
#   Node 'KSamplerWithNAG (Advanced)' not found. The custom node may not be installed.
# The pod uses scottmudge/ComfyUI-NAG (properties.aux_id on the pod graph node), so
# install THAT pack, pinned to the pod's commit for visual lockstep. It has no
# requirements.txt / pyproject — its deps (torch/etc.) ship in the base image.
RUN git clone https://github.com/scottmudge/ComfyUI-NAG \
      /comfyui/custom_nodes/ComfyUI-NAG \
  && git -C /comfyui/custom_nodes/ComfyUI-NAG \
      checkout c6f27116a8259f5b501d498a09e51c82fa72e35f

# --- ComfyUI-VFI (GACLove): NOT in the Comfy registry (api.comfy.org 404) ---
# Must be git-cloned. This is the pack whose RIFEInterpolation signature matches the
# pod graph (source_fps/target_fps/scale/model_name=flownet.pkl/batch_size/use_fp16) —
# distinct from Fannovel16/comfyui-frame-interpolation, which exposes a different
# `RIFE VFI` node. Its deps (torch/torchvision/numpy/requests) are already in the base.
# TODO(lockstep, Phase 5): pin to the commit matching the version on the volume's
# custom_nodes/ComfyUI-VFI so serverless output stays byte-equivalent to the pod.
RUN git clone --depth 1 https://github.com/GACLove/ComfyUI-VFI \
      /comfyui/custom_nodes/ComfyUI-VFI \
  && pip install --no-cache-dir -r /comfyui/custom_nodes/ComfyUI-VFI/requirements.txt

# RIFE flownet.pkl is NOT committed in the pack — GACLove/ComfyUI-VFI downloads it on
# FIRST USE. Baking it at build via the pack's download_rife.py FAILED (try #1): the
# RunPod builder hangs inside requests.get() on the HF Xet CDN redirect
# (huggingface.co is reachable, but the us.aws.cdn.hf.co fetch stalls), so the step
# never returns and the build times out — the log dies right after "Starting download"
# with no progress, no error, no cleanup. pip/git/registry all have egress; only the HF
# CDN download is the fragile link. So we COMMIT the 24.6 MB flownet.pkl next to this
# Dockerfile — the EXACT file pulled from the WAN 2.2 volume's ComfyUI-VFI pack (best
# for pod lockstep) — and COPY it in. No build-time fetch, no first-cold-render fetch.
# verify_nodes.py still asserts it landed. The train_log/ dir already exists from the
# git clone above (it holds the pack's IFNet/RIFE arch code).
COPY flownet.pkl /comfyui/custom_nodes/ComfyUI-VFI/rife/train_log/flownet.pkl

# --- Patch the stock handler to RETURN VIDEO (Phase-4 tracer, 2026-08-03) ---
# The 2.6 graph ends in VHS_VideoCombine, which ComfyUI reports under the "gifs" output
# key. The stock worker-comfyui handler (through 5.8.6) harvests ONLY "images" and drops
# every other key with a warning — so a fully-rendered clip came back as
# {"images": [], "status": "success_no_images"}: mp4 written on the worker, never
# returned (the S3 branch is inside the images loop too, so plan-B didn't help either).
# patch_handler.py feeds "gifs" through the SAME per-file body as images, so the mp4
# returns inline as base64. It fails the build if the base image's handler no longer
# matches its anchors (same fail-loud contract as verify_nodes.py).
COPY patch_handler.py /tmp/patch_handler.py
RUN python /tmp/patch_handler.py

# Build-time guard (mandatory — same rationale as the Pony image): assert all three
# node SOURCES landed, their runtime deps import, and flownet.pkl is present. A silent
# install failure must fail THIS build, not every render job.
COPY verify_nodes.py /tmp/verify_nodes.py
RUN python /tmp/verify_nodes.py

# Point ComfyUI at the WAN 2.2 weights on the attached network volume (mounted at
# /runpod-volume on serverless). ComfyUI auto-loads this file from its base dir.
# Nothing is downloaded or baked here.
COPY extra_model_paths.yaml /comfyui/extra_model_paths.yaml
