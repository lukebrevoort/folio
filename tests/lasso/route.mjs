// The runner has no Apple host on Linux. Feed the real app.ts answer and
// its exact envelopes to the writer host double over this test-only pipe.
import { answer } from '../../app.ts';
import { createInterface } from 'node:readline';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import assert from 'node:assert/strict';

const ink = spawn(process.argv[2], ['entry', process.argv[3]], { stdio: ['pipe', 'pipe', 'inherit'] });
const closed = once(ink, 'close');
const replies = createInterface({ input: ink.stdout })[Symbol.asyncIterator]();
let watched = false;
const native = {
  available: true,
  watch(topic) { watched = topic === 'writing'; },
  async later(request) {
    ink.stdin.write(JSON.stringify(request) + '\n');
    const result = await replies.next();
    assert(!result.done, 'missing writer reply');
    return JSON.parse(result.value);
  },
};

for await (const line of createInterface({ input: process.stdin })) {
  const [source, args] = JSON.parse(line);
  watched = false;
  let reply;
  if (source === 'bind') {
    reply = await native.later({ test: 'bind', props: JSON.parse(args[0]), width: args[1], height: args[2] });
  } else if (source === 'check') {
    reply = await native.later({ test: 'check' });
  } else {
    reply = await answer(source, args, null, null, native);
    if (source === 'writingState') assert(watched, 'writer updates were not observed');
  }
  console.log(JSON.stringify(reply));
}
ink.stdin.end();
const [status, signal] = await closed;
assert.equal(status, 0, `writer exited with ${signal ?? status}`);
