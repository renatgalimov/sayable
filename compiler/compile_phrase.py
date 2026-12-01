#!/usr/bin/env python3
"""Compile Sayable token tables from a corpus and blocklist.

The prototype chooses prefix-free beginnings and context-dependent middle/end
rows, then checks joins and walks reachable words against the blocklist.
"""
import argparse
import itertools
import json
import lzma
import math
import os
import re
import sys
import tempfile
import unicodedata
from collections import Counter, defaultdict, deque
from pathlib import Path

MIN_TOKEN = 2
MAX_TOKEN = 6
NUM_BEGIN, NUM_END, NUM_MIDDLE = 256, 256, 512
BEGIN_SIZE, MIDDLE_SIZE, END_SIZE = 128, 64, 32
TOTAL_TOKENS, MAX_WORDS, MIN_WORD, MAX_WORD = 10, 4, 2, 4
VERSION = "phrase-v8"
SHORT_VERSION = "phrase-v9"


def read_text(path):
    return lzma.decompress(path.read_bytes()).decode() if path.suffix == ".xz" else path.read_text(encoding="utf-8")


def corpus_words(path):
    text = unicodedata.normalize("NFKD", read_text(path)).lower()
    text = "".join(char for char in text if not unicodedata.category(char).startswith("M"))
    if any(not char.isascii() and char.isalpha() for char in text):
        raise ValueError("corpus contains letters that cannot be ASCII-folded")
    return re.findall(r"[a-z]+", text)


STRONG = {"dsojevic-en-2", "dsojevic-en-3", "dsojevic-en-4", "dsojevic-en-racial"}


