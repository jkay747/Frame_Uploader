// deno test --allow-env --allow-read supabase/functions/record-purchase/
// Apple's root can't sign test data, so these make a chain of the same shape and trust its root instead.
import * as x509 from "npm:@peculiar/x509@1.14.0";
import { CompactSign } from "npm:jose@6.1.0";
import { APPLE_ROOT, verifyTransaction } from "./verify.ts";

const BUNDLE = "com.kay2ventures.FrameUploader";
const alg = { name: "ECDSA", namedCurve: "P-256", hash: "SHA-256" };
/** Apple's root and authority use the longer kind. */
const longAlg = { name: "ECDSA", namedCurve: "P-384", hash: "SHA-384" };
const DAY = 86_400_000;
const now = Date.now();

const mark = (oid: string) => new x509.Extension(oid, false, new Uint8Array([5, 0]));

async function chain(options: { leafMark?: boolean; authorityMark?: boolean; notAfter?: Date } = {}) {
  const [rootKeys, authorityKeys, leafKeys] = await Promise.all(
    [longAlg, longAlg, alg].map((kind) => crypto.subtle.generateKey(kind, true, ["sign", "verify"]) as Promise<CryptoKeyPair>),
  );
  const dates = { notBefore: new Date(now - 30 * DAY), notAfter: options.notAfter ?? new Date(now + 30 * DAY), signingAlgorithm: longAlg };
  const root = await x509.X509CertificateGenerator.createSelfSigned({
    ...dates, serialNumber: "01", name: "CN=Root", keys: rootKeys, extensions: [new x509.BasicConstraintsExtension(true, 2, true)],
  });
  const authority = await x509.X509CertificateGenerator.create({
    ...dates, serialNumber: "02", subject: "CN=Authority", issuer: "CN=Root", publicKey: authorityKeys.publicKey, signingKey: rootKeys.privateKey,
    extensions: [new x509.BasicConstraintsExtension(true, 0, true), ...(options.authorityMark === false ? [] : [mark("1.2.840.113635.100.6.2.1")])],
  });
  const leaf = await x509.X509CertificateGenerator.create({
    ...dates, serialNumber: "03", subject: "CN=Leaf", issuer: "CN=Authority", publicKey: leafKeys.publicKey, signingKey: authorityKeys.privateKey,
    extensions: options.leafMark === false ? [] : [mark("1.2.840.113635.100.6.11.1")],
  });
  const digest = await crypto.subtle.digest("SHA-256", root.rawData);
  const fingerprint = [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
  return { x5c: [leaf, authority, root].map((c) => c.toString("base64")), key: leafKeys.privateKey, fingerprint };
}

const payload = {
  bundleId: BUNDLE, productId: `${BUNDLE}.pro`, originalTransactionId: "2000000123", transactionId: "2000000999",
  environment: "Sandbox", purchaseDate: now - DAY, originalPurchaseDate: now - 2 * DAY, signedDate: now,
  appAccountToken: "ABCDEF00-0000-4000-8000-000000000001",
};

function sign(body: unknown, x5c: string[], key: CryptoKey) {
  return new CompactSign(new TextEncoder().encode(JSON.stringify(body))).setProtectedHeader({ alg: "ES256", x5c }).sign(key);
}

function equal(actual: unknown, expected: unknown) {
  if (JSON.stringify(actual) !== JSON.stringify(expected)) throw new Error(`${JSON.stringify(actual)} is not ${JSON.stringify(expected)}`);
}

async function refused(work: Promise<unknown>, reason: string) {
  const message = await work.then(() => "accepted", (error) => error.message);
  equal(message, reason);
}

Deno.test("reads a properly signed transaction", async () => {
  const { x5c, key, fingerprint } = await chain();
  const got = await verifyTransaction(await sign(payload, x5c, key), BUNDLE, fingerprint);
  equal(got, {
    productID: `${BUNDLE}.pro`, transactionID: "2000000123", environment: "Sandbox", purchasedAt: new Date(now - 2 * DAY),
    expiresAt: null, revokedAt: null, signedAt: new Date(now), accountID: "abcdef00-0000-4000-8000-000000000001",
  });
});

Deno.test("reads when a yearly plan ends", async () => {
  const { x5c, key, fingerprint } = await chain();
  const got = await verifyTransaction(await sign({ ...payload, productId: `${BUNDLE}.cloud10`, expiresDate: now + 300 * DAY }, x5c, key), BUNDLE, fingerprint);
  equal([got.productID, got.expiresAt], [`${BUNDLE}.cloud10`, new Date(now + 300 * DAY)]);
});

Deno.test("sees a refund", async () => {
  const { x5c, key, fingerprint } = await chain();
  const got = await verifyTransaction(await sign({ ...payload, revocationDate: now - 5 }, x5c, key), BUNDLE, fingerprint);
  equal(got.revokedAt, new Date(now - 5));
});

Deno.test("still reads one signed before the certificates ran out", async () => {
  const { x5c, key, fingerprint } = await chain({ notAfter: new Date(now - DAY) });
  await verifyTransaction(await sign({ ...payload, signedDate: now - 3 * DAY }, x5c, key), BUNDLE, fingerprint);
  await refused(verifyTransaction(await sign(payload, x5c, key), BUNDLE, fingerprint), "The certificates don't belong together.");
});

Deno.test("refuses anyone else's root", async () => {
  const { x5c, key } = await chain();
  await refused(verifyTransaction(await sign(payload, x5c, key), BUNDLE, APPLE_ROOT), "Not signed by Apple.");
});

Deno.test("refuses the real root on top of a forged chain", async () => {
  const real = await chain();
  const forged = await chain();
  const mixed = [forged.x5c[0], forged.x5c[1], real.x5c[2]];
  await refused(verifyTransaction(await sign(payload, mixed, forged.key), BUNDLE, real.fingerprint), "The certificates don't belong together.");
  const leafOnly = [forged.x5c[0], real.x5c[1], real.x5c[2]];
  await refused(verifyTransaction(await sign(payload, leafOnly, forged.key), BUNDLE, real.fingerprint), "The certificates don't belong together.");
});

Deno.test("refuses a signature by another key, or a changed transaction", async () => {
  const { x5c, key, fingerprint } = await chain();
  await refused(verifyTransaction(await sign(payload, x5c, (await chain()).key), BUNDLE, fingerprint), "The transaction couldn't be read.");
  const parts = (await sign(payload, x5c, key)).split(".");
  parts[1] = btoa(JSON.stringify({ ...payload, productId: "x" })).replace(/=+$/, "").replace(/\+/g, "-").replace(/\//g, "_");
  await refused(verifyTransaction(parts.join("."), BUNDLE, fingerprint), "The transaction couldn't be read.");
});

Deno.test("refuses certificates Apple uses for something else", async () => {
  for (const options of [{ leafMark: false }, { authorityMark: false }]) {
    const { x5c, key, fingerprint } = await chain(options);
    await refused(verifyTransaction(await sign(payload, x5c, key), BUNDLE, fingerprint), "The wrong kind of certificate.");
  }
});

Deno.test("refuses other apps, Xcode purchases and nonsense", async () => {
  const { x5c, key, fingerprint } = await chain();
  await refused(verifyTransaction(await sign({ ...payload, bundleId: "com.other" }, x5c, key), BUNDLE, fingerprint), "A purchase from another app.");
  await refused(verifyTransaction(await sign({ ...payload, environment: "Xcode" }, x5c, key), BUNDLE, fingerprint), "Not an App Store purchase.");
  await refused(verifyTransaction("not.a.jws", BUNDLE, fingerprint), "The transaction couldn't be read.");
});
