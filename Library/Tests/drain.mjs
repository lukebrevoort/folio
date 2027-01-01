// A writing notification may itself enqueue a refresh or thumbnail update.
// Detach synchronously at the first stable pair, before starting page.close().
export async function drainAndClose(pending, detach) {
  for (;;) {
    const [writing, images] = pending();
    await Promise.all([writing, images]);
    const [nextWriting, nextImages] = pending();
    if (writing === nextWriting && images === nextImages) break;
  }
  await detach().close();
}
