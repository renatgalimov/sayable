const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { Elm } = require(path.resolve(process.argv[2]));
const first = fs.readFileSync(path.join(__dirname, '../../models/phrase-v9.bin'));
const ending = Buffer.from(first);
[ending[57140], ending[57141]] = [ending[57141], ending[57140]];
assert.notEqual(first[57140], first[57141]);
const middle = Buffer.from(first);
[middle[1844], middle[1845]] = [middle[1845], middle[1844]];
const high = middle[50996];
middle[50996] = (high & 252) | ((high & 1) << 1) | ((high & 2) >> 1);
assert.notDeepEqual(middle, first);
const app = Elm.CheckIndependentModels.init({ flags: { first: [...first], ending: [...ending], middle: [...middle] } });
const timer = setTimeout(() => { throw new Error('Elm did not return independent model results'); }, 5000);
app.ports.results.subscribe(result => {
  clearTimeout(timer);
  assert.deepEqual(result, {
    first: 'maan maan maan matarege',
    ending: 'mana mana mana matarege',
    middle: 'maan maan maan makainin',
    firstAgain: true,
    endingAgain: true,
    firstDecodes: true,
    endingDecodes: true,
    middleDecodes: true,
  });
  console.log('independent original, ending-swapped and middle-swapped models: passed');
});
