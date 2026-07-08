# Phase 1 — WAN 2.2 volume-layout + RIFE-pack recon

> Verification gate for `plans/video-gen-serverless.md` Phase 1 (PRD gates 1–2).
> Nothing was provisioned or baked. This is the verified path map + pack name that
> feeds Phase 2's `extra_model_paths.yaml` + Dockerfile.

## Method

Inspected the **real** `WAN 2.2` network volume filesystem directly over its
**RunPod S3-compatible API** — no pod deployed, no GPU billed. This is the same
transport the PRD lists as the video-output "plan B", now proven usable for recon:

- Endpoint `https://s3api-eu-ro-1.runpod.io`, bucket = volume id `9gof82m00o`,
  region `EU-RO-1`, creds from repo-root `credentials.txt` (`[runpods3]`, gitignored).
- `aws s3 ls s3://9gof82m00o/... --endpoint-url https://s3api-eu-ro-1.runpod.io`.

The volume is a **full self-contained runpod-slim ComfyUI install** (same shape as
the PONY/ZIMAGE volume) rooted at `runpod-slim/ComfyUI/`. On a serverless worker the
volume mounts at `/runpod-volume`, so the runtime ComfyUI base is
**`/runpod-volume/runpod-slim/ComfyUI/`**.

## Verified model layout (`runpod-slim/ComfyUI/models/`)

| Model class | Loader (graph) | Folder | File(s) present on volume | 1.9 graph needs |
|---|---|---|---|---|
| Diffusion UNET | `UNETLoader` | `diffusion_models/` | `wan2.2_i2v_high_noise_14B_fp16.safetensors` (28.6 GB) · `wan2.2_i2v_low_noise_14B_fp16.safetensors` (28.6 GB) | both ✓ |
| VAE | `VAELoader` | `vae/` | `Wan2_1_VAE_fp32.safetensors` (508 MB) · `wan_2.1_vae.safetensors` (254 MB, unused) | `Wan2_1_VAE_fp32` ✓ |
| Text encoder | `CLIPLoader` | `text_encoders/` | `umt5_xxl_fp16.safetensors` (11.4 GB) | ✓ |
| LoRAs | `loras/` (flat) | `loras/` | see LoRA table below | see gaps G1/G3 |
| RIFE flownet | `RIFEInterpolation` | **bundled in pack** | `custom_nodes/ComfyUI-VFI/rife/train_log/flownet.pkl` (24.6 MB) | ✓ (in-pack, NOT on a models path) |

`unet/`, `clip/`, and `frame_interpolation/` hold only ComfyUI placeholder files —
empty. UNET is served from `diffusion_models/`, the encoder from `text_encoders/`.

### LoRAs present in `loras/` (flat — no `Wan 2.2\I2V\...` subfolders)

| File | Size | Referenced by |
|---|---|---|
| `DR34ML4Y_I2V_14B_HIGH_V2.safetensors` | 307 MB | 1.9 + 2.6 (high @0.7) |
| `DR34ML4Y_I2V_14B_LOW_V2.safetensors` | 311 MB | 1.9 + 2.6 (low @0.7) |
| `wan2.2_i2v_A14b_high_noise_lora_rank64_lightx2v_4step_1022.safetensors` | 635 MB | 1.9 + 2.6 (high @1) |
| `wan2.2_i2v_A14b_low_noise_lora_rank64_lightx2v_4step_1022.safetensors` | 705 MB | 2.6 (low @1) — **added 2026-07-08** via S3 from `lightx2v/Wan2.2-Distill-Loras` (HF) |
| `lightx2v_T2V_14B_cfg_step_distill_v2_lora_rank128_bf16.safetensors` | 1.25 GB | 1.9 low @1 (a T2V distill) |
| `PenInsert_low_noise.safetensors` | 307 MB | 1.9 low @1 |
| `wan2.2_i2v_lightx2v_4steps_lora_v1_high_noise.safetensors` | 1.23 GB | neither graph (newer, Jul 8) |
| `wan2.2_i2v_lightx2v_4steps_lora_v1_low_noise.safetensors` | 1.23 GB | neither graph (newer, Jul 8) |

## Custom-node packs on the volume (`custom_nodes/`)

**Four-pack surface — KEEP (all present):**

| Pack (dir) | Provides (graph node) |
|---|---|
| `ComfyUI-KJNodes` | `ImageResizeKJv2` — start-image resize/crop *(1.9 only; see G2)* |
| `ComfyUI-NAG` | `KSamplerWithNAG (Advanced)` — low-noise sampler |
| `ComfyUI-VFI` | `RIFEInterpolation` — RIFE 16→24 fps |
| `comfyui-videohelpersuite` | `VHS_VideoCombine` — h264 mp4 encode |

