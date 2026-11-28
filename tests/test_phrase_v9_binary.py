"""Verify the phrase-v9 asset independently of its generator."""
import hashlib
import importlib.util
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
GENERATOR = ROOT / 'compiler' / 'pack_phrase_v9.py'
MODEL = ROOT / 'models' / 'phrase-v9.json'
BINARY = ROOT / 'models' / 'phrase-v9.bin'
FIELDS = ('version', 'tokens', 'begin', 'contexts', 'middle', 'end32')
ABSENT = {800, 877, 891, 895, 896, 910, 911, 923, 928, 930, 934, 949, 953, 954, 956, 959,
          962, 963, 965, 967, 970, 972, 973, 977, 981, 983, 984, 985, 986, 990, 991, 992,
          995, 996, 997, 998, 999, 1002, 1004, 1005, 1006, 1009, 1010, 1011, 1012, 1013,
          1014, 1015, 1017, 1018, 1019, 1021, 1022, 1023}
REMOVED = set('bj bv cj cs cw dg dk dv eq fd gc gp gz hc hj hp hs hv jg jl jy kv lq lr mh mq mz '
              'nq nx oq pf pn qe ql qn qq qs qt rq sq tc td uq vn vt wl ws xc xp xs xx yz zw'.split())


def sparse_model():
    model = json.loads(MODEL.read_bytes())
    for i in ABSENT:
        model['tokens'][i] = None
    return model


