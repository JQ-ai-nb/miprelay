# Exact notices for downstream builds

MipRelay lists the codec modules in `moon.mod`. Their sources and upstream test
vectors are downloaded separately by MoonBit. Compiled browser and native builds
can include code from those modules. When redistributing such builds, keep the
project's [Apache-2.0 license](../LICENSE) and the applicable upstream notices
with the distribution.

The two files in [gaato-zstd-0.6.1](gaato-zstd-0.6.1/) are unmodified copies
from the published `gaato/zstd@0.6.1` package. `NOTICE.txt` is its root `NOTICE`.
`Zstandard-BSD.txt` is its `testdata/upstream/LICENSE`, which also applies to the
encoder code identified in that notice. No upstream test frames are included
in MipRelay's own fixture set.
