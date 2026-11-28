const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { Elm } = require(path.resolve(process.argv[2]));
const repository = path.join(__dirname, '..', '..');
const crypto = require('node:crypto');
const binary = fs.readFileSync(path.join(repository, 'models/phrase-v9.bin'));
function verifyModel(bytes) {
    assert.equal(crypto.createHash('sha256').update(bytes).digest('hex'), 'a9c9a832ece608ab69d9a35e5f9e6196871fe4d0fe759f89ebe3679f53909d81');
}
verifyModel(binary);
const swapped = Buffer.from(binary);
[swapped[57140], swapped[57141]] = [swapped[57141], swapped[57140]];
assert.notEqual(binary[57140], binary[57141]);
assert.throws(() => verifyModel(swapped));
const model = Array.from(binary);
const fixtures = JSON.parse(fs.readFileSync(path.join(repository, 'tests/vectors/phrase-v9.json'), 'utf8'));
assert.equal(fixtures.vectors.length, 1043);
assert.equal(fixtures.invalid.length, 22);
fixtures.vectors.push(
    { value_hex: '8000000000000000', phrase: 'maan maan maan matareba' },
    { value_hex: '74adc78af25c61c0', phrase: 'abona soara venya svillunya' },
);
fixtures.invalid.push(
    { case: 'ending_with_trailing_text', phrase: 'maan maan maanx' },
    { case: 'no_beginning_prefix', phrase: '??? maan maan' },
    { case: 'four_word_second_middle_prefix', phrase: 'maan maan maan matazion' },
    { case: 'three_word_second_middle_prefix', phrase: 'maan matakwara matarege' },
    { case: 'three_word_third_middle_prefix', phrase: 'maan matarege maitepai' },
    { case: 'three_word_fourth_middle_prefix', phrase: 'maan matarege matakwara' },
    { case: 'limit_27_invalid', phrase: 'a'.repeat(27) },
    { case: 'limit_28_invalid', phrase: 'a'.repeat(28) },
);
const { spawnSync } = require('node:child_process');
function python(operation, values) {
    const result = spawnSync('python', [path.join(__dirname, 'cross-check.py')], {
        input: JSON.stringify({ operation, values }), encoding: 'utf8',
    });
    assert.equal(result.status, 0, result.stderr || String(result.error));
    return JSON.parse(result.stdout);
}
const crossValues = Array.from({ length: 256 }, (_, i) => (BigInt(i) * 0x9e3779b97f4a7c15n & 0xffffffffffffffffn).toString(16).padStart(16, '0'));
const crossPhrases = python('encode', crossValues);
function toNumericVector({ value_hex, phrase }) {
    return { words: { high: parseInt(value_hex.slice(0, 8), 16), low: parseInt(value_hex.slice(8), 16) }, phrase };
}
const vectors = fixtures.vectors.map(toNumericVector);
const crossVectors = crossValues.map((value_hex, i) => toNumericVector({ value_hex, phrase: crossPhrases[i] }));
const app = Elm.CheckVectors.init({ flags: { model, vectors, invalid: fixtures.invalid.map(({ case: caseName, phrase }) => ({ caseName, phrase })), crossVectors } });
const reasons = ['too long: 28', 'too many words: 10', 'invalid word: ???', 'invalid word: ???', 'too few words: 2', 'invalid word layout: 2,2,2', 'word 3 digit 2: value 16 does not fit in 4 bits', 'word 1 digit 2: value 32 does not fit in 5 bits', 'word 2 digit 1: value 32 does not fit in 5 bits', 'word 2 digit 2: value 32 does not fit in 5 bits'];
const numericMaximum = { high: 4294967295, low: 4294967295 };
const invalidWords = [
    'high word is outside 0..4294967295: -1',
    'high word is outside 0..4294967295: 4294967296',
    'low word is outside 0..4294967295: -1',
    'low word is outside 0..4294967295: 4294967296',
];
const timeout = setTimeout(() => { throw new Error('Elm did not return vector results'); }, 5000);
app.ports.vectorResults.subscribe(results => {
    clearTimeout(timeout);
    assert.equal(results.crossValues?.length, crossValues.length, 'Elm must return independently generated cross-check results');
    assert.deepStrictEqual(results.crossValues, crossVectors, 'Elm must decode Python phrases');
    assert.deepStrictEqual(python('decode', results.crossValues.map(result => result.phrase)), crossValues, 'Python must decode Elm phrases');
    assert.deepStrictEqual(results.reasons, reasons);
    assert.deepStrictEqual(results, { numericMaximum, invalidWords, vectors, crossValues: crossVectors, rejected: fixtures.invalid.map(({ case: name }) => name), reasons });
    process.stdout.write(JSON.stringify({ fixtureValid: 1043, fixtureInvalid: 22, additionalValid: results.vectors.length - 1043, additionalInvalid: results.rejected.length - 22, crossImplementation: crossValues.length }) + '\n');
});

for (const invalidModel of [[...model.slice(0, 1), 0, ...model.slice(2)], model.slice(0, -1), [...model, 0]]) {
    const bad = Elm.CheckVectors.init({ flags: { model: invalidModel, vectors: [], invalid: [], crossVectors: [] } });
    const timer = setTimeout(() => { throw new Error('Elm did not reject invalid binary'); }, 5000);
    bad.ports.vectorResults.subscribe(result => {
        clearTimeout(timer);
        assert.equal(result, 'phrase-v9 model rejected');
    });
}
const swappedApp = Elm.CheckVectors.init({ flags: { model: Array.from(swapped), vectors: [], invalid: [], crossVectors: [] } });
const swappedTimer = setTimeout(() => { throw new Error('Elm did not load structurally valid swapped row'); }, 5000);
swappedApp.ports.vectorResults.subscribe(result => {
    clearTimeout(swappedTimer);
    assert.deepStrictEqual(result, { numericMaximum, invalidWords, vectors: [], crossValues: [], rejected: [], reasons });
});