def writer():
    sys.path.insert(0, str(GENERATOR.parent))
    spec = importlib.util.spec_from_file_location('pack_phrase_v9', GENERATOR)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def unpack(data):
    """Read the v9 asset without importing the writer or the JSON model."""
    if len(data) < 96 or data[:10] != b'\x09phrase-v9':
        raise ValueError('bad header or length')
    bitmap = int.from_bytes(data[10:95], 'little')
    if bitmap >> 676 != 8:
        raise ValueError('bad pool')
    pool = [chr(97 + n // 26) + chr(97 + n % 26)
            for n in range(676) if bitmap & (1 << n)]
    offset = 96 + 2 * data[95]
    if len(data) != offset + 81408:
        raise ValueError('bad header or length')
    codes = [int.from_bytes(data[i:i + 2], 'big') for i in range(96, offset, 2)]
    if codes != sorted(set(codes)) or any(n >= 26 ** 3 for n in codes):
        raise ValueError('bad pool codes')
    pool += [''.join(chr(97 + n // d % 26) for d in (676, 26, 1)) for n in codes]
    if len(pool) > 1023:
        raise ValueError('bad pool size')
    ids = [data[offset + i] | ((data[offset + 1024 + i // 4] >> (2 * (i % 4)) & 3) << 8)
           for i in range(1024)]
    if any(n != 1023 and n >= len(pool) for n in ids):
        raise ValueError('bad spelling reference')
    tokens = [None if n == 1023 else ('^' if i < 256 else '') + pool[n] + ('$' if 256 <= i < 512 else '')
              for i, n in enumerate(ids)]
    begin = [(i + data[offset + 1280 + i]) % 256 for i in range(256)]
    middle = [[512 + data[offset + 1536 + i] + (((data[offset + 50688 + i // 8] >> (i % 8)) & 1) << 8)
               for i in range(r * 64, (r + 1) * 64)] for r in range(768)]
    end32 = [[256 + data[offset + 56832 + i] for i in range(r * 32, (r + 1) * 32)]
             for r in range(768)]
    return dict(version='phrase-v9', tokens=tokens, begin=begin,
                contexts=begin + list(range(512, 1024)), middle=middle, end32=end32)


class BinaryTests(unittest.TestCase):
    def test_writer__when_reachable_spelling_count_changes__should_pack_model(self):
        model = sparse_model()
        self.assertEqual(model['tokens'][338], 'nga$')
        model['tokens'][338] = 'cw$'
        data = writer().pack(model)
        self.assertEqual(int.from_bytes(data[10:95], 'little').bit_count() - 1, 460)
        self.assertEqual(data[95], 105)
        self.assertEqual(unpack(data), {k: model[k] for k in FIELDS})

    def test_writer__when_beginning_or_middle_has_three_letters__should_reject(self):
        for index, token in ((163, '^aaa'), (512, 'aaa')):
            model = sparse_model()
            model['tokens'][index] = token
            with self.subTest(index=index), self.assertRaisesRegex(ValueError, 'two-letter'):
                writer().pack(model)

    def test_writer__when_spelling_is_invalid__should_reject(self):
        for token in ('^a', '^abcd', '^aA', '^aé', '^a^b'):
            model = sparse_model()
            model['tokens'][163] = token
            with self.subTest(token=token), self.assertRaisesRegex(ValueError, 'bad spelling pool'):
                writer().pack(model)

    def test_writer__when_triple_count_exceeds_limit__should_reject(self):
        model = sparse_model()
        indices = list(range(256, 512))
        self.assertTrue(all(model['tokens'][i] is not None for i in indices))
        for n, i in enumerate(indices):
            spelling = ''.join(chr(97 + (n % 255) // d % 26) for d in (676, 26, 1))
            model['tokens'][i] = spelling + '$'
        data = writer().pack(model)
        self.assertEqual(data[95], 255)
        self.assertEqual(unpack(data), {k: model[k] for k in FIELDS})
        model['tokens'][indices[255]] = 'ajv$'
        with self.assertRaisesRegex(ValueError, 'bad spelling pool'):
            writer().pack(model)

    def test_writer__when_role_presence_disagrees_with_reachability__should_reject(self):
        for index, token in ((0, None), (800, 'zz')):
            model = sparse_model()
            model['tokens'][index] = token
            with self.subTest(index=index), self.assertRaisesRegex(ValueError, 'reachability'):
                writer().pack(model)

    def test_unpack__when_marker_or_spelling_reference_is_invalid__should_reject(self):
        data = bytearray(BINARY.read_bytes())
        for offset, value in ((94, data[94] & 0x7f), (94, data[94] | 0x10), (308, 0xfe)):
            bad = data.copy()
            bad[offset] = value
            if offset == 308:
                bad[1332] |= 3
            with self.subTest(offset=offset, value=value), self.assertRaises(ValueError):
                unpack(bad)

    def test_sparse_writer__when_roles_are_unreachable__should_mark_absent_slots(self):
        data = writer().pack(sparse_model())
        self.assertEqual(data[94] & 0xf0, 0x80)
        self.assertEqual(data[95], 106)
        ids = [data[308 + i] | ((data[1332 + i // 4] >> (2 * (i % 4)) & 3) << 8)
               for i in range(1024)]
        self.assertEqual({i for i, n in enumerate(ids) if n == 1023}, ABSENT)
        bitmap = int.from_bytes(data[10:95], 'little') & ((1 << 676) - 1)
        pool = {chr(97 + n // 26) + chr(97 + n % 26) for n in range(676) if bitmap & (1 << n)}
        self.assertEqual(len(pool), 459)
        expected = {token.strip('^$') for token in sparse_model()['tokens'] if token is not None}
        self.assertEqual(pool, {s for s in expected if len(s) == 2})
        triples = {''.join(chr(97 + n // d % 26) for d in (676, 26, 1))
                   for n in (int.from_bytes(data[i:i + 2], 'big') for i in range(96, 308, 2))}
        self.assertEqual(triples, {s for s in expected if len(s) == 3})
        self.assertFalse(pool & REMOVED)
        self.assertIn('wh', pool)

    def test_generator__when_run__should_emit_json_and_match_independent_unpack(self):
        self.assertTrue(GENERATOR.exists(), 'binary generator is missing')
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory) / 'model.bin'
            command = [sys.executable, str(GENERATOR), '--output', str(target)]
            result = subprocess.run(command, cwd=ROOT, check=True, capture_output=True, text=True)
            self.assertEqual(json.loads(result.stdout)['sha256'],
                             'a9c9a832ece608ab69d9a35e5f9e6196871fe4d0fe759f89ebe3679f53909d81')
            first = target.read_bytes()
            subprocess.run(command, cwd=ROOT, check=True)
            self.assertEqual(first, target.read_bytes())
            subprocess.run(command + ['--check'], cwd=ROOT, check=True)
            self.assertEqual(hashlib.sha256(first).hexdigest(),
                             'a9c9a832ece608ab69d9a35e5f9e6196871fe4d0fe759f89ebe3679f53909d81')
            model = json.loads(MODEL.read_bytes())
            self.assertEqual(unpack(first), {k: model[k] for k in FIELDS})
            self.assertEqual(first, BINARY.read_bytes())
            target.write_bytes(first[:-1])
            self.assertNotEqual(subprocess.run(command + ['--check'], cwd=ROOT).returncode, 0)
            self.assertEqual(target.read_bytes(), first[:-1])

    def test_unpack__when_header_or_length_is_invalid__should_reject(self):
        data = BINARY.read_bytes()
        for bad in (b'', data[:-1], data + b'\0', b'\x08' + data[1:]):
            with self.subTest(size=len(bad)), self.assertRaises(ValueError):
                unpack(bad)

    def test_generator__when_output_is_source_hardlink__should_not_overwrite_it(self):
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory) / 'model.json'
            target.hardlink_to(MODEL)
            original = MODEL.read_bytes()
            result = subprocess.run([sys.executable, str(GENERATOR), '--output', str(target)],
                                    cwd=ROOT, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(result.stdout, '')
            self.assertEqual(MODEL.read_bytes(), original)


if __name__ == '__main__':
    unittest.main()
