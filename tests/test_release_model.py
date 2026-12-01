"""Tests for the shared model and vectors."""
import csv
import copy
import hashlib
import itertools
import json
import lzma
import random
import unittest
from pathlib import Path

from test_phrase import decode, phrase

ROOT = Path(__file__).resolve().parents[1]
MODEL = ROOT / 'models' / 'phrase-v8.json'
VECTORS = ROOT / 'tests' / 'vectors' / 'phrase-v8.json'


def get_reachable_mapping_hash(model):
    layouts = sorted(layout for count in (3, 4)
                     for layout in itertools.product((2, 3, 4), repeat=count)
                     if sum(layout) == 10)
    rows = {token: row for row, token in enumerate(model['contexts'])}
    tokens = set(model['begin'])
    middle, ending = set(), set()
    for layout in layouts:
        widths = iter((6, 5, 5, 5) if len(layout) == 3 else (4, 4))
        for length in layout:
            current = set(model['begin'])
            for _ in range(length - 2):
                width = next(widths)
                choices = {(rows[token], digit) for token in current for digit in range(1 << width)}
                middle.update(choices)
                current = {model['middle'][row][digit] for row, digit in choices}
                tokens.update(current)
            choices = {(rows[token], digit) for token in current for digit in range(32)}
            ending.update(choices)
            tokens.update(model['end32'][row][digit] for row, digit in choices)
    mapping = {
        'begin': model['begin'],
        'tokens': [[token, model['tokens'][token]] for token in sorted(tokens)],
        'middle': [[row, digit, model['middle'][row][digit]] for row, digit in sorted(middle)],
        'ending': [[row, digit, model['end32'][row][digit]] for row, digit in sorted(ending)],
    }
    return hashlib.sha256(json.dumps(mapping, sort_keys=True, separators=(',', ':')).encode()).hexdigest()


