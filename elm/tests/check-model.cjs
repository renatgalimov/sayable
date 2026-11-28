const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { Elm } = require(path.resolve(process.argv[2]));
const binary = fs.readFileSync(process.argv[3]);
const json = JSON.parse(fs.readFileSync(path.join(__dirname, '../../models/phrase-v9.json')));
const mutate = fn => { const copy = Buffer.from(binary); fn(copy); return [...copy]; };
const conflictingEnd = json.tokens.slice(256, 512).findIndex(token => json.middle[0].some(mid => token.slice(0, -1).startsWith(json.tokens[mid])));
assert.notEqual(conflictingEnd, -1, 'fixture has a possible cross-role prefix conflict');
const cases = [
  [...binary],
  mutate(b => { b[1] ^= 1; }),
  [...binary.subarray(0, binary.length - 1)],
  [...binary, 0],
  mutate(b => { b[94] |= 0x80; }),
  mutate(b => { b[96] = 255; b[97] = 255; }),
  mutate(b => { b[308] = 255; b[1332] |= 3; }),
  mutate(b => { b[1589] = (b[1588] - 1) & 255; }),
  mutate(b => { b[1845] = b[1844]; b[50996] = (b[50996] & ~2) | ((b[50996] & 1) << 1); }),
  mutate(b => { b[57141] = b[57140]; }),
  mutate(b => { b[57140] = conflictingEnd; }),
  [...Buffer.from(JSON.stringify(json))],
];
const app = Elm.CheckModel.init({ flags: cases });
app.ports.results.subscribe(results => {
  assert.deepEqual(results.slice(1), Array(cases.length - 1).fill(null), 'malformed assets rejected');
  assert.deepEqual(results[0], {
    tokens: json.tokens.map(t => t.replace(/^\^|\$$/g, '')),
    begin: json.begin,
    middle: json.middle,
    end32: json.end32,
    contexts: json.contexts,
  });
  console.log(JSON.stringify({ validated: true, malformedRejected: cases.length - 1 }));
});
