// Records the signed-in account's App Store purchases. Called by the PixtureFrame Mac app after a purchase, a
// refund or signing in, with the transactions as the App Store signed them:
//   { "transactions": ["<jws>", ...] }
// A purchase belongs to the account that was signed in when it was bought, or else the first one to record it.
// Once that account has been deleted, the next one to record it gets it.
import { createClient } from "npm:@supabase/supabase-js@2";
import { NotValid, verifyTransaction } from "./verify.ts";

const BUNDLE_ID = "com.kay2ventures.FrameUploader";
const PRODUCT = /^com\.kay2ventures\.FrameUploader\.(pro|location[1-5]|cloud(5|10|20))$/;

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "POST only" }, 405);
  const url = Deno.env.get("SUPABASE_URL")!;

  const asUser = createClient(url, Deno.env.get("SUPABASE_ANON_KEY")!, {
    global: { headers: { Authorization: req.headers.get("Authorization") ?? "" } },
  });
  const { data: { user } } = await asUser.auth.getUser();
  if (!user) return json({ error: "Sign in to your PixtureFrame account first." }, 401);

  const { transactions } = await req.json().catch(() => ({}));
  if (!Array.isArray(transactions) || transactions.length > 50 || transactions.some((t) => typeof t !== "string" || t.length > 20_000)) {
    return json({ error: "transactions must be a list of up to 50 signed transactions" }, 400);
  }

  const admin = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  const results: { product?: string; result: "recorded" | "other_account" | "not_valid" }[] = [];
  for (const jws of transactions) {
    let bought;
    try {
      bought = await verifyTransaction(jws, BUNDLE_ID);
      if (!PRODUCT.test(bought.productID)) throw new NotValid("An unknown product.");
    } catch (error) {
      if (!(error instanceof NotValid)) throw error;
      console.warn(`Not recorded: ${error.message}`);
      results.push({ result: "not_valid" });
      continue;
    }
    if (bought.accountID && bought.accountID !== user.id.toLowerCase()) {
      const { error } = await admin.auth.admin.getUserById(bought.accountID);
      if (error?.code !== "user_not_found") {
        results.push({ product: bought.productID, result: "other_account" });
        continue;
      }
    }

    const key = { store: "app_store", environment: bought.environment, transaction_id: bought.transactionID };
    const state = {
      // Changes with the plan: Apple keeps the original transaction ID.
      product_id: bought.productID,
      expires_at: bought.expiresAt?.toISOString() ?? null,
      revoked_at: bought.revokedAt?.toISOString() ?? null,
      signed_at: bought.signedAt.toISOString(),
    };
    const added = await admin.from("purchases").upsert(
      { ...key, ...state, user_id: user.id, purchased_at: bought.purchasedAt.toISOString() },
      { onConflict: "store,environment,transaction_id", ignoreDuplicates: true },
    );
    // Known already: a renewal, a change of plan, a refund, or a refund undone, since then.
    const updated = await admin.from("purchases").update(state).match({ ...key, user_id: user.id }).lt("signed_at", state.signed_at);
    const { data: row, error } = await admin.from("purchases").select("user_id").match(key).maybeSingle();
    if (added.error || updated.error || error || !row) {
      console.error("Couldn't record a purchase", added.error ?? updated.error ?? error);
      return json({ error: "The purchase couldn't be recorded. Try again later." }, 500);
    }
    results.push({ product: bought.productID, result: row.user_id === user.id ? "recorded" : "other_account" });
  }
  return json({ results });
});
