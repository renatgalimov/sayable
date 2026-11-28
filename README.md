# Sayable

I plan to use Sayable for obfuscation. I needed a way to turn hashes into words that people can read and say, so I'm building a reversible encoding for short phrases.

Other projects, such as [word4num](https://pypi.org/project/word4num/) and [go-words](https://github.com/opencoff/go-words), also turn numbers or bytes into words. What I want from Sayable is pronounceable, constructed words with a strong focus on filtering bad words, a provable filter, and a stable mapping across implementations.

I also wanted the phrases to sound like more than just English. I drew on many spoken languages and made-up languages when building the model.

There will be a game that explains how the system works.

The initial formats handle 64-bit values. Both phrase-v8 and phrase-v9 use ten tokens per phrase. For a longer hash phrase, I can take a stream of bytes from SHAKE and encode it in 64-bit chunks; that is composition by the caller, not a variable-length Sayable format.

Sayable is an encoding, not encryption: anyone can reverse a phrase back into its encoded value. Hashing and obfuscation do not make it a way to protect secrets.

## Model compiler

`compiler/compile_phrase.py` builds the [phrase-v8 model](models/phrase-v8.json) from the included corpus and blocklist. It selects prefix-free beginnings and context-dependent middle and ending tokens, checks joins, and walks reachable words against the blocklist. A phrase has ten tokens across three or four words; its 16 layouts encode 64 bits. See [the format](FORMAT.md) and [shared test vectors](tests/vectors/phrase-v8.json). The v8 mapping differs from the unreleased historical phrase-v7 prototype. The [phrase-v9 model](models/phrase-v9.json) adds 256 two-letter beginnings and caps all token spellings at three letters. It has a different mapping and its own [test vectors](tests/vectors/phrase-v9.json).

The model and training data combine sources from the Leipzig Corpora Collection; Tatoeba's CC0 export; FrequencyWords and OpenSubtitles; English Wiktionary via Kaikki and Wiktextract; UniMorph; and Paul Strack's Eldamo. The blocklist combines LDNOOBW, David Sojevic's profanity-list and Andrew Sliwinski's washyourmouthoutwithsoap. I normalized, filtered and combined these inputs. For individual sources, licenses, notices and links to contributor histories, see [model sources and licenses](models/NOTICE.md) and the [input inventory](models/sources/inputs.csv). The combined model and data are CC BY-SA 4.0; the project code is MIT.

If you have questions about the sources or notice missing attribution, please open an issue or a pull request.

The historical corpus and model are not included. The rebuilt blocklist is byte-identical to the historical blocklist. Their audit remains in [PROVENANCE.md](PROVENANCE.md).

Inputs may be UTF-8 text or `.xz` compressed text. The corpus is Unicode NFKD-normalized and lowercased, then combining marks are removed before ASCII word sequences are extracted: `naïve café` becomes `naive cafe`. Letters that remain non-ASCII (such as `ø`) cause an error; transliterate them before compiling. The blocklist contains one `term<TAB>source[,source...]` per line; terms must contain only ASCII letters and are lowercased. Source labels are nonempty and use only ASCII letters, digits, `.`, `_`, or `-`. Terms of five or more letters are checked anywhere within each word. Four-letter terms are checked at the start of a word, or anywhere if tagged `dsojevic-en-2`, `dsojevic-en-3`, `dsojevic-en-4` or `dsojevic-en-racial`. Three-letter terms with those labels are checked at word starts; shorter terms and other three-letter terms are ignored. Matches spanning spaces between words are not checked. Check the included model byte for byte:

```sh
python compiler/compile_phrase.py --corpus models/training-data/phrase-words.txt.xz \
  --blocklist models/training-data/blocklist.txt.xz --model models/phrase-v8.json \
  --report models/phrase-v8-report.json --check
```

The compiler stages both outputs in their destination directories before replacing either one. A staging failure leaves existing outputs unchanged; publication then replaces the model and report separately, not atomically as a pair. If the second replacement fails or the process is interrupted, the files may not match; rerun the compiler and use `--check`. Replacements create new files with restrictive temporary-file permissions and replace output symlinks themselves, rather than their targets. Avoid concurrent changes to input or output paths while compiling.

The compiler fails when it cannot construct or validate the tables; it must run without Python's `-O` flag. Tests cover synthetic inputs, shared vectors and reference round-trips. Run them with `python -m unittest discover -s tests -v`.

## Elm codec

`elm/src/Sayable/PhraseV9.elm` loads the [phrase-v9 binary model](models/phrase-v9.bin) once and keeps the model opaque. Pass its `Bytes` to `loadModel`, then reuse the resulting model. Values enter and leave as an opaque `UInt64`, built from two unsigned 32-bit integers. Keeping the high and low words separate preserves all 64 bits on the JavaScript runtime. The loader validates the table structure, but not the model's identity: verify the SHA-256 in [the binary format](FORMAT.md#phrase-v9-binary-model) before loading a separately fetched asset. The JSON is a compiler and reference input, not a runtime fallback. Distribute the model's [CC BY-SA 4.0 notices](models/NOTICE.md) alongside the binary; the codec is MIT-licensed.

```elm
PhraseV9.fromWords { high = 0xDEAD, low = 0xBEEFCAFE }
    |> Result.toMaybe
    |> Maybe.andThen (PhraseV9.encode model >> Result.toMaybe)
-- Just "bleviolo ugcino batara"

PhraseV9.decode model "bleviolo ugcino batara" |> Result.map PhraseV9.toWords
-- Ok { high = 57005, low = 3203386110 }
PhraseV9.decode model "??? maan maan" -- Err (PhraseV9.InvalidPhrase "invalid word: ???")
```

`decode` returns `InvalidPhrase String` with a reason for rejected input, including length, word count, malformed words, layout, or an out-of-range digit's zero-based word and digit positions, value, and bit width. `fromWords` rejects either word outside `0..4294967295`. An unexpected rendering failure from `encode` returns `RenderError String` with its cause. `loadModel` returns a string describing a binary decoding or model validation failure. The lower-level `Bits.read` now returns named fields for the value and remaining buffer; `Bits.write` accepts a record with the bit width and value. Code using the earlier tuple or positional arguments must be updated.

The lower-level `Sayable.PhraseV9.Model.Tables` is now opaque: direct consumers must use `Model.decoding` to inspect its decoder tables, rather than accessing or constructing the old record.

To regenerate the v9 tables from the bundled corpus, run the compiler command above with `--version phrase-v9` and `phrase-v9` output filenames. Drop `--check` to write the outputs. Run `python compiler/pack_phrase_v9.py` to regenerate the binary, or add `--check` to compare it without writing.

With Elm 0.19.3 and Node.js installed, run the conformance check:

```sh
cd elm
elm make tests/CheckBits.elm --optimize --output=elm-stuff/check-bits.js
node tests/check-bits.cjs elm-stuff/check-bits.js
elm make tests/CheckModel.elm --optimize --output=elm-stuff/check-model.js
node tests/check-model.cjs elm-stuff/check-model.js ../models/phrase-v9.bin
elm make tests/CheckVectors.elm --optimize --output=elm-stuff/check-vectors.js
node tests/check-vectors.cjs elm-stuff/check-vectors.js
elm make tests/CheckIndependentModels.elm --optimize --output=elm-stuff/check-independent.js
node tests/check-independent-models.cjs elm-stuff/check-independent.js
elm make tests/CheckRenderGraph.elm --optimize --output=elm-stuff/check-render-graph.js
node tests/check-render-graph.cjs elm-stuff/check-render-graph.js
elm make tests/CheckRenderPaths.elm --optimize --output=elm-stuff/check-render-paths.js
node tests/check-render-paths.cjs elm-stuff/check-render-paths.js
node tests/check-render-types.cjs "$(command -v elm)"
```

The binary is 81,716 bytes raw and 63,793 bytes gzip (Node.js 22, level 9). On the development machine, 15 optimized Node.js 22 runs measured a 0.013 ms median cached file read and 83.7 ms median worker initialization; the latter includes Elm flag decoding, conversion to `Bytes`, model validation, render graph compilation and port delivery, but not file I/O. The first initialization took 130.2 ms, and preparing the JavaScript byte array took 3.0 ms. Timings and gzip size vary by runtime and machine. Reproduce them from `elm/` with:

```sh
elm make tests/BenchmarkModel.elm --optimize --output=elm-stuff/benchmark-model.js
node tests/benchmark-startup.cjs elm-stuff/benchmark-model.js ../models/phrase-v9.bin
elm make tests/BenchmarkEncode.elm --optimize --output=elm-stuff/benchmark-encode.js
node --expose-gc tests/benchmark-encode.cjs elm-stuff/benchmark-encode.js ../models/phrase-v9.bin
```

## Contributing

Install Git, Python 3.11 or newer, and Node.js 22 with npm. Then run:

```sh
python -m venv .venv
. .venv/bin/activate
python -m pip install -r requirements-dev.txt
npm ci --ignore-scripts --no-audit --no-fund
pre-commit run --all-files --show-diff-on-failure
```

Optionally run `pre-commit install` to enable checks on commits; the commands above do not install Git hooks. CI runs the same checks. Whitespace and final-newline hooks fix files in place; review and stage their changes.

Hook definitions are local; their executables are installed dependencies. Python dependencies are version-pinned, and npm dependencies are locked. Runtimes are not locked and Python downloads are not hash-verified.

## Bad words

My main goal is to keep bad words out. I will filter against the online lists I can find. If a bad word isn't in those lists, I can't promise to catch it.

The filter is not yet fully verified. For 1.0.0, I want to prove mathematically that no output contains a listed term, within a clearly defined matching scope. Until I have that proof, it is a goal, not a guarantee. The proof cannot cover words missing from the lists or every possible interpretation of a phrase.

## Stability

I plan to release the current format as 0.9. Its phrases can still change as I experiment and improve the filter; don't rely on the mapping staying the same before 1.0.0.

Starting with 1.0.0, I guarantee that the same 64-bit value will produce the same phrase throughout that major version. If I need to change the mapping, I will use a new major version, such as 2.0.0, with its own import path. Existing versioned mappings will remain available.

I plan compatible Rust, Python and JavaScript implementations. The repository includes the phrase-v9 Elm codec. See [the plan](PLAN.md). Project code is licensed under the [MIT License](LICENSE); model data have [separate terms and credits](models/NOTICE.md).
