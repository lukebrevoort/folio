import assert from 'node:assert/strict';
import { test } from 'node:test';
import { answer } from '../../../app.ts';

const visit = '00112233-4455-4677-8899-AABBCCDDEEFF';
const run = (args, native) => answer('importPDF', args, null, null, native);

test('Files receives only one current Library visit, never a URL or document bytes', async () => {
  const sent = [];
  const host = {available: true, later: value => { sent.push(value); return {ok:true, error:''}; }};
  for (const args of [[], [''], ['old'], [visit, 'Lecture.pdf'], [{visit}]]) {
    assert.equal((await run(args, host)).ok, false);
  }
  assert.equal((await run([visit], null)).ok, false);
  assert.deepEqual(await run([visit], host), {ok:true, error:''});
  assert.deepEqual(sent, [{op:'importPDF', visit}]);
});

test('picker or registration error must not become success or reveal provider details', async () => {
  for (const later of [() => { throw Error('provider-path'); }, () => null, () => ({ok:true}),
                       () => ({ok:false, error:'provider-path'}), () => ({ok:'true', error:''})]) {
    const reply = await run([visit], {available:true, later});
    assert.equal(reply.ok, false);
    assert.ok(reply.error.includes('PDF') && !reply.error.includes('provider-path'));
  }
});
