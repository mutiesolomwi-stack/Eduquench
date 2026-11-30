import { createCipheriv, createDecipheriv, randomBytes } from "node:crypto";

/** AES-256-GCM for secrets we must be able to read back (the Google refresh token). Format: v1.iv.tag.ciphertext (base64url).
 *  The key is 32 random bytes, base64 encoded, from the TOKEN_ENC_KEY environment variable. `aad` binds the value to its owner. */
export function keyFromEnv(b64: string | undefined): Buffer {
  const k = Buffer.from(b64 ?? "", "base64");
  if (k.length !== 32) throw new Error("TOKEN_ENC_KEY must be 32 random bytes, base64 encoded");
  return k;
}
export function seal(plain: string, key: Buffer, aad: string): string {
  const iv = randomBytes(12), c = createCipheriv("aes-256-gcm", key, iv);
  c.setAAD(Buffer.from(aad));
  const ct = Buffer.concat([c.update(plain, "utf8"), c.final()]);
  return ["v1", iv.toString("base64url"), c.getAuthTag().toString("base64url"), ct.toString("base64url")].join(".");
}
/** Throws if the value was altered, the key is wrong, or it belongs to a different owner. */
export function open(sealed: string, key: Buffer, aad: string): string {
  const [v, iv, tag, ct] = sealed.split(".");
  if (v !== "v1" || !iv || !tag || !ct) throw new Error("unrecognised sealed value");
  const d = createDecipheriv("aes-256-gcm", key, Buffer.from(iv, "base64url"));
  d.setAAD(Buffer.from(aad)); d.setAuthTag(Buffer.from(tag, "base64url"));
  return Buffer.concat([d.update(Buffer.from(ct, "base64url")), d.final()]).toString("utf8");
}
