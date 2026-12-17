# pixtureframe.com setup

The site is plain HTML in `site/` (no build step). It's hosted on Cloudflare Pages, DNS moves from Porkbun to Cloudflare, and Resend sends email from `pixtureframe.com`.

## 1. Cloudflare account and DNS

1. Sign up at https://dash.cloudflare.com/sign-up (the Free plan is enough).
2. **Add a domain** → `pixtureframe.com` → Free plan. Cloudflare imports Porkbun's existing records; delete any Porkbun parking records (A/ALIAS/CNAME on `@` or `www` pointing to Porkbun) so Pages can take over.
3. Cloudflare shows two nameservers (like `xxx.ns.cloudflare.com`). Copy them.
4. Porkbun → **Domain Management** → `pixtureframe.com` → **Details** → **Authoritative Nameservers** → **Edit**. Replace Porkbun's nameservers with Cloudflare's two and save.
5. Wait for Cloudflare's email saying the domain is active (minutes to a few hours).

## 2. Cloudflare Pages site

1. Cloudflare → **Workers & Pages** → **Create** → **Pages** → **Connect to Git**.
2. Authorize GitHub and allow the `jkay747/frame_uploader` repository.
3. Settings:
   - Project name: `pixtureframe`
   - Production branch: `frame-uploader`
   - Framework preset: **None**
   - Build command: leave empty (type `exit 0` if it insists)
   - Build output directory: `site`
4. **Save and Deploy**. The site appears at `pixtureframe.pages.dev`.
5. In the project → **Custom domains** → **Set up a custom domain** → `pixtureframe.com`, then again for `www.pixtureframe.com`. Cloudflare adds the DNS records itself.

Every push to `frame-uploader` that changes the site redeploys it. Other branches get preview URLs.

## 3. Resend sending domain

1. Sign up at https://resend.com/signup.
2. **Domains** → **Add Domain** → `pixtureframe.com` (region: North Virginia, `us-east-1`, is fine).
3. Click **Sign in to Cloudflare** and authorize. Resend adds its records to Cloudflare for you:
   - `CNAME send` → `send.forge.rmta.net` (DNS only)
   - `CNAME rsend` → `rsend.forge.rmta.net` (DNS only)
   - `TXT resend._domainkey` → the DKIM key
   - `TXT _dmarc` → `v=DMARC1; p=none;`
   (If you add them by hand, copy the exact values from Resend's domain page.)
4. Optional but recommended, in Cloudflare DNS add `TXT _dmarc` → `v=DMARC1; p=none;`.
5. Click **Verify DNS Records** in Resend. It's usually a few minutes, at most 72 hours.
6. **API Keys** → **Create API Key** (Sending access, domain `pixtureframe.com`). Save it in a password manager; it's shown once.

Party mode emails then send from an address such as `party@pixtureframe.com`:
- Supabase function secrets: `RESEND_API_KEY` = the key, `FROM_EMAIL` = `PixtureFrame <party@pixtureframe.com>`.
- Supabase Auth → SMTP: host `smtp.resend.com`, port `465`, user `resend`, password = the API key, sender `party@pixtureframe.com`.

## 4. Receiving mail at the domain (optional)

Moving DNS to Cloudflare turns off Porkbun's email forwarding. To get mail at, say, `hello@pixtureframe.com`, use Cloudflare → `pixtureframe.com` → **Email** → **Email Routing** and forward it to your inbox. This doesn't conflict with Resend, which only uses the `send` subdomain.

## 5. Sign-in emails (Supabase Auth)

The Mac app and the party page sign in with the 6-digit code in the email. The email also has a link; without these settings it points at `localhost`, which fails on a phone.

1. Supabase → **Authentication** → **URL Configuration**:
   - **Site URL**: `https://pixtureframe.com/signin/`
   - **Redirect URLs**: add `https://pixtureframe.com/**`
2. Supabase → **Authentication** → **Emails** → **Magic Link** (the template the code emails use). Put the code first, for example:
   - Subject: `Your PixtureFrame code: {{ .Token }}`
   - Body:
     ```html
     <h2>Your PixtureFrame code</h2>
     <p style="font-size:28px;font-weight:700;letter-spacing:4px">{{ .Token }}</p>
     <p>Type this code into PixtureFrame on your Mac, or on the party page. It works once, for a short time.</p>
     <p style="color:#888">Signing up as a party guest on this device? You can <a href="{{ .ConfirmationURL }}">tap here instead</a>.</p>
     ```

`https://pixtureframe.com/signin/` is where a tapped link lands when it isn't for a party guest: it tells the host to type the code into the Mac app instead and can email a new code.
