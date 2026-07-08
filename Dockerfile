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

# --- NAG + VideoHelperSuite: both in the Comfy registry ---
# comfy-node-install resolves a version compatible with the bundled ComfyUI and
# surfaces install errors (comfy-cli hides them). NAG has no extra pip deps.
RUN comfy-node-install comfyui-nag comfyui-videohelpersuite

# comfy-node-install copies node SOURCE but can silently skip Python deps (the exact
# Pony failure: source present, deps missing, node dropped at runtime). Install
# VideoHelperSuite's deps explicitly so VHS_VideoCombine can encode mp4.
RUN pip install --no-cache-dir opencv-python imageio-ffmpeg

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
# FIRST USE. On a scale-to-zero worker that means a fragile network fetch during the
# first cold render. Bake it at BUILD time instead (24.6 MB) via the pack's own
# download script, so every worker already has it. verify_nodes.py fails the build if
# it did not land — so a broken fetch fails HERE, not on the first production render.
RUN python /comfyui/custom_nodes/ComfyUI-VFI/rife/download_rife.py \
      /comfyui/custom_nodes/ComfyUI-VFI/rife/train_log

# Build-time guard (mandatory — same rationale as the Pony image): assert all three
# node SOURCES landed, their runtime deps import, and flownet.pkl is present. A silent
# install failure must fail THIS build, not every render job.
COPY verify_nodes.py /tmp/verify_nodes.py
RUN python /tmp/verify_nodes.py

# Point ComfyUI at the WAN 2.2 weights on the attached network volume (mounted at
# /runpod-volume on serverless). ComfyUI auto-loads this file from its base dir.
# Nothing is downloaded or baked here.
COPY extra_model_paths.yaml /comfyui/extra_model_paths.yaml
