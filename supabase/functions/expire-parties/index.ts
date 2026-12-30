// Deletes parties 12 months after their last photo, with every photo in them, and any photo left behind by a
// party that's gone. The database runs this every night (20261231000100_expire_parties_daily.sql).
//
// Deploy without the JWT check (--no-verify-jwt). It takes no input, and what it deletes is decided by the
// database, so calling it does nothing that the nightly run wouldn't.
import { createClient } from "npm:@supabase/supabase-js@2";
import { eraseAccount } from "../delete-account/erase.ts";

const BUDGET_MS = 50_000;

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "POST only" }, 405);
  const started = Date.now();
  const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  try {
    // The same order as deleting an account: files first, then the rows, then anything added in between.
    // What doesn't fit in this run goes in the next one.
    const finished = await eraseAccount({
      async files() {
        const { data, error } = await admin.rpc("expired_party_files");
        if (error) throw error;
        return data;
      },
      async remove(bucket, paths) {
        const { data, error } = await admin.storage.from(bucket).remove(paths);
        if (error) throw error;
        return data.length;
      },
      async deleteUser() {
        const { data, error } = await admin.rpc("delete_expired_parties");
        if (error) throw error;
        if (data) console.log(`Deleted ${data} parties that were over`);
      },
    }, () => Date.now() - started < BUDGET_MS);
    return json({ finished });
  } catch (error) {
    console.error("Couldn't delete the parties that are over", error);
    return json({ error: "The parties couldn't be deleted." }, 500);
  }
});
