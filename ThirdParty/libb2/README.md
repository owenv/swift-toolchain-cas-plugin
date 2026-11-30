# libb2

Subset of [libb2](https://github.com/BLAKE2/libb2), the reference C
implementation of BLAKE2, imported at commit `0d7015f6a640a63bc6c68562328e112445ea9d5c`
("consistency, bump version", i.e. `v0.98~1`).

Only the files needed to build BLAKE2b are vendored:

| File | Purpose |
| --- | --- |
| `src/blake2.h` | public API, re-exported as `blake2/blake2.h` by the `CLibb2` target |
| `src/blake2-impl.h` | shared helpers |
| `src/blake2-config.h` | SIMD feature detection |
| `src/blake2b.c` | SSE2/SSE4.1 implementation, used on x86-64 |
| `src/blake2b-ref.c` | portable implementation, used elsewhere |
| `src/blake2b-round.h`, `src/blake2b-load-sse2.h`, `src/blake2b-load-sse41.h` | x86-64 round functions |

The BLAKE2s, BLAKE2bp and BLAKE2sp variants, the test vectors, and the
autotools build system are not vendored.

The sources are unmodified. `SUFFIX`, which `blake2-impl.h` expects from a
`config.h` supplied by the autotools build, is instead defined in
`Sources/CLibb2/config.h`.

See `LICENSE` (CC0 1.0 Universal).