**Convenience/branch packs — CUT by the surgery (also installed):** `comfy-mtb`
(`Pick From Batch`, `ColorMatch` — LASTFRAME), `rgthree-comfy` (`Power Lora Loader`,
`Seed`), `ComfyUI_Comfyroll_CustomNodes` (`CR Float To Integer`), `comfyui-easy-use`
(`easy cleanGpuUsed`), `comfyui-mxtoolkit` (`mxSlider2D`), `comfyui-adaptiveprompts`
(`PromptGenerator`). Infra: `ComfyUI-Manager`, `Civicomfy`, `ComfyUI-RunpodDirect`.

### RIFE pack identified

**`ComfyUI-VFI` (GACLove) — `github.com/GACLove/ComfyUI-VFI`.** Confirmed two ways:
(1) the graph's `RIFEInterpolation` signature (`source_fps`/`target_fps`/`scale`/
`model_name=flownet.pkl`/`batch_size`/`use_fp16`) matches this pack exactly — it is
**not** `Fannovel16/ComfyUI-Frame-Interpolation` (that exposes `RIFE VFI` with
`ckpt_name`/`multiplier`); (2) the pack is physically on the volume with its
`flownet.pkl` bundled at `rife/train_log/`. The pack also searches `<models>/rife/`
and `<pack>/models/` as fallbacks — relevant to Phase 2's flownet placement choice.

## Phase-2 mapping (proposed `extra_model_paths.yaml`)

```yaml
wan_volume:
  base_path: /runpod-volume/runpod-slim/ComfyUI/models/
  diffusion_models: diffusion_models
  vae: vae
  text_encoders: text_encoders
  loras: loras
```

**flownet.pkl is not under `models/`** — it ships inside the `ComfyUI-VFI` pack. Phase 2
must guarantee it lands in the image: either the GitHub install pulls it (verify — it
may be git-LFS or first-run auto-download, both unsafe to assume at build time) or bake
the 24.6 MB file, or place it at `models/rife/flownet.pkl` on the volume and map `rife: rife`.

## Gates surfaced by recon — resolution

**DECIDED (Pedro, 2026-07-08): canonical source graph = `i2v_2.6-limpo-bira GOLD Julho LAST ONE 2.json`**
(not the plan's original 1.9). Consequences, all verified:

- **G1 (PenInsert_high missing) — MOOT.** 2.6 dropped PenInsert entirely; the file is not needed.
- **G2 (pack surface) — RESOLVED to 3 packs.** 2.6 uses core `ImageScaleBy`, no `ImageResizeKJv2`,
  so **KJNodes drops out**. Phase 2 image builds against **three packs: NAG, ComfyUI-VFI,
  VideoHelperSuite.** 2.6 fixed LoRA set = `DR34ML4Y_I2V_14B_{HIGH,LOW}_V2 @0.7`
  + `wan2.2_i2v_A14b_{high,low}_noise_lora_rank64_lightx2v_4step_1022 @1`.
- **G3 (low lightx2v missing) — RESOLVED (2026-07-08).**
  `wan2.2_i2v_A14b_low_noise_lora_rank64_lightx2v_4step_1022.safetensors` (739,472,104 B, valid
  safetensors — 1749 tensors, `diffusion_model.blocks.*` keys) was sourced from
  **`huggingface.co/lightx2v/Wan2.2-Distill-Loras`** (the same repo the high variant came from) and
  uploaded to `runpod-slim/ComfyUI/models/loras/` via the S3 API. Verified present on the volume
  (exact-key S3 `ls`). The 2.6 fixed LoRA set is now fully backed on the volume; the fallback
  (repoint to the `..._v1_{high,low}` pair) was **not** needed.

## Acceptance criteria — status

- [x] Real volume dirs for diffusion/LoRAs/VAE/text-encoders/RIFE flownet recorded (actual paths)
- [x] Pack providing `RIFEInterpolation` identified by name — **ComfyUI-VFI (GACLove)**
- [x] Paths map cleanly onto the pack surface — **model *classes* all map; canonical graph decided
      = 2.6 GOLD → 3-pack surface (G2 resolved, G1 moot); the last LoRA gap G3 resolved 2026-07-08 —
      low lightx2v `_1022` uploaded to the volume, 2.6 fixed LoRA set now fully backed**
- [x] Nothing provisioned or baked — recon was read-only over the S3 API
