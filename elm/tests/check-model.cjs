const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { Elm } = require(path.resolve(process.argv[2]));
const binary = fs.readFileSync(process.argv[3]);
const json = JSON.parse(fs.readFileSync(path.join(__dirname, '../../models/phrase-v9.json')));
const mutate = fn => { const copy = Buffer.from(binary); fn(copy); return [...copy]; };
const setReference = (b, i, value) => {
  b[308 + i] = value & 255;
  const shift = 2 * (i % 4), offset = 1332 + Math.floor(i / 4);
  b[offset] = (b[offset] & ~(3 << shift)) | ((value >> 8) << shift);
};
const reachable = json.middle[0][0];
const unused = json.tokens.findIndex((token, i) => i >= 512 && token === null);
const reachableRef = binary[308 + reachable] | (((binary[1332 + Math.floor(reachable / 4)] >> (2 * (reachable % 4))) & 3) << 8);
assert.notEqual(unused, -1);
const conflictingEnd = json.tokens.slice(256, 512).findIndex(token => json.middle[0].some(mid => json.tokens[mid] && token.slice(0, -1).startsWith(json.tokens[mid])));
assert.notEqual(conflictingEnd, -1, 'fixture has a possible cross-role prefix conflict');
// Insert a new pair and rebase every reference, leaving the new pool entry orphaned.
const addedCode = Array.from({ length: 676 }, (_, i) => i).find(i => !(binary[10 + (i >> 3)] & (1 << (i % 8))));
const addedRef = Array.from({ length: addedCode }, (_, i) => !!(binary[10 + (i >> 3)] & (1 << (i % 8)))).filter(Boolean).length;
const addedText = String.fromCharCode(97 + Math.floor(addedCode / 26), 97 + addedCode % 26);
const orphan = Buffer.from(binary);
orphan[10 + (addedCode >> 3)] |= 1 << (addedCode % 8);
for (let i = 0; i < 1024; i++) {
  const ref = binary[308 + i] | (((binary[1332 + Math.floor(i / 4)] >> (2 * (i % 4))) & 3) << 8);
  if (ref !== 1023 && ref >= addedRef) setReference(orphan, i, ref + 1);
}
// Replacing an ending with the added pair is valid only if its old spelling remains
// referenced elsewhere and every affected context remains prefix-free.
const refs = json.tokens.map((_, i) => binary[308 + i] | (((binary[1332 + Math.floor(i / 4)] >> (2 * (i % 4))) & 3) << 8));
const replacement = Array.from({ length: 256 }, (_, i) => i + 256).find(id =>
  refs.filter(ref => ref === refs[id]).length > 1 &&
  json.end32.every((row, context) => !row.includes(id) ||
    [...row.filter(other => other !== id), ...json.middle[context]].every(other => {
      const text = json.tokens[other]?.replace(/^\^|\$$/g, '');
      return !text || (!text.startsWith(addedText) && !addedText.startsWith(text));
    })));
