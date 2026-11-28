#!/usr/bin/env python3
"""Generate the pinned phrase-v9 binary from the canonical reference model."""
import argparse
import hashlib
import json
import os
import tempfile
from pathlib import Path

from compile_phrase import reachable_token_ids

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / 'models' / 'phrase-v9.json'
OUTPUT = ROOT / 'models' / 'phrase-v9.bin'
SOURCE_HASH = '1e4df6fb95511f1072e269354df7d44b41291a4ca975e0ae25d39d2c04f16d1a'
BINARY_HASH = 'a9c9a832ece608ab69d9a35e5f9e6196871fe4d0fe759f89ebe3679f53909d81'


def planes(values, width):
    high = bytearray((len(values) * (width - 8) + 7) // 8)
    for i, value in enumerate(values):
        if not 0 <= value < 1 << width:
            raise ValueError('plane value out of range')
        high[i * (width - 8) // 8] |= (value >> 8) << (i * (width - 8) % 8)
    return bytes(value & 255 for value in values) + high


def pack(model):
    if {i for i, token in enumerate(model['tokens']) if token is not None} != reachable_token_ids(model):
        raise ValueError('token slots do not match reachability')
    spellings = [token.strip('^$') if token is not None else None for token in model['tokens']]
    pool2 = sorted({s for s in spellings if s is not None and len(s) == 2})
    pool3 = sorted({s for s in spellings if s is not None and len(s) == 3})
    if (len(pool3) > 255 or len(pool2) + len(pool3) > 1023
            or any(s is not None and (len(s) not in (2, 3) or any(c < 'a' or c > 'z' for c in s))
                   for s in spellings)):
        raise ValueError('bad spelling pool')
    if any(s is not None and len(s) != 2 for s in spellings[:256] + spellings[512:]):
        raise ValueError('beginning and middle spellings must be two-letter')
    index = {s: i for i, s in enumerate(pool2 + pool3)}

    def code(s):
        value = 0
        for letter in s:
            value = value * 26 + ord(letter) - ord('a')
        return value

    return b''.join((
        b'\x09phrase-v9',
        (sum(1 << code(s) for s in pool2) | (1 << 679)).to_bytes(85, 'little'),
        bytes([len(pool3)]) + b''.join(code(s).to_bytes(2, 'big') for s in pool3),
        planes([index[s] if s is not None else 1023 for s in spellings], 10),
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
