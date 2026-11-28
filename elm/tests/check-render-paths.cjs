const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { Elm } = require(path.resolve(process.argv[2]));
const root = path.join(__dirname, '../..');
const model = [...fs.readFileSync(path.join(root, 'models/phrase-v9.bin'))];
const json = JSON.parse(fs.readFileSync(path.join(root, 'models/phrase-v9.json')));
const tokens = json.tokens.map(token => token && token.replace(/^\^|\$$/g, ''));
const contexts = new Map(json.contexts.map((id, i) => [id, i]));
function layouts(remaining, slots) {
  if (!remaining) return [[]];
  if (remaining < 0 || !slots) return [];
  return [2, 3, 4].flatMap(length => layouts(remaining - length, slots - 1).map(rest => [length, ...rest]));
}
const allLayouts = layouts(10, 4);
assert.equal(allLayouts.length, 16);
const vectors = [];
function add(layoutIndex, wordIndex, begin, first, second, end) {
  const layout = allLayouts[layoutIndex];
  const widths = layout.length === 3 ? [6, 5, 5, 5] : [4, 4];
  let offset = 0, value = 0n, widthIndex = 0;
  const words = [];
  function put(digit, width) { assert.ok(digit >= 0 && digit < 2 ** width); value |= BigInt(digit) << BigInt(offset); offset += width; }
  put(layoutIndex, 4);
  layout.forEach((length, index) => {
    const active = index === wordIndex;
    const beginning = active ? begin : 0;
    put(beginning, 8);
    let token = json.begin[beginning], word = tokens[token];
    for (let middle = 0; middle < length - 2; middle++) {
      const width = widths[widthIndex++];
      const digit = active ? (middle === 0 ? first : second) % (2 ** width) : 0;
      put(digit, width);
      token = json.middle[contexts.get(token)][digit];
      word += tokens[token];
    }
    const digit = active ? end : 0;
    put(digit, 5);
    word += tokens[json.end32[contexts.get(token)][digit]];
    words.push(word);
  });
  assert.equal(offset, 64);
  vectors.push({ words: { high: Number(value >> 32n), low: Number(value & 0xffffffffn) }, phrase: words.join(' ') });
}
for (let layout = 0; layout < allLayouts.length; layout++) {
  allLayouts[layout].forEach((length, word) => {
    for (let begin = 0; begin < 256; begin++) add(layout, word, begin, begin % 64, (begin * 7) % 32, begin % 32);
    if (length > 2) for (let digit = 0; digit < 64; digit++) add(layout, word, 0, digit, 63 - digit, digit % 32);
  });
}
const firstSix = allLayouts.findIndex(layout => layout.length === 3 && layout[0] >= 3);
for (let begin = 0; begin < 256; begin++) for (let digit = 0; digit < 64; digit++) add(firstSix, 0, begin, digit, digit % 32, digit % 32);
const app = Elm.CheckRenderPaths.init({ flags: { model, vectors } });
const timer = setTimeout(() => { throw new Error('render path test timed out'); }, 120000);
app.ports.results.subscribe(result => {
  clearTimeout(timer);
  assert.deepEqual(result, { checked: vectors.length, failures: 0, firstFailure: '' });
  console.log(`render paths: ${vectors.length} canonical JSON vectors passed`);
});
