const assert = require('node:assert/strict');
const path = require('node:path');
const { Elm } = require(path.resolve(process.argv[2]));
const app = Elm.CheckBits.init();
const timeout = setTimeout(() => { throw new Error('Elm did not return bit results'); }, 5000);
app.ports.results.subscribe(results => {
    clearTimeout(timeout);
    assert.deepStrictEqual(results, [
        { error: 'read at offset 0 with width -1 and capacity 64: invalid width (expected 0..53)' },
        { error: 'write at offset 0 with width -1 and capacity 64: invalid width (expected 0..53)' },
        { error: 'read at offset 63 with width 2 and capacity 64: exceeds capacity' },
        { error: 'write at offset 63 with width 2 and capacity 64: exceeds capacity' },
        { error: 'read at offset 0 with width 1 and capacity 64: expected 8 octets, got 0' },
        { error: 'write at offset 0 with width 1 and capacity 64: expected 8 octets, got 0' },
        { error: 'read at offset 0 with width 1 and capacity 64: invalid octet (expected 0..255)' },
        { error: 'write at offset 0 with width 1 and capacity 64: invalid octet (expected 0..255)' },
        { error: 'read at offset -1 with width 1 and capacity 64: invalid offset' },
        { error: 'write at offset 0 with width 2 and capacity 64: invalid value -1' },
        { error: 'write at offset 0 with width 2 and capacity 64: invalid value 4' },
        { buffer: { octets: [254, 0, 0, 0, 0, 0, 0, 0], offset: 1 } },
        { write: { buffer: { octets: [128, 1, 0, 0, 0, 0, 0, 0], offset: 9 } }, read: { value: 3, buffer: { octets: [128, 1, 0, 0, 0, 0, 0, 0], offset: 9 } } },
        { value: 0, buffer: { octets: [0, 0, 0, 0, 0, 0, 0, 0], offset: 64 } },
        { error: 'read at offset 0 with width 54 and capacity 64: invalid width (expected 0..53)' },
        { error: 'write at offset 65 with width 0 and capacity 64: invalid offset' },
        { error: 'read at offset 0 with width 1 and capacity 64: invalid octet (expected 0..255)' },
        { write: { buffer: { octets: [255, 255, 255, 255, 255, 255, 31, 0], offset: 53 } }, read: { value: 9007199254740991, buffer: { octets: [255, 255, 255, 255, 255, 255, 31, 0], offset: 53 } } },
        { write: { buffer: { octets: [0, 0, 0, 0, 0, 0, 16, 0], offset: 53 } }, read: { value: 4503599627370496, buffer: { octets: [0, 0, 0, 0, 0, 0, 16, 0], offset: 53 } } },
        { write: { buffer: { octets: [205, 171, 137, 103, 69, 35, 26, 0], offset: 53 } }, read: { value: 7357130391268301, buffer: { octets: [205, 171, 137, 103, 69, 35, 26, 0], offset: 53 } } },
        { buffer: { octets: [255, 0, 0, 0, 0, 0, 0, 0], offset: 64 } },
        { error: 'write at offset 64 with width 0 and capacity 64: invalid value 1' },
    ]);
    console.log(`Bits: ${results.length} checks passed`);
});
