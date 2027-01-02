// Checks a transaction signed by the App Store (StoreKit 2's jwsRepresentation): the certificate chain must end
// at Apple's root, the certificates must be the ones Apple uses for this, and the signature must match.
import * as x509 from "npm:@peculiar/x509@1.14.0";
import { compactVerify, decodeProtectedHeader } from "npm:jose@6.1.0";

/** SHA-256 of Apple Root CA - G3. */
export const APPLE_ROOT = "63343abfb89a6a03ebb57e9b3f5fa7be7c4f5c756f3017b3a8c488c3653e9179";
/** Apple marks the certificate that signs App Store receipts, and the authority that issues it, with these. */
const SIGNING_MARK = "1.2.840.113635.100.6.11.1";
const AUTHORITY_MARK = "1.2.840.113635.100.6.2.1";

export interface Transaction {
  productID: string;
  transactionID: string;
  environment: "Production" | "Sandbox";
  purchasedAt: Date;
  /** When a yearly plan ends. Null for a one-time purchase. */
  expiresAt: Date | null;
  revokedAt: Date | null;
  signedAt: Date;
  /** The PixtureFrame account that was signed in when it was bought, if any. */
  accountID: string | null;
}

export class NotValid extends Error {}

function hex(buffer: ArrayBuffer): string {
  return [...new Uint8Array(buffer)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

function date(value: unknown): Date | null {
  return typeof value === "number" && Number.isFinite(value) && value > 0 ? new Date(value) : null;
}

export async function verifyTransaction(jws: string, bundleID: string, root = APPLE_ROOT): Promise<Transaction> {
  let payload: Record<string, unknown>;
  try {
    const header = decodeProtectedHeader(jws);
    if (header.alg !== "ES256" || header.x5c?.length !== 3) throw new NotValid("Not an App Store signature.");
    const [leaf, authority, top] = header.x5c.map((text) => new x509.X509Certificate(text));

    if (hex(await crypto.subtle.digest("SHA-256", top.rawData)) !== root) throw new NotValid("Not signed by Apple.");
    if (!authority.getExtension(AUTHORITY_MARK) || !leaf.getExtension(SIGNING_MARK)) throw new NotValid("The wrong kind of certificate.");
    if (!authority.getExtension(x509.BasicConstraintsExtension)?.ca) throw new NotValid("The wrong kind of certificate.");
    if (leaf.issuer !== authority.subject || authority.issuer !== top.subject) throw new NotValid("The certificates don't belong together.");

    // The signature first; then the dates, as of when it was signed, since the certificates are renewed now and then.
    const verified = await compactVerify(jws, await leaf.publicKey.export(), { algorithms: ["ES256"] });
    payload = JSON.parse(new TextDecoder().decode(verified.payload));
    const signed = date(payload.signedDate);
    if (!signed) throw new NotValid("The transaction has no date.");
    for (const [certificate, issuer] of [[leaf, authority], [authority, top], [top, top]] as const) {
      if (!(await certificate.verify({ publicKey: issuer.publicKey, date: signed }))) throw new NotValid("The certificates don't belong together.");
    }
  } catch (error) {
    if (error instanceof NotValid) throw error;
    throw new NotValid("The transaction couldn't be read.");
  }

  const { productId, originalTransactionId, environment } = payload;
  const purchasedAt = date(payload.originalPurchaseDate) ?? date(payload.purchaseDate);
  if (payload.bundleId !== bundleID) throw new NotValid("A purchase from another app.");
  // Xcode signs its pretend purchases itself, so they never get this far.
  if (environment !== "Production" && environment !== "Sandbox") throw new NotValid("Not an App Store purchase.");
  if (typeof productId !== "string" || typeof originalTransactionId !== "string" || !purchasedAt) throw new NotValid("The transaction is incomplete.");
  return {
    productID: productId,
    transactionID: originalTransactionId,
    environment,
    purchasedAt,
    expiresAt: date(payload.expiresDate),
    revokedAt: date(payload.revocationDate),
    signedAt: date(payload.signedDate)!,
    accountID: typeof payload.appAccountToken === "string" ? payload.appAccountToken.toLowerCase() : null,
  };
}
