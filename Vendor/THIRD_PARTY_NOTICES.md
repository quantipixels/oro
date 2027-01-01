# Third-Party Notices

## tinyasr

- Source: https://github.com/dkaraush/tinyasr
- Pinned commit: `c2e03f26442ab2e4b9e14c3919a85eede2f86d84`
- License: Apache License 2.0 (full text in [`TINYASR_LICENSE`](TINYASR_LICENSE))
- Built as: `MACOSX_DEPLOYMENT_TARGET=14.0 cargo build --release --features c-api` -> `Vendor/CTinyASR.xcframework`

### Model files (not committed to git)

- `en-es-it-pt.tzf` (36,923,569 bytes)
  - SHA-256: `93d31b5893148bc52012611ad0075fd84d1b51eee5b32bac8fca39fa1c8afdf3`
  - Source archive: `models/en-es-it-pt.tzf.gz` (SHA-256: `7f2dcfcf16abd076769291aff538afa48ae08697c1ec69b90c7b9896f28b2e20`)
  - License: Apache License 2.0; trained primarily on YODAS v3 (ESPnet, CC BY 3.0).
- `silero_vad.onnx` (2,204,103 bytes)
  - SHA-256: `f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31`
  - Source archive: `models/silero_vad.onnx.gz` (SHA-256: `4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13`)
  - License: MIT (https://github.com/snakers4/silero-vad).

## FluidAudio

- Source: https://github.com/FluidInference/FluidAudio
- Pinned revision: `7e73ea3099706a21cf06e478c4440d1e9cdd0830`
- License: Apache License 2.0 (see [`TINYASR_LICENSE`](TINYASR_LICENSE) for the Apache 2.0 text)

### FastClusterWrapper (`fastcluster`)

- Linked via FluidAudio (`FastClusterWrapper` target)
- Source: https://github.com/FluidInference/FluidAudio (`Sources/FastClusterWrapper`), wrapping `fastcluster` by Daniel Müllner
- License: BSD-2-Clause (`fastcluster`) / Apache License 2.0 (`FluidAudio`)
