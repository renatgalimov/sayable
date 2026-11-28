#!/usr/bin/env python3
"""Generate the pinned phrase-v9 binary from the canonical reference model."""
import argparse
import hashlib
import json
import os
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / 'models' / 'phrase-v9.json'
OUTPUT = ROOT / 'models' / 'phrase-v9.bin'
SOURCE_HASH = 'fd20cca56b7d49ccf6827c1b0aab688fe2b3c2d344c03c8cd88b37b34e611cad'
BINARY_HASH = '05a8d0c582a708764143ecf8d2db35c91667067f80b61ea468acd0e62ba6fd9f'


def planes(values, width):
    high = bytearray((len(values) * (width - 8) + 7) // 8)
    for i, value in enumerate(values):
        if not 0 <= value < 1 << width:
            raise ValueError('plane value out of range')
        high[i * (width - 8) // 8] |= (value >> 8) << (i * (width - 8) % 8)
    return bytes(value & 255 for value in values) + high


def pack(model):
    spellings = [token.strip('^$') for token in model['tokens']]
    pool2 = sorted({s for s in spellings if len(s) == 2})
    pool3 = sorted({s for s in spellings if len(s) == 3})
    index = {s: i for i, s in enumerate(pool2 + pool3)}

    def code(s):
        value = 0
        for letter in s:
            value = value * 26 + ord(letter) - ord('a')
        return value

    return b''.join((
        b'\x09phrase-v9',
        sum(1 << code(s) for s in pool2).to_bytes(85, 'little'),
        bytes([len(pool3)]) + b''.join(code(s).to_bytes(2, 'big') for s in pool3),
        planes([index[s] for s in spellings], 10),
        bytes((value - i) % 256 for i, value in enumerate(model['begin'])),
        planes([value - 512 for row in model['middle'] for value in row], 9),
        bytes(value - 256 for row in model['end32'] for value in row),
    ))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, default=OUTPUT)
    parser.add_argument('--check', action='store_true')
    args = parser.parse_args()
    source = SOURCE.read_bytes()
    if hashlib.sha256(source).hexdigest() != SOURCE_HASH:
        raise ValueError('canonical model hash mismatch')
    data = pack(json.loads(source))
    if hashlib.sha256(data).hexdigest() != BINARY_HASH:
        raise ValueError('generated binary hash mismatch')
    if args.check:
        if args.output.read_bytes() != data:
            raise ValueError('binary differs from generated output')
    else:
        if args.output.resolve() == SOURCE.resolve() or (args.output.exists() and os.path.samefile(args.output, SOURCE)):
            raise ValueError('output aliases source')
        name = None
        try:
            with tempfile.NamedTemporaryFile(dir=args.output.parent, delete=False) as stream:
                name = stream.name
                stream.write(data)
            os.replace(name, args.output)
        finally:
            if name and os.path.exists(name):
                os.unlink(name)
    print(json.dumps({'output': str(args.output), 'bytes': len(data), 'sha256': BINARY_HASH, 'check': args.check}))


if __name__ == '__main__':
    main()
