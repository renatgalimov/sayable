"""Tests for the shared model and vectors."""
import csv
import hashlib
import json
import lzma
import random
import unittest
from pathlib import Path

from test_phrase import decode, phrase

ROOT = Path(__file__).resolve().parents[1]
MODEL = ROOT / 'models' / 'phrase-v8.json'
VECTORS = ROOT / 'tests' / 'vectors' / 'phrase-v8.json'


class ReleasedModelTests(unittest.TestCase):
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
        token_lengths = [len(phrase.text_of(token)) for token in model['tokens']]
        self.assertEqual((model['version'], fixtures['model_version'], len(model['begin']),
                          set(token_lengths[:256]), set(token_lengths[256:512]), set(token_lengths[512:]),
                          len(fixtures['vectors']), len(fixtures['invalid'])),
                         ('phrase-v9', 'phrase-v9', 256, {2}, {2, 3}, {2}, 1043, 22))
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
