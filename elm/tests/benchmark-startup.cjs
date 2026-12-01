const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const zlib = require('node:zlib');
const { performance } = require('node:perf_hooks');

const [workerPath, modelPath] = process.argv.slice(2);
if (!workerPath || !modelPath) {
  throw new Error('Usage: node elm/tests/benchmark-startup.cjs <compiled BenchmarkModel.js> <model.bin>');
}
const { Elm } = require(path.resolve(workerPath));
const samples = 15;
const elapsed = start => performance.now() - start;
const median = values => [...values].sort((a, b) => a - b)[Math.floor(values.length / 2)];

async function initialize(bytes) {
  const start = performance.now();
  const app = Elm.BenchmarkModel.init({ flags: bytes });
  const result = await new Promise((resolve, reject) => {
    const timeout = setTimeout(() => reject(new Error('Elm did not return a result')), 5000);
    app.ports.results.subscribe(value => { clearTimeout(timeout); resolve(value); });
  });
  assert.equal(result, true, 'production loader rejected the model');
  return elapsed(start);
}

(async () => {
  const reads = [];
  let model;
  for (let i = 0; i < samples; i++) {
    const start = performance.now();
    model = fs.readFileSync(modelPath);
    reads.push(elapsed(start));
  }
  const start = performance.now();
  const bytes = [...model];
  const prepareMs = elapsed(start);
  assert.equal(bytes.length, model.length);
  const starts = [];
  for (let i = 0; i < samples; i++) starts.push(await initialize(bytes));
  console.log(JSON.stringify({
    rawBytes: model.length,
    gzipBytes: zlib.gzipSync(model, { level: 9 }).length,
    fileReadFirstMs: reads[0],
    fileReadMedianMs: median(reads),
    byteArrayPreparationMs: prepareMs,
    initializationFirstMs: starts[0],
    initializationMedianMs: median(starts),
    samples,
  }, null, 2));
})().catch(error => { console.error(error); process.exitCode = 1; });
