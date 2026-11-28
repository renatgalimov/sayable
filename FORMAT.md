# Phrase formats

## Phrase-v8

This format describes the model in `models/phrase-v8.json`. Its ordered arrays are part of the mapping. It differs from the unreleased historical phrase-v7 prototype; phrases from the two models are not interchangeable.

The input is an unsigned 64-bit integer. Words are ASCII lowercase, joined by exactly one ASCII space. Each phrase uses exactly ten tokens, distributed among three or four words. Each word has 2–4 tokens: one beginning, 0–2 middles and one ending.

Choose the layout using the four least-significant bits as the index into the lexicographically sorted tuples of 2–4, of length at most four, whose sum is ten. There are exactly 16. Then, consuming bits from least significant to most significant, encode each word left-to-right:

1. Consume 7 bits to select an index of the 128-entry `begin` array; that array value is a token ID.
2. For each middle, look up the row for the previous token and consume 6 bits to select one of the 64 IDs in that row of `middle`.
3. Look up the previous token's row and consume 5 bits to select one of the 32 IDs in that row of `end32`.
4. Concatenate token texts after stripping the leading `^` from beginning tokens or trailing `$` from ending tokens.

For each selected beginning the corresponding context row has the same index as its position in `begin`. For each middle token ID 512–1023, its row is `128 + token_id - 512`. `contexts` gives the corresponding token IDs explicitly. `tokens` has 1,024 entries: indices 0–255 are marked beginnings, 256–511 marked endings, and 512–1023 middles. Ordered row values are token IDs, not strings. `banned` and `relaxed` are compiler diagnostics, not encoding inputs; preserve the exact model JSON and its digest for the specified candidate.

A canonical decoder must accept only exact lowercase single-space-separated words, find the uniquely matching token at each position, reject leftover text and invalid layouts, ensure no intermediate shift extends beyond bit 63, and recover the layout index in the low 4 bits. Decoding is reversible encoding, not encryption. Values in language-independent vectors use 16 hexadecimal digits to avoid JavaScript number precision loss.

The shared fixture has a `vectors` array of `value_hex` and `phrase` pairs, and an `invalid` array of named `case` and `phrase` pairs that a decoder must reject. Valid cases include zero, the maximum 64-bit value, every layout and varied token choices. They are not a full proof of all encodings. Filtering is only for the supplied list and its documented matching rules; it does not cover unlisted words, other interpretations, or matches across spaces.

## Phrase-v9

The [phrase-v9 model](models/phrase-v9.json) uses the same 16 layouts, ten tokens, and least-significant-bit order as v8, but the mappings are not interchangeable. All 256 beginning spellings and all present middle spellings have exactly two letters; the 256 ending spellings have two or three. Unreachable middle-role slots have no spelling. Each word still has 2–4 tokens, and each phrase has at most 27 characters including spaces.

The four low bits still select the layout. Consume 8 bits per beginning and 5 bits per ending. Middle slots count left to right across the whole phrase, not separately in each word:

| Words | Middle slot widths | Middle choices per slot | Total bits |
| --- | --- | --- | --- |
| 3 | 6, 5, 5, 5 | 64, 32, 32, 32 | 64 |
| 4 | 4, 4 | 16, 16 | 64 |

A middle slot always uses the corresponding prefix of the ordered 64-entry context row. The 768 context rows follow the 256 beginning choices, then middle token IDs 512–1023 in order. An ending always uses all 32 choices in its context row.

Decode with the same canonical text rules as v8. Parse token indexes first, infer the layout from the word lengths, then reject any middle index outside its slot's allowed row prefix before reconstructing the value. The [v9 vectors](tests/vectors/phrase-v9.json) identify the exact v9 model digest.

### Phrase-v9 binary model

The runtime asset is 81,716 bytes. Offsets below are zero-based, with exclusive ends. The canonical JSON SHA-256 is `1e4df6fb95511f1072e269354df7d44b41291a4ca975e0ae25d39d2c04f16d1a`; the binary SHA-256 is `a9c9a832ece608ab69d9a35e5f9e6196871fe4d0fe759f89ebe3679f53909d81`.

| Bytes | Content |
| --- | --- |
| 0–10 | `0x09` followed by ASCII `phrase-v9` |
| 10–95 | Presence bitset for 676 two-letter spellings |
| 95–308 | One-byte count, then 106 big-endian 16-bit three-letter codes |
| 308–1,332 | Low bytes of 1,024 spelling references |
| 1,332–1,588 | Packed two-bit high parts of spelling references |
| 1,588–1,844 | 256 beginning deltas |
| 1,844–50,996 | Low bytes of 49,152 middle offsets |
| 50,996–57,140 | Packed one-bit high parts of middle offsets |
| 57,140–81,716 | 24,576 ending offsets |

A two-letter spelling has code `26 × first + second`, using zero-based alphabet indexes. Its presence bit is numbered from the least-significant bit of the first byte. Bit 7 of the last byte marks the sparse model revision; bits 4–6 are zero padding. Pool IDs enumerate the present two-letter codes in ascending order, followed by the sorted three-letter base-26 codes. The pinned model has 459 pairs and 106 triples. A three-letter code is `676 × first + 26 × second + third` and must be below 17,576.

The 1,024 spelling references correspond to beginning, ending, then middle token IDs. Each reference combines its low byte with a two-bit high part shifted left eight bits; four high parts occupy each byte, least-significant first. Reference `1023` means the role-specific token is absent. The JSON reference represents absent tokens as `null`. Beginning ID at index `i` is `(i + delta[i]) % 256`. Rows 0–255 follow this beginning order; rows 256–767 follow middle token IDs 512–1023. For each row, the 64 middle offsets are stored row-major with a low byte and one high bit, packed eight per byte least-significant first; add 512 for the token ID. The 32 row-major ending offsets are bytes; add 256 for the token ID. Shared spellings do not share context rows, and row order is part of the mapping.

A generated model must store text for exactly the role-specific token IDs reachable through its actual layouts and allowed row prefixes; unselected slots are absent, and every spelling in the pool must occur in at least one reachable role. This rule does not change the frozen v8 model. The sparse marker distinguishes this revision from earlier v9 binaries; loaders for one revision cannot read the other.

Check the binary digest before loading an asset obtained separately: structural validation alone cannot detect a reordered but otherwise valid row.