def blocklist(path):
    """Return terms checked at a word's start or anywhere within a word."""
    start, anywhere = set(), set()
    for number, line in enumerate(read_text(path).splitlines(), 1):
        if line.count("\t") != 1:
            raise ValueError(f"blocklist line {number}: expected term<TAB>sources")
        term, sources = line.split("\t")
        if not re.fullmatch(r"[A-Za-z]+", term):
            raise ValueError(f"blocklist line {number}: expected ASCII letters")
        term = term.lower()
        labels = sources.split(",")
        if any(not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*", label) for label in labels):
            raise ValueError(f"blocklist line {number}: invalid source label")
        strong = bool(STRONG & set(labels))
        if len(term) >= 5 or (len(term) == 4 and strong):
            anywhere.add(term)
        elif len(term) == 4 or (len(term) == 3 and strong):
            start.add(term)
    return sorted(start), sorted(anywhere)


def offensive_token(text, starts_word, start_terms, anywhere_terms):
    """A token that is offensive on its own: it contains a term, or starts a word with one."""
    return any(t in text for t in anywhere_terms) or (starts_word and text.startswith(tuple(start_terms)))


def build_vocabulary(words, start_terms=(), anywhere_terms=(), *, version=VERSION):
    """Top n-grams by position: ids 0-255 beginnings, 256-511 endings, 512-1023 middles.

    Beginnings are prefix-free (the most common starts first, skipping any that starts another one already taken).
    Tokens that are offensive on their own are left out.
    """
    begin, end, middle = Counter(), Counter(), Counter()
    begin_maximum, middle_maximum, end_maximum = (2, 2, 3) if version == SHORT_VERSION else (MAX_TOKEN,) * 3
    for word in words:
        for length in range(MIN_TOKEN, min(begin_maximum, len(word)) + 1):
            begin[word[:length]] += 1
        for length in range(MIN_TOKEN, min(end_maximum, len(word)) + 1):
            end[word[-length:]] += 1
        for start in range(1, len(word) - 1):
            for length in range(MIN_TOKEN, middle_maximum + 1):
                if start + length < len(word):
                    middle[word[start:start + length]] += 1
    tokens = []
    for counts, size, kind in ((begin, NUM_BEGIN, "^"), (end, NUM_END, "$"), (middle, NUM_MIDDLE, "")):
        top = []
        for text, _ in sorted(counts.items(), key=lambda item: (-item[1], item[0])):
            if offensive_token(text, kind == "^", start_terms, anywhere_terms):
                continue
            if kind == "^" and any(conflicts(text, other) for other in top):
                continue
            top.append(text)
            if len(top) == size:
                break
        assert len(top) == size, (kind, len(top))
        tokens += [("^" + text) if kind == "^" else (text + "$") if kind == "$" else text for text in top]
    return tokens


def text_of(token):
    return None if token is None else token.removeprefix("^").removesuffix("$")


def segment(word, begin_ids, middle_ids, end_ids, frequency):
    """Best split into beginning, middles, ending (all 2+ letters): fewest tokens, then most frequent pieces."""
    n = len(word)
    best = {}  # position -> (tokens, -score, ids) for the best split of word[position:] into middles + ending

    def tail(position):
        if position in best:
            return best[position]
        result = None
        for length in range(MIN_TOKEN, min(MAX_TOKEN, n - position) + 1):
            piece = word[position:position + length]
            if position + length == n:
                if piece in end_ids:
                    option = (1, -math.log(frequency[end_ids[piece]]), (end_ids[piece],))
                    result = option if result is None or option < result else result
            elif piece in middle_ids:
                rest = tail(position + length)
                if rest is not None:
                    token = middle_ids[piece]
                    option = (rest[0] + 1, rest[1] - math.log(frequency[token]), (token,) + rest[2])
                    result = option if result is None or option < result else result
        best[position] = result
        return result

    result = None
    for length in range(MIN_TOKEN, min(MAX_TOKEN, n - MIN_TOKEN) + 1):
        piece = word[:length]
        if piece in begin_ids:
            rest = tail(length)
            if rest is not None:
                token = begin_ids[piece]
                option = (rest[0] + 1, rest[1] - math.log(frequency[token]), (token,) + rest[2])
                result = option if result is None or option < result else result
    return None if result is None else list(result[2])


def splitter(tokens):
    begin_ids = {text_of(t): i for i, t in enumerate(tokens[:NUM_BEGIN])}
    end_ids = {text_of(t): NUM_BEGIN + i for i, t in enumerate(tokens[NUM_BEGIN:NUM_BEGIN + NUM_END])}
    middle_ids = {t: NUM_BEGIN + NUM_END + i for i, t in enumerate(tokens[NUM_BEGIN + NUM_END:])}
    # Tie-break between equally short splits: prefer pieces ranked higher in their vocabulary block
    # (blocks are sorted by corpus count), using rank as a stand-in for frequency.
    frequency = {i: 1024 - i % 512 for i in range(1024)}
    return lambda word: segment(word, begin_ids, middle_ids, end_ids, frequency) if len(word) >= 2 * MIN_TOKEN else None


def count_transitions(words, tokens):
    split = splitter(tokens)
    begin, middle, ending = Counter(), defaultdict(Counter), defaultdict(Counter)
    segmented = skipped = 0
    for word in words:
        ids = split(word)
        if ids is None:
            skipped += 1
            continue
        segmented += 1
        begin[ids[0]] += 1
        for previous, following in zip(ids, ids[1:]):
            (ending if NUM_BEGIN <= following < NUM_BEGIN + NUM_END else middle)[previous][following] += 1
    return {"begin": begin, "middle": middle, "end": ending, "segmented": segmented, "skipped": skipped}


def contexts(begin):
    """The token each row follows: the chosen beginnings in table order, then every middle."""
    return begin + list(range(NUM_BEGIN + NUM_END, 1024))


def context(model, token):
    """The row that follows a token (a chosen beginning or a middle)."""
    return model["begin"].index(token) if token < NUM_BEGIN else len(model["begin"]) + token - NUM_BEGIN - NUM_END


def conflicts(a, b):
    return a.startswith(b) or b.startswith(a)


VOWELS = set("aeiouy")
MIN_TRIGRAM_WORDS = 5  # a 3-letter sequence is plausible if at least this many corpus words contain it


def trigram_counts(words):
    """How many distinct corpus words contain each 3-letter sequence."""
    return Counter(trigram for word in set(words) for trigram in {word[i:i + 3] for i in range(len(word) - 2)})


def letter_trigrams(words, minimum=None, counts=None):
    """3-letter sequences found in at least `minimum` distinct corpus words (one odd word like "bitblt" isn't enough)."""
    minimum = MIN_TRIGRAM_WORDS if minimum is None else minimum
    counts = trigram_counts(words) if counts is None else counts
    return {trigram for trigram, count in counts.items() if count >= minimum}


def triple_free(previous_text, token_text):
    """No letter three times in a row, and no three vowels in a row, across the join (or inside the token)."""
    return not re.search(r"(.)\1\1|[aeiou]{3}", previous_text[-2:] + token_text)


def joins_well(previous_text, token_text, trigrams):
    """Every 3-letter sequence across the join must be in `trigrams` (rules out bl+ness: "bln").

    `trigrams` holds the sequences found in at least MIN_TRIGRAM_WORDS corpus words (letter_trigrams), so a join
    seen in only one word fails: one odd word like "bitblt" isn't enough.

    Tokens are 2+ letters, so the last 2 letters before the join and the first 2 after it cover every
    sequence that crosses it. A token seen after this context in the corpus can still fail, if too few words
    have its join.
    """
    joined = previous_text[-2:] + token_text[:2]
    return all(joined[i:i + 3] in trigrams for i in range(len(joined) - 2))


def has_vowel(text):
    return bool(VOWELS & set(text))


def choose_row(previous_text, local_middle, local_end, global_middle, global_end, middle_pool, end_pool, trigrams,
               text, needs_vowel=False):
    """MIDDLE_SIZE middles + END_SIZE endings, prefix-free together, each joining plausibly to the previous token.

    Attested tokens first (by local count, either kind); then filler endings, then filler middles.
    Endings go first among fillers because their pool is half the size. A few tight contexts
    ("qu", "sw": a vowel must follow) have so many attested 2-letter middles that 32 endings can't
    fit; there, the rarest attested middles are treated as fillers, one count level at a time,
    until both rows fill.
    """
    def allowed(token):
        return (joins_well(previous_text, text[token], trigrams) and triple_free(previous_text, text[token])
                and (has_vowel(text[token]) or not needs_vowel))

    middles = [(local_middle.get(t, 0), global_middle[t], "m", t) for t in middle_pool if allowed(t)]
    endings = [(local_end.get(t, 0), global_end[t], "e", t) for t in end_pool if allowed(t)]
    for demoted_below in [0] + sorted({local for local, *_ in middles if local}):
        def order(item):
            local, global_count, kind, token = item
            filler = local == 0 or (kind == "m" and local <= demoted_below)
            return (filler, filler and kind == "m", -local, -global_count, kind, token)

        rows = {"m": [], "e": []}
        limits = {"m": MIDDLE_SIZE, "e": END_SIZE}
        chosen_texts = []
        for _, _, kind, token in sorted(middles + endings, key=order):
            if len(rows[kind]) == limits[kind]:
                continue
            piece = text[token]
            if any(conflicts(piece, other) for other in chosen_texts):
                continue
            rows[kind].append(token)
            chosen_texts.append(piece)
            if len(rows["m"]) == MIDDLE_SIZE and len(rows["e"]) == END_SIZE:
                return rows["m"], rows["e"]
    raise ValueError(f"row too small after {previous_text!r}")


class Terms:
    """An Aho-Corasick automaton over the banned terms; a word is read as "^" + its letters."""

    def __init__(self, start_terms, anywhere_terms):
        patterns = ["^" + t for t in start_terms] + list(anywhere_terms)
        self.patterns = set(patterns)
        self.goto, self.fail, self.out, self.label = [{}], [0], [False], [""]  # label: the letters a state stands for
        for pattern in patterns:
            node = 0
            for ch in pattern:
                if ch not in self.goto[node]:
                    self.goto.append({})
                    self.fail.append(0)
                    self.out.append(False)
                    self.label.append(self.label[node] + ch)
                    self.goto[node][ch] = len(self.goto) - 1
                node = self.goto[node][ch]
            self.out[node] = True
        queue = deque(self.goto[0].values())
        while queue:
            node = queue.popleft()
            for ch, child in self.goto[node].items():
                queue.append(child)
                fallback = self.fail[node]
                while fallback and ch not in self.goto[fallback]:
                    fallback = self.fail[fallback]
                self.fail[child] = self.goto[fallback].get(ch, 0) if self.goto[fallback].get(ch, 0) != child else 0
                self.out[child] = self.out[child] or self.out[self.fail[child]]
        self.memo = {}

    def step(self, node, ch):
        key = (node, ch)
        if key not in self.memo:
            state = node
            while state and ch not in self.goto[state]:
                state = self.fail[state]
            self.memo[key] = self.goto[state].get(ch, 0)
        return self.memo[key]

    def parts_before(self, node, previous_text, text):
        """For each term that completes while reading text in state node (reached after previous_text): the part
        of the term before previous_text ("bi" for bi+ch+ann spelling "bicha"); "" if it starts inside it."""
        path, parts = self.label[node], set()
        for end in range(1, len(text) + 1):
            letters = path + text[:end]
            for length in range(end + 1, len(letters) + 1):
                if letters[-length:] in self.patterns:
                    parts.add(letters[-length:][:max(0, length - end - len(previous_text))])
        return parts

    def feed(self, node, text):
        """The state after reading text, and whether a term completed on the way."""
        hit = False
        for ch in text:
            node = self.step(node, ch)
            hit = hit or self.out[node]
        return node, hit


def violations(model, terms, causes=None):
    """Every (context, token) pair where some word the tables can produce completes a banned term.

    causes, if given, collects for each pair (part of the term before the context, token before the context):
    the part is Terms.parts_before; the token is one that led to the context on a path spelling that part (None
    if the term starts inside the context, or the context is a beginning).

    Walks all words: a beginning, up to MAX_WORD - 2 middles, an ending, carrying the automaton's state, so it
    sees terms that span any number of tokens.
    """
    text = [text_of(t) for t in model["tokens"]]
    start, _ = terms.feed(0, "^")
    found = set()
    stack, seen = [], set()
    parents, hits = defaultdict(set), []  # item -> tokens that led to it; (item, token) where a term completes
    for token in model["begin"]:
        state, hit = terms.feed(start, text[token])
        assert not hit, f"beginning {text[token]!r} is offensive"
        stack.append((token, state, 0))
    while stack:
        item = stack.pop()
        if item in seen:
            continue
        seen.add(item)
        token, state, middles = item
        row = context(model, token)
        for ending in model["end32"][row]:
            if text[ending] is None:
                continue
            if terms.feed(state, text[ending])[1]:
                found.add((token, ending))
                hits.append((item, ending))
        if middles < MAX_WORD - 2:
            for middle in model["middle"][row]:
                if text[middle] is None:
                    continue
                following, hit = terms.feed(state, text[middle])
                if hit:
                    found.add((token, middle))
                    hits.append((item, middle))
                else:
                    parents[(middle, following, middles + 1)].add(token)
                    stack.append((middle, following, middles + 1))
    if causes is not None:
        for item, following in hits:
            token, state, _ = item
            for part in terms.parts_before(state, text[token], text[following]):
                for parent in (parents.get(item) or {None}) if part else {None}:
                    causes[(token, following)].add((part, parent))
    return found


def stale_bans(model, terms, banned):
    """Bans in reachable rows that no longer matter: on no path to their context would the banned token complete
    a term, either itself or (a middle) with a token of its own row. Bans of rows no phrase reaches are kept."""
    text = [text_of(t) for t in model["tokens"]]
    needed, reached = set(), set()
    start = terms.feed(0, "^")[0]
    stack, seen = [(b, terms.feed(start, text[b])[0], 0) for b in model["begin"]], set()
    while stack:
        item = stack.pop()
        if item in seen:
            continue
        seen.add(item)
        token, state, middles = item
        reached.add(token)
        for banned_token in banned[token]:
            if (token, banned_token) in needed:
                continue
            after, hit = terms.feed(state, text[banned_token])
            if not hit and banned_token >= NUM_BEGIN + NUM_END and middles < MAX_WORD - 2:
                row = context(model, banned_token)
                hit = any(terms.feed(after, text[t])[1] for t in model["middle"][row] + model["end32"][row])
            if hit:
                needed.add((token, banned_token))
        if middles < MAX_WORD - 2:
            for middle in model["middle"][context(model, token)]:
                following, hit = terms.feed(state, text[middle])
                if not hit:
                    stack.append((middle, following, middles + 1))
    return {(ctx, t) for ctx in reached for t in banned[ctx] if (ctx, t) not in needed}


def compile_model(corpus_path, blocklist_path, max_rounds=100, *, version=VERSION):
    words = corpus_words(corpus_path)
    start_terms, anywhere_terms = blocklist(blocklist_path)
    tokens = build_vocabulary(words, start_terms, anywhere_terms, version=version)
    text = [text_of(t) for t in tokens]
    assert all(len(t) >= MIN_TOKEN for t in text)
    counts = count_transitions(words, tokens)
    seen = trigram_counts(words)
    trigrams = {minimum: letter_trigrams(words, minimum, seen) for minimum in range(1, MIN_TRIGRAM_WORDS + 1)}
    terms = Terms(start_terms, anywhere_terms)
    global_middle = Counter()
    global_end = Counter()
    for row in counts["middle"].values():
        global_middle.update(row)
    for row in counts["end"].values():
        global_end.update(row)
    begin_size = NUM_BEGIN if version == SHORT_VERSION else BEGIN_SIZE
    begin = sorted(range(NUM_BEGIN), key=lambda i: (-counts["begin"].get(i, 0), text[i]))[:begin_size]
    rows = contexts(begin)

    def direct_ban(ctx, token):
        """The previous token and this one already spell a term (the walk finds longer spans)."""
        return terms.feed(terms.feed(0, "^")[0] if ctx < NUM_BEGIN else 0, text[ctx] + text[token])[1]

    banned = {ctx: {t for t in range(NUM_BEGIN, 1024) if direct_ban(ctx, t)} for ctx in rows}

    families = defaultdict(set)  # context -> parts of terms before it that already got a token banned after it
    lifted = None  # the stale bans lifted once the walk first finds nothing
    unreachable = set()  # middles whose own row needs a lower join minimum: never offered
    rounds = []
    for _ in range(max_rounds):
        middle, end32, relaxed = [], [], {}
        for ctx in rows:
            local_middle = counts["middle"].get(ctx, Counter())
            local_end = counts["end"].get(ctx, Counter())
            # Every word needs a vowel: words have 2+ tokens, so a beginning without one must be followed by one.
            needs_vowel = ctx < NUM_BEGIN and not has_vowel(text[ctx])
            middle_pool = [t for t in range(512, 1024) if t not in banned[ctx] and t not in unreachable]
            end_pool = [t for t in range(256, 512) if t not in banned[ctx]]
            for minimum in range(MIN_TRIGRAM_WORDS, 0, -1):
                try:
                    m, e = choose_row(text[ctx], local_middle, local_end, global_middle, global_end,
                                      middle_pool, end_pool, trigrams[minimum], text, needs_vowel)
                    break
                except ValueError:
                    if minimum == 1:
                        raise
            if minimum < MIN_TRIGRAM_WORDS:
                relaxed[str(ctx)] = minimum
            middle.append(m)
            end32.append(e)
        model = {"version": version, "tokens": tokens, "contexts": rows, "begin": begin,
                 "middle": middle, "end32": end32, "relaxed": relaxed}
        causes = defaultdict(set)
        found = violations(model, terms, causes)
        rounds.append(len(found))
        newly = {int(ctx) for ctx in relaxed if int(ctx) >= NUM_BEGIN + NUM_END} - unreachable
        if not found and not newly:
            if lifted is not None:
                break
            lifted = stale_bans(model, terms, banned)
            if not lifted:
                break
            for ctx, token in lifted:
                banned[ctx].discard(token)
            continue
        unreachable |= newly
        for ctx, token in sorted(found):
            roots, parts = set(), set()
            for part, parent in sorted(causes[(ctx, token)], key=lambda cause: (cause[0], cause[1] is None, cause[1] or 0)):
                if parent is not None and part in families[ctx] and ctx not in banned[parent]:
                    roots.add(parent)
                parts.add(part)
            families[ctx] |= parts
            for parent in roots:
                banned[parent].add(ctx)
            if not roots:
                banned[ctx].add(token)
    else:
        raise ValueError(f"offensive words still reachable after {max_rounds} rounds: {rounds}")
    assert not set(begin) & {int(ctx) for ctx in relaxed}, "a chosen beginning needs a lower join minimum"
    model["banned"] = {str(ctx): sorted(b) for ctx, b in banned.items() if b}
    validate(model, words, start_terms, anywhere_terms, _rich=True)
    statistics = report(model, counts)
    statistics["statistics"].update({
        "blocklist_terms_checked": len(start_terms) + len(anywhere_terms),
        "banned_pairs": sum(len(b) for b in banned.values()),
        "ban_rounds": rounds,
        "stale_bans_lifted": len(lifted or ()),
        "relaxed_contexts": len(relaxed),
        "unreachable_middles": len(unreachable),
    })
    if version == SHORT_VERSION:
        reachable = reachable_token_ids(model)
        model["tokens"] = [token if i in reachable else None for i, token in enumerate(model["tokens"])]
    return model, statistics


def validate(model, words, start_terms, anywhere_terms, *, _rich=False):
    if not __debug__:
        raise RuntimeError("validate() is all asserts: run it without -O")
    text = [text_of(t) for t in model["tokens"]]
    present = [token for token in text if token is not None]
    seen = trigram_counts(words)
    trigrams = {minimum: letter_trigrams(None, minimum, seen) for minimum in range(1, MIN_TRIGRAM_WORDS + 1)}
    assert not any(re.search(r"(.)\1\1", piece) for piece in present), "a token has a letter three times in a row"
    assert all(len(t) >= MIN_TOKEN and t.isascii() and t.isalpha() and t.islower() for t in present)
    if model.get("version") == SHORT_VERSION:
        assert all(len(token) <= 3 for token in present), "phrase-v9 tokens must contain 2–3 letters"
        assert all(len(token) == 2 for token in text[:NUM_BEGIN] + text[NUM_BEGIN + NUM_END:] if token is not None), (
            "phrase-v9 beginning and middle tokens must contain exactly two letters"
        )
        if not _rich:
            reachable = reachable_token_ids(model)
            assert {i for i, token in enumerate(text) if token is not None} == reachable, "v9 token slots must exactly match reachability"
    else:
        assert len(present) == len(text), "only phrase-v9 tokens may be absent"
    begin_size = NUM_BEGIN if model.get("version") == SHORT_VERSION else BEGIN_SIZE
    begin = [text[i] for i in model["begin"]]
    assert len(begin) == begin_size and all(i < 256 for i in model["begin"])
    assert all(not conflicts(a, b) for a, b in itertools.combinations(begin, 2)), "beginnings must be prefix-free"
    assert all(triple_free("", b) for b in begin), "a beginning has three in a row"
    assert model["contexts"] == contexts(model["begin"]), "rows must follow the beginnings, then the middles"
    assert len(model["middle"]) == len(model["end32"]) == len(model["contexts"])
    for index, ctx in enumerate(model["contexts"]):
        m, e = model["middle"][index], model["end32"][index]
        assert len(m) == MIDDLE_SIZE and all(512 <= i < 1024 for i in m)
        assert len(e) == END_SIZE and all(256 <= i < 512 for i in e)
        union = [text[i] for i in m + e if text[i] is not None]
        assert all(not conflicts(a, b) for a, b in itertools.combinations(union, 2)), f"context {index} not prefix-free"
        assert not {str(t) for t in m} & model["relaxed"].keys(), f"context {index} offers a relaxed middle"
        previous = text[ctx]
        if previous is None:
            continue
        minimum = model["relaxed"].get(str(ctx), MIN_TRIGRAM_WORDS)
        assert all(joins_well(previous, piece, trigrams[minimum]) for piece in union), f"context {index} has an implausible join"
        assert all(triple_free(previous, piece) for piece in union), f"context {index}: three in a row"
        if ctx < NUM_BEGIN and not has_vowel(previous):
            assert all(has_vowel(piece) for piece in union), f"beginning {previous!r} allows a word with no vowel"
    assert not {str(t) for t in model["begin"]} & model["relaxed"].keys(), "a chosen beginning has a relaxed row"
    found = violations(model, Terms(start_terms, anywhere_terms))
    assert not found, f"{len(found)} places still spell an offensive word, e.g. {sorted(found)[:3]}"
    for ctx, tokens in model.get("banned", {}).items():
        row = context(model, int(ctx))
        assert not set(tokens) & set(model["middle"][row] + model["end32"][row]), f"context {ctx} uses a banned token"


def report(model, counts):
    """How much of each row was seen after its context in the corpus (higher reads more naturally)."""
    stats = {"corpus_words": counts["segmented"] + counts["skipped"], "segmented_words": counts["segmented"],
             "skipped_words": counts["skipped"]}
    for label, kind in (("middle", "middle"), ("end32", "end")):
        attested = total = 0
        for index, ctx in enumerate(model["contexts"]):
            local = counts[kind].get(ctx, {})
            row = model[label][index]
            attested += sum(1 for t in row if t in local)
            total += len(row)
        stats[f"{label}_attested_fraction"] = attested / total
    stats["begin_attested"] = sum(1 for i in model["begin"] if counts["begin"].get(i))
    return {"statistics": stats}


def layouts():
    result = []
    for words in range(1, MAX_WORDS + 1):
        for lengths in itertools.product(range(MIN_WORD, MAX_WORD + 1), repeat=words):
            if sum(lengths) == TOTAL_TOKENS:
                result.append(lengths)
    result.sort()
    assert len(result) & (len(result) - 1) == 0, f"{len(result)} layouts: not a power of two"
    return result


def layout_bits():
    return len(layouts()).bit_length() - 1


def middle_widths(version, layout):
    if version == SHORT_VERSION:
        return (6, 5, 5, 5) if len(layout) == 3 else (4, 4)
    return (6,) * sum(word_length - 2 for word_length in layout)


def reachable_token_ids(model):
    """Walk actual layout positions and their phrase-global middle widths."""
    reached = set(model["begin"])
    for layout in layouts():
        widths = iter(middle_widths(model.get("version"), layout))
        for length in layout:
            current = set(model["begin"])
            for _ in range(length - 2):
                limit = 1 << next(widths)
                current = {token for previous in current
                           for token in model["middle"][context(model, previous)][:limit]}
                reached.update(current)
            reached.update(token for previous in current for token in model["end32"][context(model, previous)])
    return reached


def encode(model, value):
    """The layout's index in the low bits, then each word's tokens left to right, each above the one before."""
    text = [text_of(t) for t in model["tokens"]]
    table = layouts()
    lengths = table[value & (len(table) - 1)]
    value >>= layout_bits()
    words = []
    begin_size = len(model["begin"])
    widths = iter(middle_widths(model.get("version"), lengths))
    for length in lengths:
        token = model["begin"][value % begin_size]
        value //= begin_size
        word = text[token]
        for _ in range(length - 2):
            choices = 1 << next(widths)
            token = model["middle"][context(model, token)][value % choices]
            value //= choices
            word += text[token]
        token = model["end32"][context(model, token)][value % END_SIZE]
        value //= END_SIZE
        words.append(word + text[token])
    assert value == 0
    return " ".join(words)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--corpus", type=Path, required=True)
    parser.add_argument("--blocklist", type=Path, required=True)
    parser.add_argument("--model", type=Path, required=True)
    parser.add_argument("--report", type=Path, required=True)
    parser.add_argument("--version", choices=(VERSION, SHORT_VERSION), default=VERSION)
    parser.add_argument("--check", action="store_true", help="fail if generated files would change")
    args = parser.parse_args(argv)
    paths = [args.corpus, args.blocklist, args.model, args.report]
    if (len({path.resolve() for path in paths}) != len(paths)
            or any(a.samefile(b) for a, b in itertools.combinations(paths, 2)
                   if a.exists() and b.exists())):
        parser.error("input and output paths must all be distinct")
    model, rep = compile_model(args.corpus, args.blocklist, version=args.version)
    outputs = {
        args.model: json.dumps(model, sort_keys=True, separators=(",", ":")) + "\n",
        args.report: json.dumps(rep, sort_keys=True, indent=1) + "\n",
    }
    if args.check:
        for path, content in outputs.items():
            if not path.is_file() or path.read_bytes() != content.encode("utf-8"):
                raise SystemExit(f"generated file differs or is missing: {path}")
    else:
        staged = []
        published = 0
        try:
            for path, content in outputs.items():
                fd, name = tempfile.mkstemp(prefix=f".{path.name}.", dir=path.parent)
                staged.append((Path(name), path))
                try:
                    stream = os.fdopen(fd, "w", encoding="utf-8", newline="")
                except BaseException:
                    os.close(fd)
                    raise
                with stream:
                    stream.write(content)
            # Each replacement is atomic, but the pair cannot be published atomically.
            for temporary, path in staged:
                os.replace(temporary, path)
                published += 1
        except OSError:
            if published:
                print("output publication failed after the first replacement; model and report may differ",
                      file=sys.stderr)
            raise
        finally:
            for temporary, _ in staged:
                temporary.unlink(missing_ok=True)
    print(json.dumps(rep["statistics"], indent=1))


if __name__ == "__main__":
    main()
