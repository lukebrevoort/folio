import assert from 'node:assert/strict';
import test from 'node:test';
import {drainAndClose} from './drain.mjs';

test('close waits for writing, its follow-up image and the resulting refresh', async () => {
  const order = [];
  let images = Promise.resolve();
  let writing = Promise.resolve().then(() => {
    order.push('writing');
    images = images.then(async () => {
      await new Promise(resolve => setImmediate(resolve));
      order.push('image');
      writing = writing.then(() => order.push('refresh'));
    });
  });
  await drainAndClose(() => [writing, images], () => {
    order.push('detach');
    return {close: () => order.push('close')};
  });
  assert.deepEqual(order, ['writing','image','refresh','detach','close']);
});

test('a failed delivery cannot be mistaken for normal shutdown', async () => {
  for (const channel of [0,1]) {
    const tasks = [Promise.resolve(), Promise.resolve()];
    tasks[channel] = Promise.reject(new Error('delivery failed'));
    await assert.rejects(drainAndClose(() => tasks, () => assert.fail('early close')), /delivery failed/);
  }
});
