# Third-party notices

The Pim app contains or uses the works below.
Pim Keyboard includes the typing engine and its data. The llama.cpp and MLX helpers and their licences ship only with the main app.
Each one stays under its own licence.
Pim's own code is under the Apache License 2.0, see `LICENSE` and `NOTICE`.
The English word list and the two letter models are data, and `DATA-NOTICE.md` says what is known about where they come from.

## Checked versions

These notices were read against the versions that the build scripts pin.
`scripts/check-bundle.py` stops the build when a script pins a version that is not named here.
Read the licences of the new version before changing this table.

| Work | Pinned in | Version |
| --- | --- | --- |
| llama.cpp and ggml | `scripts/build-local-model.sh` | commit `1579b02545274244eb159d204218d8dfab37baf0`, archive SHA-256 `4dbb399c78926173db017bf6305c2293193d6701def327ecb886790ec8016862` |
| MLX | `scripts/build-voice.sh` | `0.32.5`, wheel SHA-256 `c662c3543b9c5da2cbe121269cdf099d14447a48dac2d4d3e96965df3629c787` |
| langslip | `scripts/build-langslip.sh` | commit `47c0f46fb1ea3b1d0207695eb256147960c7e5cd`, archive SHA-256 `3c30014c07c3462b2d97a7d75577d12f8b4d3ead688d5c4c7203c31376da053b` |
| Rust crates | `Cargo.lock` | aho-corasick 1.1.5, memchr 2.8.4, regex 1.13.2, regex-automata 0.4.19, regex-syntax 0.8.12 |
| Rust standard library | not pinned | the notices of the toolchain that built the app are copied beside this file |

## Files beside this one

| File | Covers |
| --- | --- |
| `LICENSE` and `NOTICE` | Pim's own code |
| `llama.cpp-LICENSE.txt` | llama.cpp and ggml |
| `llama.cpp-jsonhpp-LICENSE.txt` | the JSON library in the llama.cpp source, which Pim's helper does not use |
| `MLX-LICENSE.txt` | MLX, only in the build for Apple silicon |
| `Rust-COPYRIGHT-library.html` | the Rust standard library and the crates inside it |
| `Langslip/LICENSE.txt` and `Langslip/NOTICE.md`, inside `TypingAssistant_TypingAssistantCore.bundle` | langslip, Unicode ICU and CLDR data, 12dicts |
| `LayoutEngine/NOTICE.txt`, inside `TypingAssistant_TypingAssistantCore.bundle` | the data of the Auto and Suggest engine, and the word breaker and the lists inside it |
| `DATA-NOTICE.md`, inside `TypingAssistant_TypingAssistantCore.bundle` | the word list `en_words.txt`, which is under CC BY-SA 4.0, and what is known about `layout-thai.lm` and `layout-english.lm` |
| `RightType-LICENSE.txt`, inside `TypingAssistant_TypingAssistantCore.bundle` | RightType, the project through which the word list reached Pim. It does not cover the list itself |

## Translation helper, `Contents/Helpers/TypingAssistantModel`

