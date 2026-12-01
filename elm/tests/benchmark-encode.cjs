const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { performance } = require('node:perf_hooks');
if (!global.gc) throw new Error('Run with node --expose-gc');
const { Elm } = require(path.resolve(process.argv[2]));
const bytes = [...fs.readFileSync(process.argv[3])];
const values = Array.from({ length: 50000 }, (_, i) => {
  const value = BigInt(i) * 0x9e3779b97f4a7c15n & 0xffffffffffffffffn;
  return { high: Number(value >> 32n), low: Number(value & 0xffffffffn) };
});
global.gc();
const before = process.memoryUsage();
const app = Elm.BenchmarkEncode.init({ flags: bytes });
app.ports.ready.subscribe(ok => {
  assert.equal(ok, true);
  global.gc();
  const loaded = process.memoryUsage();
  const times = [];
  let start;
  app.ports.encoded.subscribe(checksum => {
    assert.ok(checksum > 0, 'every input must encode');
    times.push(performance.now() - start);
    if (times.length < 4) run();
    else {
      const samples = times.slice(1).sort((a, b) => a - b);
      global.gc();
      const end = process.memoryUsage();
      console.log(JSON.stringify({ count: values.length, medianMs: samples[1], encodesPerSecond: Math.round(values.length * 1000 / samples[1]), retainedHeapBytes: loaded.heapUsed - before.heapUsed, retainedRssBytes: loaded.rss - before.rss, finalHeapBytes: end.heapUsed }));
    }
  });
  function run() { start = performance.now(); app.ports.encodeBatch.send(values); }
  run();
});
