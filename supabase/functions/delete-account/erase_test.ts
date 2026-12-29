// deno test supabase/functions/delete-account/
import { AccountFile, eraseAccount, Service } from "./erase.ts";

function assert(condition: boolean, message: string) {
  if (!condition) throw new Error(message);
}

function fake(count: number, options: { stuck?: boolean; lateFile?: boolean } = {}) {
  let files: AccountFile[] = Array.from({ length: count }, (_, i) => ({ bucket: i % 2 ? "hub-photos" : "party-photos", path: `a/${i}` }));
  const state = { userDeleted: false, filesWhenUserWent: -1, left: () => files.length };
  const service: Service = {
    files: () => Promise.resolve(files.slice(0, 500)),
    remove(bucket, paths) {
      if (options.stuck) return Promise.resolve(0);
      files = files.filter((file) => file.bucket !== bucket || !paths.includes(file.path));
      return Promise.resolve(paths.length);
    },
    deleteUser() {
      state.userDeleted = true;
      state.filesWhenUserWent = files.length;
      if (options.lateFile) files.push({ bucket: "frame-feeds", path: "a/current.jpg" });
      return Promise.resolve();
    },
  };
  return { service, state };
}

Deno.test("deletes every file, then the account", async () => {
  const { service, state } = fake(1201);
  assert(await eraseAccount(service, () => true), "should finish");
  assert(state.userDeleted && state.filesWhenUserWent === 0, "files go before the account");
});

Deno.test("an account without files", async () => {
  const { service, state } = fake(0);
  assert(await eraseAccount(service, () => true) && state.userDeleted, "should delete the account");
});

Deno.test("keeps the account while there are files left, and goes on when asked again", async () => {
  const { service, state } = fake(1201);
  let turns = 1;
  assert(!(await eraseAccount(service, () => turns-- > 0)), "should ask to be called again");
  assert(!state.userDeleted && state.left() === 701, "one batch went, the account stayed");
  assert(await eraseAccount(service, () => true) && state.userDeleted, "should finish the second time");
});

Deno.test("keeps the account when files can't be deleted", async () => {
  const { service, state } = fake(3, { stuck: true });
  let failed = false;
  await eraseAccount(service, () => true).catch(() => failed = true);
  assert(failed && !state.userDeleted, "should fail and keep the account");
});

Deno.test("removes a file added at the last moment", async () => {
  const { service, state } = fake(2, { lateFile: true });
  assert(await eraseAccount(service, () => true) && state.left() === 0, "nothing should be left");
});