| Work | Used for | Copyright | Licence |
| --- | --- | --- | --- |
| [llama.cpp and ggml](https://github.com/ggml-org/llama.cpp) | running GGUF models | Copyright (c) 2023-2026 The ggml authors | MIT |
| [llamafile](https://github.com/Mozilla-Ocho/llamafile) `sgemm.cpp` | matrix products | Copyright 2024 Mozilla Foundation | MIT |
| [YaRN](https://github.com/jquesnelle/yarn) | position scaling in `ops.cpp` and `rope.metal` | Copyright (c) 2023 Jeffrey Quesnelle and Bowen Peng | MIT |
| [ggllm.cpp](https://github.com/cmp-nct/ggllm.cpp) | tokenizer in `llama-vocab.cpp` | Copyright (c) 2023 https://github.com/cmp-nct. This project includes work that is Copyright (c) 2023 by Georgi Gerganov | MIT |
| [Arm Optimized Routines](https://github.com/ARM-software/optimized-routines) | exponential function in `vec.h` | Copyright (c) 1999-2022, Arm Limited | MIT, or Apache-2.0 with LLVM exception. Used here under MIT |
| [FP16](https://github.com/Maratyszcza/FP16) | half-precision numbers in `ggml-impl.h` | Copyright (c) 2017 Facebook Inc., Copyright (c) 2017 Georgia Institute of Technology, Copyright 2019 Google LLC | MIT |
| [Unicode Character Database](https://www.unicode.org/ucd/) | character tables in `unicode-data.cpp` | Copyright © 1991-2026 Unicode, Inc. | Unicode-3.0 |

The DRY sampler in `llama-sampler.cpp` was ported from KoboldCpp. [The change in llama.cpp](https://github.com/ggml-org/llama.cpp/pull/9702) names its author, pi6am, as co-author and records permission to use that version.
The Z-algorithm in the same file is adapted from the public domain version by [Ivan Yurchenko](https://github.com/ivanyu/string-algorithms).

## Voice, `Contents/Frameworks`, `mlx.metallib` and `Contents/Helpers/PimLomasub`

These works are inside the MLX package that Apple publishes.

| Work | Used for | Copyright | Licence |
| --- | --- | --- | --- |
| [MLX](https://github.com/ml-explore/mlx) | running the speech model | Copyright © 2023 Apple Inc. | MIT |
| [metal-cpp](https://developer.apple.com/metal/cpp/) | calling Metal from C++ | Copyright © 2024 Apple Inc. | Apache-2.0 |
| [JSON for Modern C++](https://github.com/nlohmann/json) 3.11.3 | reading model files | Copyright (c) 2013-2022 Niels Lohmann. Number printing: Copyright (c) 2009 Florian Loitsch. UTF-8 decoder: Copyright (c) 2008-2009 Björn Hoehrmann | MIT |
| [gguflib](https://github.com/antirez/gguf-tools) `8fa6eb6` | reading GGUF files | Copyright (C) 2024 Salvatore Sanfilippo. Copyright (c) 2022 Georgi Gerganov, as its licence file states | MIT |
| [FP16](https://github.com/Maratyszcza/FP16) | half-precision numbers in gguflib | Copyright (c) 2017 Facebook Inc., Copyright (c) 2017 Georgia Institute of Technology, Copyright 2019 Google LLC | MIT |
| [{fmt}](https://github.com/fmtlib/fmt) 12.1.0 | text formatting | Copyright (c) 2012 - present, Victor Zverovich and {fmt} contributors. Character tables made with a script from Rust: Copyright (c) The Rust Project Contributors | MIT, with an exception for compiled code |
| [PocketFFT](https://gitlab.mpcdf.mpg.de/mtr/pocketfft) | Fourier transforms on the processor | Max-Planck-Society, Peter Bell, Matteo Frigo and Massachusetts Institute of Technology, full lines below | BSD-3-Clause |
| V8 small vector | `small_vector.h` | Copyright © 2018 the V8 project authors | BSD-3-Clause |
| [ThreadPool](https://github.com/progschj/ThreadPool), changed by MLX | `threadpool.h` | Copyright (c) 2012 Jakob Progsch, Václav Zeman | zlib |
| [PyTorch](https://github.com/pytorch/pytorch) | `hypot`, 8-bit floating point, `erf` on the processor | Facebook, Inc. and others, full lines below | BSD-3-Clause |
| [functional_algorithms](https://github.com/pearu/functional_algorithms) | origin of the PyTorch `hypot` | Copyright (c) 2024, Pearu Peterson | BSD-3-Clause |
| [CUB](https://github.com/NVIDIA/cccl/tree/main/cub) | merge sort in `sort.h` | Copyright (c) 2010-2011, Duane Merrill. Copyright (c) 2011-2018, NVIDIA CORPORATION | BSD-3-Clause |
| [Thrust](https://github.com/NVIDIA/cccl/tree/main/thrust) `cexpf.h` | complex exponential | Copyright © 2008-2013 NVIDIA Corporation, Copyright © 2013 Filipe RNC Maia | Apache-2.0 |
| [FreeBSD msun](https://github.com/freebsd/freebsd-src/tree/main/lib/msun) `s_cexpf.c` and `k_exp.c` | origin of the Thrust `cexpf.h` | Copyright (c) 2011 David Schultz | BSD-2-Clause |
| [JAX](https://github.com/jax-ml/jax) | random numbers in `threefry.h` and `random.cpp` | Copyright 2018 The JAX Authors | Apache-2.0 |
| [supervised-lda](https://github.com/angeloskath/supervised-lda) | reading NumPy files in `load.cpp` | Copyright (c) 2016 Angelos Katharopoulos & Despoina Paschalidou | MIT |
| [NumPy](https://github.com/numpy/numpy) | `einsum.cpp` | Copyright (c) 2005-2024, NumPy Developers | BSD-3-Clause |
| [opt_einsum](https://github.com/dgasmith/opt_einsum) | `einsum.cpp` | Copyright (c) 2014 Daniel Smith | MIT |
| [fastermath](https://github.com/akohlmey/fastermath) | exponential function in `simd/math.h` | Copyright (c) 2012,2013 Axel Kohlmeyer | BSD-3-Clause |
| [NEON mathfun](https://github.com/JishinMaster/simd_utils) | sine and cosine in `simd/math.h` | Copyright (C) 2011 Julien Pommier | zlib |
| [Cephes Math Library](https://www.netlib.org/cephes/) | origin of the two rows above | Copyright 1984, 1985, 1987, 1988, 1992 by Stephen L. Moshier | Free use, as its readme states below |
| `expm1f.h` | exponential function on the graphics processor | Copyright (c) 2015-2023 Norbert Juffa | BSD-2-Clause |
| `erf` and `erfinv` | see the next section | njuffa on Stack Overflow | CC BY-SA 4.0 |

### `erf` and `erfinv`

MLX contains an error function and an inverse error function that follow two answers by the user [njuffa](https://stackoverflow.com/users/780717/njuffa) on Stack Overflow:

- `erf` in `mlx/backend/metal/kernels/erf.h` follows ["Efficient faithfully-rounded implementation of error function erff()"](https://stackoverflow.com/a/35148199), revision 4.
- `erfinv` in the same file and in `mlx/backend/cpu/simd/math.h` uses the numbers of [a second answer](https://stackoverflow.com/a/49743348), revision 3.

Both revisions are published under the [Creative Commons Attribution-ShareAlike 4.0 International licence](https://creativecommons.org/licenses/by-sa/4.0/), without warranty.
Changes: the MLX project rewrote them for the Metal shading language and for its processor code, and kept only the variant of `erf` that calls `expm1f`.
Pim did not change them further.
Where that licence applies to these functions, they stay under it.
Their source can be read in [MLX 0.32.5](https://github.com/ml-explore/mlx/tree/v0.32.5/mlx/backend).

## Rust engine, inside `Contents/MacOS/TypingAssistant`

The [Rust standard library](https://github.com/rust-lang/rust) is linked into the app.
Copyright The Rust Project Developers, MIT or Apache-2.0.
It contains other crates.
`Rust-COPYRIGHT-library.html` holds the notices for all of them, copied from the toolchain that built this app.
Pim's own Rust engine uses these crates besides, from the copies in `rust/vendor`:

| Work | Used for | Copyright | Licence |
| --- | --- | --- | --- |
| [aho-corasick](https://github.com/BurntSushi/aho-corasick) 1.1.5 | finding many words at once | Copyright (c) 2015 Andrew Gallant | Unlicense or MIT. Used here under MIT |
| [memchr](https://github.com/BurntSushi/memchr) 2.8.4 | finding bytes | Copyright (c) 2015 Andrew Gallant | Unlicense or MIT. Used here under MIT |
| [regex](https://github.com/rust-lang/regex) 1.13.2, with regex-automata 0.4.19 and regex-syntax 0.8.12 | patterns in the Auto and Suggest engine | Copyright (c) 2014 The Rust Project Developers | MIT or Apache-2.0. Used here under MIT |

## Works named only as a reference

The sources above also point to these works for a formula or a method, without saying that code was copied:
[SentencePiece](https://github.com/google/sentencepiece) (Apache-2.0), [VkFFT](https://github.com/DTolm/VkFFT) (MIT, Copyright (c) 2020 - present Dmitrii Tolmachev), [TensorFlow](https://github.com/tensorflow/tensorflow) (Apache-2.0), [Hugging Face Transformers](https://github.com/huggingface/transformers) (Apache-2.0), [Segment Anything](https://github.com/facebookresearch/segment-anything) (Apache-2.0) and [Mamba](https://github.com/state-spaces/mamba) (Apache-2.0), among others.

## Models

Pim does not contain a translation, writing or speech model.
It downloads the first and the third when asked, and imports the second from a file.

| Model | Publisher | Licence on its page |
| --- | --- | --- |
| [ChindaMT 4B](https://huggingface.co/iapp/ChindaMT-4B), GGUF by [mradermacher](https://huggingface.co/mradermacher/ChindaMT-4B-GGUF) | iApp | Apache-2.0 |
| [Gemma 4 E2B](https://huggingface.co/google/gemma-4-E2B-it) | Google | Apache-2.0 |
| [Lomasub](https://huggingface.co/lomasub/lomasub-open), based on OpenAI Whisper small | Lomasub | Apache-2.0 |

## Licence texts

### MIT licence

This text applies to every work marked MIT above, together with its copyright line.

```text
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

### PocketFFT, BSD-3-Clause

```text
This file is part of pocketfft.

Copyright (C) 2010-2022 Max-Planck-Society
Copyright (C) 2019-2020 Peter Bell

For the odd-sized DCT-IV transforms:
  Copyright (C) 2003, 2007-14 Matteo Frigo
  Copyright (C) 2003, 2007-14 Massachusetts Institute of Technology

Authors: Martin Reinecke, Peter Bell

All rights reserved.

Redistribution and use in source and binary forms, with or without modification,
are permitted provided that the following conditions are met:

* Redistributions of source code must retain the above copyright notice, this
  list of conditions and the following disclaimer.
* Redistributions in binary form must reproduce the above copyright notice, this
  list of conditions and the following disclaimer in the documentation and/or
  other materials provided with the distribution.
* Neither the name of the copyright holder nor the names of its contributors may
  be used to endorse or promote products derived from this software without
  specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND
ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR
ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
(INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON
ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

### V8 small vector, BSD-3-Clause

```text
Copyright © 2025 Apple Inc.
Copyright © 2018 the V8 project authors.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are
met:

    * Redistributions of source code must retain the above copyright
      notice, this list of conditions and the following disclaimer.
    * Redistributions in binary form must reproduce the above
      copyright notice, this list of conditions and the following
      disclaimer in the documentation and/or other materials provided
      with the distribution.
    * Neither the name of Google Inc. nor the names of its
      contributors may be used to endorse or promote products derived
      from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
"AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

### PyTorch, BSD-3-Clause

```text
From PyTorch:

Copyright (c) 2016-     Facebook, Inc            (Adam Paszke)
Copyright (c) 2014-     Facebook, Inc            (Soumith Chintala)
Copyright (c) 2011-2014 Idiap Research Institute (Ronan Collobert)
Copyright (c) 2012-2014 Deepmind Technologies    (Koray Kavukcuoglu)
Copyright (c) 2011-2012 NEC Laboratories America (Koray Kavukcuoglu)
Copyright (c) 2011-2013 NYU                      (Clement Farabet)
Copyright (c) 2006-2010 NEC Laboratories America (Ronan Collobert, Leon Bottou, Iain Melvin, Jason Weston)
Copyright (c) 2006      Idiap Research Institute (Samy Bengio)
Copyright (c) 2001-2004 Idiap Research Institute (Ronan Collobert, Samy Bengio, Johnny Mariethoz)

From Caffe2:

Copyright (c) 2016-present, Facebook Inc. All rights reserved.

All contributions by Facebook:
Copyright (c) 2016 Facebook Inc.

All contributions by Google:
Copyright (c) 2015 Google Inc.
All rights reserved.

All contributions by Yangqing Jia:
Copyright (c) 2015 Yangqing Jia
All rights reserved.

All contributions by Kakao Brain:
Copyright 2019-2020 Kakao Brain

All contributions by Cruise LLC:
Copyright (c) 2022 Cruise LLC.
All rights reserved.

All contributions by Tri Dao:
Copyright (c) 2024 Tri Dao.
All rights reserved.

All contributions by Arm:
Copyright (c) 2021, 2023-2025 Arm Limited and/or its affiliates

All contributions from Caffe:
Copyright(c) 2013, 2014, 2015, the respective contributors
All rights reserved.

All other contributions:
Copyright(c) 2015, 2016 the respective contributors
All rights reserved.

Caffe2 uses a copyright model similar to Caffe: each contributor holds
copyright over their contributions to Caffe2. The project versioning records
all such contribution and copyright details. If a contributor wants to further
mark their specific copyright on a particular contribution, they should
indicate their copyright solely in the commit message of the change when it is
committed.

All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright
   notice, this list of conditions and the following disclaimer.

2. Redistributions in binary form must reproduce the above copyright
   notice, this list of conditions and the following disclaimer in the
   documentation and/or other materials provided with the distribution.

3. Neither the names of Facebook, Deepmind Technologies, NYU, NEC Laboratories America
   and IDIAP Research Institute nor the names of its contributors may be
   used to endorse or promote products derived from this software without
   specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE
LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
POSSIBILITY OF SUCH DAMAGE.
```

### functional_algorithms, BSD-3-Clause

```text
BSD 3-Clause License

Copyright (c) 2024, Pearu Peterson

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this
   list of conditions and the following disclaimer.

2. Redistributions in binary form must reproduce the above copyright notice,
   this list of conditions and the following disclaimer in the documentation
   and/or other materials provided with the distribution.

3. Neither the name of the copyright holder nor the names of its
   contributors may be used to endorse or promote products derived from
   this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

### CUB, BSD-3-Clause

```text
Copyright (c) 2010-2011, Duane Merrill.  All rights reserved.
Copyright (c) 2011-2018, NVIDIA CORPORATION.  All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:
   *  Redistributions of source code must retain the above copyright
      notice, this list of conditions and the following disclaimer.
   *  Redistributions in binary form must reproduce the above copyright
      notice, this list of conditions and the following disclaimer in the
      documentation and/or other materials provided with the distribution.
   *  Neither the name of the NVIDIA CORPORATION nor the
      names of its contributors may be used to endorse or promote products
      derived from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND
ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL NVIDIA CORPORATION BE LIABLE FOR ANY
DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
(INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

### NumPy, BSD-3-Clause

```text
Copyright (c) 2005-2024, NumPy Developers.
All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are
met:

    * Redistributions of source code must retain the above copyright
       notice, this list of conditions and the following disclaimer.

    * Redistributions in binary form must reproduce the above
       copyright notice, this list of conditions and the following
       disclaimer in the documentation and/or other materials provided
       with the distribution.

    * Neither the name of the NumPy Developers nor the names of any
       contributors may be used to endorse or promote products derived
       from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
"AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

### fastermath, BSD-3-Clause

```text
Copyright (c) 2012,2013   Axel Kohlmeyer <akohlmey@gmail.com>
All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions
are met:

* Redistributions of source code must retain the above copyright
  notice, this list of conditions and the following disclaimer.
* Redistributions in binary form must reproduce the above copyright
  notice, this list of conditions and the following disclaimer in the
  documentation and/or other materials provided with the distribution.
* Neither the name of the <organization> nor the
  names of its contributors may be used to endorse or promote products
  derived from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
ARE DISCLAIMED. IN NO EVENT SHALL <COPYRIGHT HOLDER> BE LIABLE FOR ANY
DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
(INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

### `expm1f`, BSD-2-Clause

```text
Copyright (c) 2015-2023 Norbert Juffa
All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions
are met:

1. Redistributions of source code must retain the above copyright
   notice, this list of conditions and the following disclaimer.

2. Redistributions in binary form must reproduce the above copyright
   notice, this list of conditions and the following disclaimer in the
   documentation and/or other materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
"AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

### FreeBSD msun, BSD-2-Clause

```text
Copyright (c) 2011 David Schultz <das@FreeBSD.ORG>
All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions
are met:
1. Redistributions of source code must retain the above copyright
   notice, this list of conditions and the following disclaimer.
2. Redistributions in binary form must reproduce the above copyright
   notice, this list of conditions and the following disclaimer in the
   documentation and/or other materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY THE AUTHOR AND CONTRIBUTORS ``AS IS'' AND
ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
ARE DISCLAIMED.  IN NO EVENT SHALL THE AUTHOR OR CONTRIBUTORS BE LIABLE
FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS
OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION)
HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT
LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY
OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF
SUCH DAMAGE.

```

### ThreadPool, zlib

```text
Copyright (c) 2012 Jakob Progsch, Václav Zeman

This software is provided 'as-is', without any express or implied
warranty. In no event will the authors be held liable for any damages
arising from the use of this software.

Permission is granted to anyone to use this software for any purpose,
including commercial applications, and to alter it and redistribute it
freely, subject to the following restrictions:

   1. The origin of this software must not be misrepresented; you must not
   claim that you wrote the original software. If you use this software
   in a product, an acknowledgment in the product documentation would be
   appreciated but is not required.

   2. Altered source versions must be plainly marked as such, and must not be
   misrepresented as being the original software.

   3. This notice may not be removed or altered from any source
   distribution.
```

### NEON mathfun, zlib

```text
Copyright (C) 2011  Julien Pommier

This software is provided 'as-is', without any express or implied
warranty.  In no event will the authors be held liable for any damages
arising from the use of this software.

Permission is granted to anyone to use this software for any purpose,
including commercial applications, and to alter it and redistribute it
freely, subject to the following restrictions:

1. The origin of this software must not be misrepresented; you must not
   claim that you wrote the original software. If you use this software
   in a product, an acknowledgment in the product documentation would be
   appreciated but is not required.
2. Altered source versions must be plainly marked as such, and must not be
   misrepresented as being the original software.
3. This notice may not be removed or altered from any source distribution.

(this is the zlib license)
```

### Cephes Math Library, as stated in its readme

```text
   Some software in this archive may be from the book _Methods and
Programs for Mathematical Functions_ (Prentice-Hall or Simon & Schuster
International, 1989) or from the Cephes Mathematical Library, a
commercial product. In either event, it is copyrighted by the author.
What you see here may be used freely but it comes with no support or
guarantee.

   The two known misprints in the book are repaired here in the
source listings for the gamma function and the incomplete beta
integral.


   Stephen L. Moshier
   moshier@na-net.ornl.gov
```

### Unicode License v3

```text
UNICODE LICENSE V3

COPYRIGHT AND PERMISSION NOTICE

Copyright © 1991-2026 Unicode, Inc.

NOTICE TO USER: Carefully read the following legal agreement. BY
DOWNLOADING, INSTALLING, COPYING OR OTHERWISE USING DATA FILES, AND/OR
SOFTWARE, YOU UNEQUIVOCALLY ACCEPT, AND AGREE TO BE BOUND BY, ALL OF THE
TERMS AND CONDITIONS OF THIS AGREEMENT. IF YOU DO NOT AGREE, DO NOT
DOWNLOAD, INSTALL, COPY, DISTRIBUTE OR USE THE DATA FILES OR SOFTWARE.

Permission is hereby granted, free of charge, to any person obtaining a
copy of data files and any associated documentation (the "Data Files") or
software and any associated documentation (the "Software") to deal in the
Data Files or Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, and/or sell
copies of the Data Files or Software, and to permit persons to whom the
Data Files or Software are furnished to do so, provided that either (a)
this copyright and permission notice appear with all copies of the Data
Files or Software, or (b) this copyright and permission notice appear in
associated Documentation.

THE DATA FILES AND SOFTWARE ARE PROVIDED "AS IS", WITHOUT WARRANTY OF ANY
KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT OF
THIRD PARTY RIGHTS.

IN NO EVENT SHALL THE COPYRIGHT HOLDER OR HOLDERS INCLUDED IN THIS NOTICE
BE LIABLE FOR ANY CLAIM, OR ANY SPECIAL INDIRECT OR CONSEQUENTIAL DAMAGES,
OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS,
WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION,
ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THE DATA
FILES OR SOFTWARE.

Except as contained in this notice, the name of a copyright holder shall
not be used in advertising or otherwise to promote the sale, use or other
dealings in these Data Files or Software without prior written
authorization of the copyright holder.
```

### Apache License 2.0

This text applies to every work marked Apache-2.0 above, together with its copyright line.

```text
                                 Apache License
                           Version 2.0, January 2004
                        http://www.apache.org/licenses/

   TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION

   1. Definitions.

      "License" shall mean the terms and conditions for use, reproduction,
      and distribution as defined by Sections 1 through 9 of this document.

      "Licensor" shall mean the copyright owner or entity authorized by
      the copyright owner that is granting the License.

      "Legal Entity" shall mean the union of the acting entity and all
      other entities that control, are controlled by, or are under common
      control with that entity. For the purposes of this definition,
      "control" means (i) the power, direct or indirect, to cause the
      direction or management of such entity, whether by contract or
      otherwise, or (ii) ownership of fifty percent (50%) or more of the
      outstanding shares, or (iii) beneficial ownership of such entity.

      "You" (or "Your") shall mean an individual or Legal Entity
      exercising permissions granted by this License.

      "Source" form shall mean the preferred form for making modifications,
      including but not limited to software source code, documentation
      source, and configuration files.

      "Object" form shall mean any form resulting from mechanical
      transformation or translation of a Source form, including but
      not limited to compiled object code, generated documentation,
      and conversions to other media types.

      "Work" shall mean the work of authorship, whether in Source or
      Object form, made available under the License, as indicated by a
      copyright notice that is included in or attached to the work
      (an example is provided in the Appendix below).

      "Derivative Works" shall mean any work, whether in Source or Object
      form, that is based on (or derived from) the Work and for which the
      editorial revisions, annotations, elaborations, or other modifications
      represent, as a whole, an original work of authorship. For the purposes
      of this License, Derivative Works shall not include works that remain
      separable from, or merely link (or bind by name) to the interfaces of,
      the Work and Derivative Works thereof.

      "Contribution" shall mean any work of authorship, including
      the original version of the Work and any modifications or additions
      to that Work or Derivative Works thereof, that is intentionally
      submitted to Licensor for inclusion in the Work by the copyright owner
      or by an individual or Legal Entity authorized to submit on behalf of
      the copyright owner. For the purposes of this definition, "submitted"
      means any form of electronic, verbal, or written communication sent
      to the Licensor or its representatives, including but not limited to
      communication on electronic mailing lists, source code control systems,
      and issue tracking systems that are managed by, or on behalf of, the
      Licensor for the purpose of discussing and improving the Work, but
      excluding communication that is conspicuously marked or otherwise
      designated in writing by the copyright owner as "Not a Contribution."

      "Contributor" shall mean Licensor and any individual or Legal Entity
      on behalf of whom a Contribution has been received by Licensor and
      subsequently incorporated within the Work.

   2. Grant of Copyright License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      copyright license to reproduce, prepare Derivative Works of,
      publicly display, publicly perform, sublicense, and distribute the
      Work and such Derivative Works in Source or Object form.

   3. Grant of Patent License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      (except as stated in this section) patent license to make, have made,
      use, offer to sell, sell, import, and otherwise transfer the Work,
      where such license applies only to those patent claims licensable
      by such Contributor that are necessarily infringed by their
      Contribution(s) alone or by combination of their Contribution(s)
      with the Work to which such Contribution(s) was submitted. If You
      institute patent litigation against any entity (including a
      cross-claim or counterclaim in a lawsuit) alleging that the Work
      or a Contribution incorporated within the Work constitutes direct
      or contributory patent infringement, then any patent licenses
      granted to You under this License for that Work shall terminate
      as of the date such litigation is filed.

   4. Redistribution. You may reproduce and distribute copies of the
      Work or Derivative Works thereof in any medium, with or without
      modifications, and in Source or Object form, provided that You
      meet the following conditions:

      (a) You must give any other recipients of the Work or
          Derivative Works a copy of this License; and

      (b) You must cause any modified files to carry prominent notices
          stating that You changed the files; and

      (c) You must retain, in the Source form of any Derivative Works
          that You distribute, all copyright, patent, trademark, and
          attribution notices from the Source form of the Work,
          excluding those notices that do not pertain to any part of
          the Derivative Works; and

      (d) If the Work includes a "NOTICE" text file as part of its
          distribution, then any Derivative Works that You distribute must
          include a readable copy of the attribution notices contained
          within such NOTICE file, excluding those notices that do not
          pertain to any part of the Derivative Works, in at least one
          of the following places: within a NOTICE text file distributed
          as part of the Derivative Works; within the Source form or
          documentation, if provided along with the Derivative Works; or,
          within a display generated by the Derivative Works, if and
          wherever such third-party notices normally appear. The contents
          of the NOTICE file are for informational purposes only and
          do not modify the License. You may add Your own attribution
          notices within Derivative Works that You distribute, alongside
          or as an addendum to the NOTICE text from the Work, provided
          that such additional attribution notices cannot be construed
          as modifying the License.

      You may add Your own copyright statement to Your modifications and
      may provide additional or different license terms and conditions
      for use, reproduction, or distribution of Your modifications, or
      for any such Derivative Works as a whole, provided Your use,
      reproduction, and distribution of the Work otherwise complies with
      the conditions stated in this License.

   5. Submission of Contributions. Unless You explicitly state otherwise,
      any Contribution intentionally submitted for inclusion in the Work
      by You to the Licensor shall be under the terms and conditions of
      this License, without any additional terms or conditions.
      Notwithstanding the above, nothing herein shall supersede or modify
      the terms of any separate license agreement you may have executed
      with Licensor regarding such Contributions.

   6. Trademarks. This License does not grant permission to use the trade
      names, trademarks, service marks, or product names of the Licensor,
      except as required for reasonable and customary use in describing the
      origin of the Work and reproducing the content of the NOTICE file.

   7. Disclaimer of Warranty. Unless required by applicable law or
      agreed to in writing, Licensor provides the Work (and each
      Contributor provides its Contributions) on an "AS IS" BASIS,
      WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or
      implied, including, without limitation, any warranties or conditions
      of TITLE, NON-INFRINGEMENT, MERCHANTABILITY, or FITNESS FOR A
      PARTICULAR PURPOSE. You are solely responsible for determining the
      appropriateness of using or redistributing the Work and assume any
      risks associated with Your exercise of permissions under this License.

   8. Limitation of Liability. In no event and under no legal theory,
      whether in tort (including negligence), contract, or otherwise,
      unless required by applicable law (such as deliberate and grossly
      negligent acts) or agreed to in writing, shall any Contributor be
      liable to You for damages, including any direct, indirect, special,
      incidental, or consequential damages of any character arising as a
      result of this License or out of the use or inability to use the
      Work (including but not limited to damages for loss of goodwill,
      work stoppage, computer failure or malfunction, or any and all
      other commercial damages or losses), even if such Contributor
      has been advised of the possibility of such damages.

   9. Accepting Warranty or Additional Liability. While redistributing
      the Work or Derivative Works thereof, You may choose to offer,
      and charge a fee for, acceptance of support, warranty, indemnity,
      or other liability obligations and/or rights consistent with this
      License. However, in accepting such obligations, You may act only
      on Your own behalf and on Your sole responsibility, not on behalf
      of any other Contributor, and only if You agree to indemnify,
      defend, and hold each Contributor harmless for any liability
      incurred by, or claims asserted against, such Contributor by reason
      of your accepting any such warranty or additional liability.

   END OF TERMS AND CONDITIONS


```