assert.notEqual(replacement, undefined, 'fixture permits a valid larger pool');
const larger = Buffer.from(orphan);
setReference(larger, replacement, addedRef);
const cases = [
  [...binary],
  mutate(b => { b[94] &= 0x7f; }),
  mutate(b => { b[1] ^= 1; }),
  [...binary.subarray(0, binary.length - 1)],
  [...binary, 0],
  mutate(b => { b[94] |= 0x40; }),
  mutate(b => { const i = b.findIndex((v, i) => i >= 10 && i < 95 && v); b[i] &= b[i] - 1; }),
  mutate(b => { b[98] = b[96]; b[99] = b[97]; }),
  mutate(b => { b[306] = 255; b[307] = 255; }),
  mutate(b => { b[308] = 254; b[1332] |= 3; }),
  mutate(b => { b[308] = 0; b[1332] = (b[1332] & ~3) | 2; }),
  mutate(b => { b[1589] = (b[1588] - 1) & 255; }),
  mutate(b => { b[1845] = b[1844]; b[50996] = (b[50996] & ~2) | ((b[50996] & 1) << 1); }),
  mutate(b => { b[57141] = b[57140]; }),
  mutate(b => { b[57140] = conflictingEnd; }),
  mutate(b => { b[57140 + 32 * 7 + 1] = b[57140 + 32 * 7]; }),
  [...Buffer.from(JSON.stringify(json))],
  [],
  mutate(b => setReference(b, reachable, 1023)),
  mutate(b => setReference(b, unused, reachableRef)),
  [...orphan],
  [...larger],
];
// Reassign every occurrence of one ending to a compatible existing ending.
const absentEnding = 256;
const sparse = Buffer.from(binary);
const sparseEndings = structuredClone(json.end32);
const text = id => json.tokens[id]?.replace(/^\^|\$$/g, '');
let reassigned = 0;
for (let context = 0; context < sparseEndings.length; context++) {
  const row = sparseEndings[context];
  const index = row.indexOf(absentEnding);
  if (index < 0) continue;
  const alternative = Array.from({ length: 256 }, (_, i) => i + 256).find(id =>
    id !== absentEnding && text(id) && !row.includes(id) &&
    [...row.filter(other => other !== absentEnding), ...json.middle[context]].every(other =>
      !text(other) || (!text(other).startsWith(text(id)) && !text(id).startsWith(text(other)))));
  assert.notEqual(alternative, undefined, `compatible ending for context ${context}`);
  row[index] = alternative;
  sparse[57140 + 32 * context + index] = alternative - 256;
  reassigned++;
}
assert.ok(reassigned > 0);
assert.ok(json.tokens.some((token, id) => id !== absentEnding && text(id) === text(absentEnding)));
setReference(sparse, absentEnding, 1023);
const extraCases = cases.length;
cases.push(
  [...sparse],
  mutate(b => setReference(b, json.begin[0], 1023)),
  mutate(b => setReference(b, json.end32[0][0], 1023)),
  [...(() => { const b = Buffer.from(sparse); setReference(b, absentEnding, refs[absentEnding]); return b; })()],
  mutate(b => { b[1589] = (b[1588] - 1) & 255; }),
);
const app = Elm.CheckModel.init({ flags: cases });
app.ports.results.subscribe(allResults => {
  const results = allResults.slice(0, extraCases);
  const expectedSparse = structuredClone(results[0]);
  expectedSparse.tokens[absentEnding] = null;
  expectedSparse.end32 = sparseEndings;
  assert.equal(typeof allResults[extraCases], 'object', `unreachable ending must load, got ${typeof allResults[extraCases] === 'string' ? allResults[extraCases] : 'model'}`);
  assert.deepEqual(allResults[extraCases], expectedSparse, 'unreachable ending is absent in a valid sparse model');
  assert.equal(allResults[extraCases + 1], `missing token ${json.begin[0]}`, 'reachable beginning is required');
  assert.equal(allResults[extraCases + 2], `missing token ${json.end32[0][0]}`, 'reachable ending is required');
  assert.equal(allResults[extraCases + 3], `Invalid model: unused ending token ${absentEnding} is present`, 'unused ending is rejected');
  assert.equal(allResults[extraCases + 4], 'Invalid beginnings: tokens are not prefix-free', 'unused beginning is rejected');
  assert.equal(results[1], 'Invalid sparse model marker', 'unmarked models must be rejected');
  assert.deepEqual(results.slice(2, -4), [
    'Invalid model header',
    `Invalid model length: expected ${binary.length} bytes, received ${binary.length - 1}`,
    `Invalid model length: expected ${binary.length} bytes, received ${binary.length + 1}`,
    'Invalid token pool: reserved pair bits are set',
    'Invalid token reference at index 443: 564 (pool size 564)',
    'Invalid token pool: triple codes are not strictly increasing',
    'Invalid token pool: triple code 65535 is out of range',
    'Invalid token reference at index 0: 1022 (pool size 565)',
    'Invalid token at index 0: expected a two-letter token',
    'Invalid beginnings: tokens are not prefix-free',
    'Invalid context row 0: tokens are not prefix-free',
    'Invalid context row 0: tokens are not prefix-free',
    'Invalid context row 0: tokens are not prefix-free',
    'Invalid context row 7: tokens are not prefix-free',
    'Invalid model header',
    'Unable to decode model bytes',
  ], 'malformed assets rejected with reasons');
  assert.equal(results.at(-4), `missing token ${reachable}`, 'reachable null is rejected');
  assert.equal(results.at(-3), `Invalid model: unused middle token ${unused} is present`, 'unused present token is rejected');
  assert.equal(results.at(-2), `Invalid token pool: unreferenced spelling ${addedText}`, 'orphan pair is rejected');
  const expectedLarger = structuredClone(results[0]);
  expectedLarger.tokens[replacement] = addedText;
  assert.deepEqual(results.at(-1), expectedLarger, 'larger reachable pool preserves all other tables');
  assert.deepEqual(results[0], {
    tokens: json.tokens.map(t => t && t.replace(/^\^|\$$/g, '')),
    begin: json.begin,
    middle: json.middle,
    end32: json.end32,
    contexts: json.contexts,
  });
  console.log(JSON.stringify({ validated: true, malformedRejected: cases.length - 3 }));
});
