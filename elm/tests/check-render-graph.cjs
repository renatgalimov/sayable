const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { Elm } = require(path.resolve(process.argv[2]));
const root = path.join(__dirname, '../..');
const model = [...fs.readFileSync(path.join(root, 'models/phrase-v9.bin'))];
const json = JSON.parse(fs.readFileSync(path.join(root, 'models/phrase-v9.json')));
const tokens = json.tokens.map(token => token && token.replace(/^\^|\$$/g, ''));
const app = Elm.CheckRenderGraph.init({ flags: { model, tokens, begin: json.begin, middle: json.middle, end32: json.end32 } });
const timer = setTimeout(() => { throw new Error('render graph test timed out'); }, 30000);
app.ports.results.subscribe(result => {
  clearTimeout(timer);
  assert.deepEqual(result, { roots: 256, firstTransitions: 16384, secondTransitions: 524288, failures: 0 });
  console.log('render graph: all 524,288 reachable second transitions and endings passed before deduplication');
});
