// Linux fixture transport only. Exact sends its own queries to app.ts and
// the module. No picker UI, rendering, navigation or ink is implemented here.
import { answer } from '../../../app.ts';
import { createInterface } from 'node:readline';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import assert from 'node:assert/strict';

const child = spawn(process.env.WRITER, [process.env.BOOK], { stdio: ['pipe', 'pipe', 'inherit'] });
const closed = once(child, 'close');
const replies = createInterface({ input: child.stdout })[Symbol.asyncIterator]();
const native = {
  available: true,
  watch(topic) { assert.equal(topic, 'writing'); },
  async later(request) {
    child.stdin.write(JSON.stringify(request) + '\n');
    const line = await replies.next();
    assert(!line.done, 'missing Swift reply');
    return JSON.parse(line.value).response;
  },
};
for await (const line of createInterface({ input: process.stdin })) {
  const [name, args] = JSON.parse(line);
  const reply = name === 'fixture' ? await native.later(args) : await answer(name, args, null, null, native);
  console.log(JSON.stringify(reply));
}
child.stdin.end();
assert.deepEqual(await closed, [0, null]);
