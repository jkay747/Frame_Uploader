// The order an account is deleted in, apart from Supabase so it can be tested. expire-parties uses it too.

export interface AccountFile {
  bucket: string;
  path: string;
}

export interface Service {
  /** Some of the files that still go with the account; none when they're all gone. */
  files(): Promise<AccountFile[]>;
  /** Deletes files from one bucket and returns how many went. */
  remove(bucket: string, paths: string[]): Promise<number>;
  /** Deletes the account and, with it, every row that belongs to it. */
  deleteUser(): Promise<void>;
}

/** Deletes the account's files. Returns false if time ran out before they were all gone. */
async function removeFiles(service: Service, hasTime: () => boolean): Promise<boolean> {
  while (true) {
    const files = await service.files();
    if (files.length === 0) return true;
    if (!hasTime()) return false;
    const buckets = new Map<string, string[]>();
    for (const { bucket, path } of files) buckets.set(bucket, [...(buckets.get(bucket) ?? []), path]);
    let removed = 0;
    for (const [bucket, paths] of buckets) removed += await service.remove(bucket, paths);
    // Otherwise the same files would come back for ever.
    if (removed === 0) throw new Error(`None of ${files.length} files could be deleted`);
  }
}

/**
 * Files first: if that fails, the account is still there and the person can try again. Were it the other way
 * round, a public web feed could be left behind that nobody can take down.
 * Returns false if there's more to do; ask again to go on from there.
 */
export async function eraseAccount(service: Service, hasTime: () => boolean): Promise<boolean> {
  if (!(await removeFiles(service, hasTime))) return false;
  await service.deleteUser();
  try {
    // Anything another Mac or a guest added in the last moment.
    if (!(await removeFiles(service, hasTime))) console.error("Files were left after deleting an account");
  } catch (error) {
    // The account is gone, so this mustn't look like a failure.
    console.error("Files were left after deleting an account", error);
  }
  return true;
}
