// Deletes the signed-in PixtureFrame account and everything stored with it. Called by the PixtureFrame Mac app
// (Settings, Account). Answers { "deleted": true }, or { "deleted": false } when there were too many files for one
// request: call it again to go on.
import { createClient } from "npm:@supabase/supabase-js@2";
import { eraseAccount } from "./erase.ts";

/** Well inside the app's 60 second limit for a request. */
const BUDGET_MS = 30_000;

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "POST only" }, 405);
  const started = Date.now();
  const url = Deno.env.get("SUPABASE_URL")!;

  const asUser = createClient(url, Deno.env.get("SUPABASE_ANON_KEY")!, {
    global: { headers: { Authorization: req.headers.get("Authorization") ?? "" } },
  });
  const { data: { user }, error: signInError } = await asUser.auth.getUser();
  // Deleted by an earlier request whose answer never arrived.
  if (signInError?.code === "user_not_found") return json({ deleted: true });
  if (!user) return json({ error: "Sign in to your PixtureFrame account first." }, 401);

  const admin = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  try {
    const { data: parties, error } = await admin.from("parties").select("id").eq("host_id", user.id);
    if (error) throw error;
    const hosted = parties.map((party) => party.id);

    const deleted = await eraseAccount({
      async files() {
        const { data, error } = await admin.rpc("account_files", { account: user.id, hosted });
        if (error) throw error;
        return data;
      },
      async remove(bucket, paths) {
        const { data, error } = await admin.storage.from(bucket).remove(paths);
        if (error) throw error;
        return data.length;
      },
      async deleteUser() {
        const { error } = await admin.auth.admin.deleteUser(user.id);
        if (error && error.code !== "user_not_found") throw error;
      },
    }, () => Date.now() - started < BUDGET_MS);
    return json({ deleted });
  } catch (error) {
    console.error("Couldn't delete an account", error);
    return json({ error: "The account couldn't be deleted. Try again later." }, 500);
  }
});