class ReleasedModelTests(unittest.TestCase):
    def test_v9_mapping__when_reachable__should_match_pre_pruning_digest(self):
        model = json.loads((ROOT / 'models' / 'phrase-v9.json').read_bytes())
        self.assertEqual(get_reachable_mapping_hash(model),
                         'a05ab06a116ea074f064fffd6938a726ebe04dc25599b08043a0085006b8164e')

    def test_v9_mapping_digest__when_reachable_choice_changes__should_differ(self):
        model = json.loads((ROOT / 'models' / 'phrase-v9.json').read_bytes())
        changed = copy.deepcopy(model)
        changed['middle'][0][0] = changed['middle'][0][1]
        self.assertNotEqual(get_reachable_mapping_hash(changed),
                            'a05ab06a116ea074f064fffd6938a726ebe04dc25599b08043a0085006b8164e')

    def test_v9_model__when_generated__should_omit_unreachable_spellings(self):
        model = json.loads((ROOT / 'models' / 'phrase-v9.json').read_bytes())
        missing = {800, 877, 891, 895, 896, 910, 911, 923, 928, 930, 934, 949, 953, 954, 956, 959, 962, 963, 965, 967, 970, 972, 973, 977, 981, 983, 984, 985, 986, 990, 991, 992, 995, 996, 997, 998, 999, 1002, 1004, 1005, 1006, 1009, 1010, 1011, 1012, 1013, 1014, 1015, 1017, 1018, 1019, 1021, 1022, 1023}
        unused = set('bj bv cj cs cw dg dk dv eq fd gc gp gz hc hj hp hs hv jg jl jy kv lq lr mh mq mz nq nx oq pf pn qe ql qn qq qs qt rq sq tc td uq vn vt wl ws xc xp xs xx yz zw'.split())
        self.assertEqual({i for i, token in enumerate(model['tokens']) if token is None}, missing)
        self.assertFalse(unused & {token.strip('^$') for token in model['tokens'] if token is not None})
        self.assertIn('^wh', model['tokens'][:256])

    @classmethod
    def setUpClass(cls):
        cls.model = json.loads(MODEL.read_bytes())
        cls.vectors = json.loads(VECTORS.read_bytes())

    def test_version_and_golden_vectors(self):
        self.assertEqual(self.model['version'], 'phrase-v8')
        self.assertEqual(self.vectors['model_version'], 'phrase-v8')
        self.assertEqual(self.vectors['model_sha256'], hashlib.sha256(MODEL.read_bytes()).hexdigest())
        values = [int(vector['value_hex'], 16) for vector in self.vectors['vectors']]
        self.assertEqual(len(values), len(set(values)))
        self.assertTrue({0, 0x17, 2**64 - 1}.issubset(values))
        self.assertEqual({value & 15 for value in values}, set(range(16)))
        middle_choices = set()
        for vector, value in zip(self.vectors['vectors'], values):
            self.assertRegex(vector['value_hex'], r'^[0-9a-f]{16}$')
            self.assertEqual(phrase.encode(self.model, value), vector['phrase'])
            self.assertEqual(decode(self.model, vector['phrase']), value)
            remaining = value >> 4
            for length in phrase.layouts()[value & 15]:
                token = self.model['begin'][remaining % phrase.BEGIN_SIZE]
                remaining //= phrase.BEGIN_SIZE
                for _ in range(length - 2):
                    row, digit = phrase.context(self.model, token), remaining % phrase.MIDDLE_SIZE
                    middle_choices.add((row, digit))
                    token = self.model['middle'][row][digit]
                    remaining //= phrase.MIDDLE_SIZE
                remaining //= phrase.END_SIZE
        self.assertGreaterEqual(len(middle_choices), 2000)

    def test_phrase_v9__when_loaded__should_use_short_tokens_and_match_vectors(self):
        model_bytes = (ROOT / 'models' / 'phrase-v9.json').read_bytes()
        model = json.loads(model_bytes)
        fixtures = json.loads((VECTORS.parent / 'phrase-v9.json').read_bytes())
        token_lengths = [len(phrase.text_of(token)) if token is not None else None for token in model['tokens']]
        self.assertEqual((model['version'], fixtures['model_version'], len(model['begin']),
                          set(token_lengths[:256]), set(token_lengths[256:512]), set(token_lengths[512:]),
                          len(fixtures['vectors']), len(fixtures['invalid'])),
                         ('phrase-v9', 'phrase-v9', 256, {2}, {2, 3}, {2, None}, 1043, 22))
        self.assertEqual(hashlib.sha256(model_bytes).hexdigest(), fixtures['model_sha256'])
        self.assertEqual(tuple(vector['value_hex'] for vector in fixtures['vectors']),
                         tuple(vector['value_hex'] for vector in self.vectors['vectors']))
        for vector in fixtures['vectors']:
            with self.subTest(value=vector['value_hex']):
                value = int(vector['value_hex'], 16)
                self.assertEqual((phrase.encode(model, value), decode(model, vector['phrase'])),
                                 (vector['phrase'], value))
        for case in fixtures['invalid']:
            with self.subTest(case=case['case']):
                self.assertIsNone(decode(model, case['phrase']))

    def test_seeded_reference_roundtrips_and_distinct_phrases(self):
        rng = random.Random(0x51a7ab1e)
        values = [rng.getrandbits(64) for _ in range(20000)]
        self.assertEqual(len(values), len(set(values)))
        outputs = [phrase.encode(self.model, value) for value in values]
        self.assertEqual(len(outputs), len(set(outputs)))
        for value, output in zip(values, outputs):
            self.assertEqual(decode(self.model, output), value)

    def test_source_contributions_cover_corpus(self):
        sources = ROOT / 'models' / 'sources'
        with (sources / 'inputs.csv').open(encoding='utf-8', newline='') as stream:
            inputs = {(row['family'], row['snapshot']) for row in csv.DictReader(stream)}
        words, unknown = set(), set()
        with lzma.open(sources / 'contributions.csv.xz', 'rt', encoding='utf-8', newline='') as stream:
            for row in csv.DictReader(stream):
                source = (row['family'], row['input'])
                if source not in inputs:
                    unknown.add(source)
                words.add(row['word'])
        self.assertFalse(unknown)
        corpus = phrase.corpus_words(ROOT / 'models' / 'training-data' / 'phrase-words.txt.xz')
        self.assertEqual(words, set(corpus))

    def test_shared_invalid_phrases(self):
        cases = self.vectors['invalid']
        names = [case['case'] for case in cases]
        self.assertEqual(len(names), len(set(names)))
        self.assertTrue({'empty', 'leading_space', 'trailing_space', 'double_space', 'tab',
                         'uppercase', 'extra_token', 'missing_token', 'invalid_layout',
                         'overlong'}.issubset(names))
        for case in cases:
            with self.subTest(case=case['case']):
                self.assertIsNone(decode(self.model, case['phrase']))


if __name__ == '__main__':
    unittest.main()
