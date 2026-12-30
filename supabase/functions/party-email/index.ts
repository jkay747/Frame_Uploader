// Emails every guest who asked for it a link to the party photos: a web gallery, and a link that opens the
// party in PixtureFrame on a Mac. Called by the host's PixtureFrame Mac app. It carries the photos the guest
// asked for and nothing that promotes the app, and every email has a link that stops them.
//
// Secret: RESEND_API_KEY. Optional overrides: FROM_EMAIL (default party@pixtureframe.com, verified
// in Resend), GALLERY_BASE_URL (default https://pixtureframe.com/party/).
import { createClient } from "npm:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });
}

function escape(text: string) {
  return text.replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c]!);
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "POST only" }, 405);

  const url = Deno.env.get("SUPABASE_URL")!;
  const anon = Deno.env.get("SUPABASE_ANON_KEY")!;
  const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const resendKey = Deno.env.get("RESEND_API_KEY");
  const from = Deno.env.get("FROM_EMAIL") ?? "PixtureFrame <party@pixtureframe.com>";
  const galleryBase = Deno.env.get("GALLERY_BASE_URL") ?? "https://pixtureframe.com/party/";
  if (!resendKey) return json({ error: "Email isn't set up yet (RESEND_API_KEY)." }, 500);

  const { party_id, message } = await req.json().catch(() => ({}));
  if (!party_id) return json({ error: "party_id is required" }, 400);

  // Act as the caller to check they host this party.
  const asUser = createClient(url, anon, { global: { headers: { Authorization: req.headers.get("Authorization") ?? "" } } });
  const { data: { user } } = await asUser.auth.getUser();
  const { data: party } = await asUser.from("parties").select("code, name, host_id").eq("id", party_id).maybeSingle();
  if (!user || !party || party.host_id !== user.id) return json({ error: "Only the host can email the guests." }, 403);

  const admin = createClient(url, service);
  const { data: guests } = await admin.from("party_guests").select("email, email_token").eq("party_id", party_id).eq("wants_link", true);
  const recipients = (guests ?? []).filter((g) => g.email.includes("@"));
  if (!party || recipients.length === 0) return json({ sent: 0 });

  const gallery = `${galleryBase}?p=${party.code}&view=gallery`;
  const openInApp = `pixtureframe://party/${party.code}`;
  const note = typeof message === "string" && message.trim() ? `<p>${escape(message.trim())}</p>` : "";
  const html = (stop: string) => `
    <p>Thanks for coming to ${escape(party.name)}! Here are everyone's photos.</p>
    ${note}
    <p><a href="${gallery}">See the party photos</a></p>
    <p>If you have PixtureFrame on your Mac, you can <a href="${openInApp}">open the party there</a>.</p>
    <p style="color:#888">PixtureFrame sent this for the party's host, because you asked for the link when you signed up.
    <a href="${stop}" style="color:#888">Stop emails about this party</a></p>`;

  let sent = 0;
  const failures: string[] = [];
  // One email per guest, so nobody sees anyone else's address.
  for (const { email: to, email_token } of recipients) {
    const stop = `${galleryBase}?stop=${email_token}`;
    const res = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: { Authorization: `Bearer ${resendKey}`, "Content-Type": "application/json" },
      body: JSON.stringify({ from, to, subject: `Photos from ${party.name}`, html: html(stop), headers: { "List-Unsubscribe": `<${stop}>` } }),
    });
    if (res.ok) sent++;
    else failures.push(`${to}: ${res.status}`);
  }
  return json({ sent, failed: failures.length });
});
