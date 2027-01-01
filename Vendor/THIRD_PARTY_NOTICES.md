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
  - Source: https://github.com/snakers4/silero-vad
  - License: MIT License

```text
MIT License

Copyright (c) 2020-present Silero Team

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## FluidAudio

- Source: https://github.com/FluidInference/FluidAudio
- Pinned revision: `7e73ea3099706a21cf06e478c4440d1e9cdd0830`
- License: Apache License 2.0 (see [`TINYASR_LICENSE`](TINYASR_LICENSE) for the Apache 2.0 text)

### FastClusterWrapper (`fastcluster`)

- Linked via FluidAudio (`FastClusterWrapper` target)
- Source: https://github.com/FluidInference/FluidAudio (`ThirdPartyLicenses/fastcluster-LICENSE.md` at `7e73ea3099706a21cf06e478c4440d1e9cdd0830`)

```text
Copyright:
  * Until package version 1.1.23: © 2011 Daniel Müllner <https://danifold.net>
  * All changes from version 1.1.24 on: © Google Inc. <https://www.google.com>
All rights reserved.

Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:

  * Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.
  * Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following disclaimer in the documentation and/or other materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```
