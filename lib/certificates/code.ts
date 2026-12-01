import { randomInt } from "node:crypto";

const ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"; // no 0/O/1/I; matches the database check
/** 12 random characters (60 bits). The code is public by design: it is printed on the certificate. */
export const newCertCode = (): string => Array.from({ length: 12 }, () => ALPHABET[randomInt(ALPHABET.length)]).join("");
export const isCertCode = (v: string): boolean => /^[A-HJ-NP-Z2-9]{12}$/.test(v);
/** Accepts what people type or paste: spaces, dashes and lower case are ignored. */
export const cleanCertCode = (v: string): string => v.toUpperCase().replace(/[\s-]+/g, "");
