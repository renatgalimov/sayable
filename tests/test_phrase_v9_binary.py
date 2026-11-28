"""Verify the phrase-v9 asset independently of its generator."""
import hashlib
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


def unpack(data):
    """Read the fixed v9 asset without importing the writer or the JSON model."""
    if len(data) != 81716 or data[:10] != b'\x09phrase-v9':
        raise ValueError('bad header or length')
    bitmap = int.from_bytes(data[10:95], 'little')
    if bitmap >> 676 or data[95] != 106:
        raise ValueError('bad pool')
    pool = [chr(97 + n // 26) + chr(97 + n % 26)
            for n in range(676) if bitmap & (1 << n)]
    codes = [int.from_bytes(data[i:i + 2], 'big') for i in range(96, 308, 2)]
    if len(pool) != 512 or codes != sorted(set(codes)) or any(n >= 26 ** 3 for n in codes):
        raise ValueError('bad pool codes')
    pool += [''.join(chr(97 + n // d % 26) for d in (676, 26, 1)) for n in codes]
    ids = [data[308 + i] | ((data[1332 + i // 4] >> (2 * (i % 4)) & 3) << 8)
           for i in range(1024)]
    if any(n >= len(pool) for n in ids):
        raise ValueError('bad spelling reference')
    tokens = [('^' if i < 256 else '') + pool[n] + ('$' if 256 <= i < 512 else '')
              for i, n in enumerate(ids)]
    begin = [(i + data[1588 + i]) % 256 for i in range(256)]
    middle = [[512 + data[1844 + i] + (((data[50996 + i // 8] >> (i % 8)) & 1) << 8)
               for i in range(r * 64, (r + 1) * 64)] for r in range(768)]
    end32 = [[256 + data[57140 + i] for i in range(r * 32, (r + 1) * 32)]
             for r in range(768)]
    return dict(version='phrase-v9', tokens=tokens, begin=begin,
                contexts=begin + list(range(512, 1024)), middle=middle, end32=end32)


class BinaryTests(unittest.TestCase):
    def test_generator__when_run__should_emit_json_and_match_independent_unpack(self):
        self.assertTrue(GENERATOR.exists(), 'binary generator is missing')
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory) / 'model.bin'
            command = [sys.executable, str(GENERATOR), '--output', str(target)]
            result = subprocess.run(command, cwd=ROOT, check=True, capture_output=True, text=True)
            self.assertEqual(json.loads(result.stdout)['sha256'],
                             '05a8d0c582a708764143ecf8d2db35c91667067f80b61ea468acd0e62ba6fd9f')
            first = target.read_bytes()
            subprocess.run(command, cwd=ROOT, check=True)
            self.assertEqual(first, target.read_bytes())
            subprocess.run(command + ['--check'], cwd=ROOT, check=True)
            self.assertEqual(hashlib.sha256(first).hexdigest(),
                             '05a8d0c582a708764143ecf8d2db35c91667067f80b61ea468acd0e62ba6fd9f')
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
