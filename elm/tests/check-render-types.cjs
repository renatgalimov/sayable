const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const { spawnSync } = require('node:child_process');
const project = path.join(__dirname, '..');
const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'sayable-types-'));
const elm = process.argv[2] || 'elm';
try {
  const config = JSON.parse(fs.readFileSync(path.join(project, 'elm.json')));
  config['source-directories'] = ['src', 'probes'];
  fs.writeFileSync(path.join(temp, 'elm.json'), JSON.stringify(config));
  fs.symlinkSync(path.join(project, 'src'), path.join(temp, 'src'));
  fs.mkdirSync(path.join(temp, 'probes'));
  function compile(body) {
    fs.writeFileSync(path.join(temp, 'probes/Probe.elm'), `module Probe exposing (probe)\nimport Array\nimport Sayable.PhraseV9.Bits as Bits\nimport Sayable.PhraseV9 as PhraseV9\nimport Sayable.PhraseV9.Model as Model\n${body}\n`);
    return spawnSync(elm, ['make', 'probes/Probe.elm', '--output=/dev/null'], { cwd: temp, encoding: 'utf8', timeout: 120000 });
  }
  const good = compile('probe : Model.Middle -> Model.Last\nprobe = Model.secondMiddle 0');
  assert.equal(good.status, 0, good.stderr);
  const numeric = compile('probe : Result String PhraseV9.UInt64\nprobe = PhraseV9.fromWords { high = 0xFFFFFFFF, low = 0xFFFFFFFF }');
  assert.equal(numeric.status, 0, numeric.stderr);
  const test_write__when_buffer_is_forged__should_reject_it = 'probe = Bits.write { width = 1, value = 0 } { octets = Array.empty, offset = 0 }';
  const test_encode__when_model_and_number_are_valid__should_return_string = compile('probe : PhraseV9.Model -> PhraseV9.UInt64 -> String\nprobe = PhraseV9.encode');
  assert.equal(test_encode__when_model_and_number_are_valid__should_return_string.status, 0, test_encode__when_model_and_number_are_valid__should_return_string.stderr);
  for (const body of [
    test_write__when_buffer_is_forged__should_reject_it,
    'probe = Bits.Buffer { octets = Array.empty, offset = 0 }',
    'probe : Model.Last -> Model.Last\nprobe = Model.secondMiddle 0',
    'probe : Model.Beginning -> Model.Last\nprobe = Model.secondMiddle 0',
    'probe : Model.Last -> Model.Middle\nprobe = Model.firstMiddle 0',
    'probe : Model.Beginning\nprobe = "ending"',
    'probe : Model.Beginning\nprobe = Model.Beginning { leaf = { text = "forged", endings = Array.empty }, middles = Array.empty }',
    'probe : Model.Middle\nprobe = Model.Middle { leaf = { text = "forged", endings = Array.empty }, middles = Array.empty }',
    'probe : Model.Last\nprobe = Model.Last { text = "forged", endings = Array.empty }',
    'probe = Model.compileRender',
    'probe : PhraseV9.UInt64\nprobe = PhraseV9.UInt64 { high = -1, low = 0 }',
    'probe : PhraseV9.Model -> String\nprobe model = PhraseV9.encode model "ffffffffffffffff"',
    'probe : Model.Tables\nprobe = { tokens = [], render = [] }',
    'probe : Model.Tables -> Model.Tables -> Model.Tables\nprobe (Model.Tables a) (Model.Tables b) = Model.Tables { a | render = b.render }',
  ]) {
    const bad = compile(body);
    assert.notEqual(bad.status, 0, body);
    assert.match(bad.stderr, /TYPE MISMATCH|does not expose|cannot find/i, body + '\n' + bad.stderr);
  }
  console.log('opaque buffer, phase, model and UInt64 compile-negative checks passed');
} finally {
  fs.rmSync(temp, { recursive: true, force: true });
}
