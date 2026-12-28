import type { NativeModule, Result } from '../app.contract.d.ts';
import { uuid } from '../lasso.ts';

// Register this source only when the writer owns filing. No optimistic
// renames or folder changes. Exact refreshes the shelf from the writer.
export async function fileNotebook(
  args: readonly string[], _store: unknown, _storage: unknown, native?: NativeModule | null,
): Promise<Result<'write'>> {
  const [visit, book, page, folder, title, destination, value] = args;
  const folderEdit = destination === 'createFolder' || destination === 'renameFolder';
  const move = destination === 'moveFolder';
  const trash = destination === 'trashNotebook' || destination === 'trashFolder';
  const restore = destination === 'restoreNotebook' || destination === 'restoreFolder';
  const standalone = trash || restore || folderEdit || destination === 'createNotebook';
  const refused = {ok: false, error: trash ? 'Couldn’t move this item to Trash.' :
    move ? 'Couldn’t move this folder. Check the destination and try again.' :
    restore ? 'Couldn’t restore this item. Check the name and folder.' :
    destination === 'createNotebook' ?
    'Couldn’t create this notebook. Check the name and try again.' : folderEdit ? 'Couldn’t save this folder. Check the name and try again.' : 'Couldn’t file this notebook. Check the name and folder.'};
  if (!native?.available || args.length !== 7 || !args.every(v => typeof v === 'string') ||
      !uuid(visit) || !title.trim()) return refused;
  if (move) {
    if (book !== '' || page !== '' || !uuid(folder) ||
        (value !== '' && (!uuid(value) || value.toLowerCase() === folder.toLowerCase()))) return refused;
  } else if (standalone) {
    if (book !== '' || page !== '' || value !== '' ||
        (trash || restore || destination === 'renameFolder' ? !uuid(folder) : folder !== '')) return refused;
  } else if (!uuid(book) || !uuid(page) || (folder !== '' && !uuid(folder)) ||
      !(destination === 'root' && value === '' ||
        destination === 'folder' && uuid(value) || destination === 'new' && value.trim())) return refused;

  const request = move ? {op: 'fileNotebook', visit, folder, title, destination, value} :
    standalone ? {op: 'fileNotebook', visit, folder, title, destination} :
    {op: 'fileNotebook', visit, book, page, folder, title, destination, value};
  try {
    const reply = await native.later({...request});
    if (reply.ok === false) return refused;
    const receipt = reply.receipt;
    if (reply.ok === true && reply.error === '' && typeof reply.nextVisit === 'string' &&
        uuid(reply.nextVisit) && reply.nextVisit.toLowerCase() !== visit.toLowerCase() &&
        receipt && typeof receipt === 'object' && !Array.isArray(receipt) &&
        Object.keys(receipt).length === Object.keys(request).length &&
        Object.entries(request).every(([k,v]) => Object.hasOwn(receipt,k) &&
          (receipt as Record<string,unknown>)[k] === v)) return {ok: true, error: ''};
  } catch {
    // A lost reply says nothing about whether publication completed.
  }
  return {ok:false, error:'Check the Library before trying again. The change couldn’t be confirmed.'};
}
