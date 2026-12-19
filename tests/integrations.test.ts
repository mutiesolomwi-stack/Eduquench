import test from "node:test";
import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { sendSmsAt, atUrl } from "../lib/sms/africastalking.ts";
import { newOtp, hashOtp, cleanOtp, otpMessage } from "../lib/phone/otp.ts";
import { parseStudentCsv, parseCsv, MAX_IMPORT_ROWS } from "../lib/import/students-csv.ts";
import { seal, open, keyFromEnv } from "../lib/crypto-box.ts";
import { signState, verifyState, authUrl, exchangeCode, accessToken, createMeet, ReconnectRequired, type Fetch } from "../lib/google/meet.ts";
import { broadcastBody, sendBroadcast, studentTopic, sessionTopic } from "../lib/realtime/topics.ts";

const reply = (status: number, body: unknown) => async () => ({ status, ok: status >= 200 && status < 300, json: async () => body });
const at = { username: "sandbox", apiKey: "k" };
const recip = (statusCode: number, status = "x") => ({ SMSMessageData: { Recipients: [{ statusCode, status }] } });

// ---------- SMS ----------
test("sms: success codes 100/101/102", async () => {
  for (const c of [100, 101, 102]) assert.deepEqual(await sendSmsAt(at, "+254712345678", "hi", reply(201, recip(c))), { ok: true });
});
test("sms: request shape and sandbox host", async () => {
  let seen: { url: string; init: { headers: Record<string, string>; body: string } } | undefined;
  await sendSmsAt({ ...at, sandbox: true, senderId: "EDUQ" }, "+254712345678", "hello there", async (url, init) => { seen = { url, init }; return { status: 201, ok: true, json: async () => recip(101) }; });
  assert.equal(seen!.url, atUrl(true)); assert.match(seen!.url, /sandbox/);
  assert.equal(seen!.init.headers.apiKey, "k");
  const p = new URLSearchParams(seen!.init.body);
  assert.equal(p.get("to"), "+254712345678"); assert.equal(p.get("username"), "sandbox"); assert.equal(p.get("from"), "EDUQ"); assert.equal(p.get("message"), "hello there");
});
test("sms: bad numbers and blacklisted recipients are permanent, balance and gateway errors retry", async () => {
  assert.equal((await sendSmsAt(at, "0712345678", "x", reply(201, recip(101)))).ok, false);
  const bad = await sendSmsAt(at, "+254712345678", "x", reply(201, recip(403, "InvalidPhoneNumber")));
  assert.equal(bad.ok === false && bad.permanent, true);
  const bl = await sendSmsAt(at, "+254712345678", "x", reply(201, recip(406)));
  assert.equal(bl.ok === false && bl.permanent, true);
  const bal = await sendSmsAt(at, "+254712345678", "x", reply(201, recip(405, "InsufficientBalance")));
  assert.equal(bal.ok === false && bal.permanent, false);
  const gw = await sendSmsAt(at, "+254712345678", "x", reply(201, recip(502)));
  assert.equal(gw.ok === false && gw.permanent, false);
});
test("sms: HTTP failures", async () => {
  const unauth = await sendSmsAt(at, "+254712345678", "x", reply(401, {}));
  assert.equal(unauth.ok === false && unauth.permanent, false);
  const rate = await sendSmsAt(at, "+254712345678", "x", reply(429, {}));
  assert.equal(rate.ok === false && rate.permanent, false);
  const srv = await sendSmsAt(at, "+254712345678", "x", reply(503, {}));
  assert.equal(srv.ok === false && srv.permanent, false);
  const empty = await sendSmsAt(at, "+254712345678", "x", reply(201, { SMSMessageData: { Recipients: [] } }));
  assert.equal(empty.ok, false);
  const net = await sendSmsAt(at, "+254712345678", "x", async () => { throw new Error("down"); });
  assert.equal(net.ok === false && net.permanent, false);
});

// ---------- OTP ----------
test("otp: six digits, zero padded, hashes are per user and per code", () => {
  for (let i = 0; i < 200; i++) assert.match(newOtp(), /^[0-9]{6}$/);
  const a = hashOtp("u1", "123456", "pep"), b = hashOtp("u2", "123456", "pep"), c = hashOtp("u1", "123457", "pep"), d = hashOtp("u1", "123456", "other");
  assert.notDeepEqual(a, b); assert.notDeepEqual(a, c); assert.notDeepEqual(a, d); assert.deepEqual(a, hashOtp("u1", "123456", "pep"));
  assert.match(otpMessage("123456"), /123456/);
});
test("otp: input cleaning", () => {
  assert.equal(cleanOtp(" 123 456 "), "123456"); assert.equal(cleanOtp("123-456"), "123456");
  assert.equal(cleanOtp("12345"), null); assert.equal(cleanOtp("12345a"), null); assert.equal(cleanOtp("1234567"), null);
});

// ---------- CSV import ----------
test("csv: parses quoted fields, semicolons, BOM and CRLF", () => {
  assert.deepEqual(parseCsv('﻿a,b\r\n"x, y","he said ""hi"""\r\n'), [["a", "b"], ["x, y", 'he said "hi"']]);
  assert.deepEqual(parseCsv("a;b\n1;2\n"), [["a", "b"], ["1", "2"]]);
});
test("csv import: valid rows are normalised", () => {
  const r = parseStudentCsv("Name,Email,Phone\nAmina Otieno,Amina@X.com,0712 345 678\nJoy Wanjiku,,+254 722 000 111\n");
  assert.deepEqual(r.errors, []);
  assert.deepEqual(r.rows.map((x) => [x.name, x.email, x.phone]), [["Amina Otieno", "amina@x.com", "+254712345678"], ["Joy Wanjiku", null, "+254722000111"]]);
});
test("csv import: header aliases and column order do not matter", () => {
  const r = parseStudentCsv("Mobile,Full Name\n0712345678,Peter Kamau\n");
  assert.equal(r.rows.length, 1); assert.equal(r.rows[0].name, "Peter Kamau");
});
test("csv import: each bad line gets a plain message, good lines still import", () => {
  const r = parseStudentCsv("name,email,phone\nOk One,ok@x.com,\n,none@x.com,\nNo Contact,,\nBad Mail,nope,\nBad Phone,,0612345678\n");
  assert.deepEqual(r.rows.map((x) => x.name), ["Ok One"]);
  assert.deepEqual(r.errors.map((e) => e.line), [3, 4, 5, 6]);
  assert.match(r.errors[1].message, /needs an email or a phone/);
});
test("csv import: duplicates by email or phone are dropped and counted", () => {
  const r = parseStudentCsv("name,email,phone\nA One,a@x.com,0712345678\nA Again,A@X.com,\nB Two,,0712345678\nC Three,c@x.com,\n");
  assert.equal(r.rows.length, 2); assert.equal(r.duplicates, 2);
});
test("csv import: header problems and limits", () => {
  assert.equal(parseStudentCsv("foo,bar\n1,2\n").errors[0].line, 1);
  assert.equal(parseStudentCsv("name,email\n").rows.length, 0);
  const big = "name,email\n" + Array.from({ length: MAX_IMPORT_ROWS + 1 }, (_, i) => `S ${i},s${i}@x.com`).join("\n");
  assert.match(parseStudentCsv(big).errors[0].message, /Too many/);
  assert.match(parseStudentCsv("x".repeat(300_000)).errors[0].message, /too large/);
});
test("csv import: spreadsheet formulas in names are kept as text, never executed by us", () => {
  const r = parseStudentCsv('name,email\n"=HYPERLINK(""http://evil"")",e@x.com\n');
  assert.equal(r.rows[0].name.startsWith("="), true);   // stored as plain text; every export prefixes it (reports/csv.ts)
});

// ---------- token encryption ----------
test("crypto box: round trip, tamper, wrong key, wrong owner", () => {
  const key = randomBytes(32), s = seal("1//refresh-token", key, "user-1");
  assert.equal(open(s, key, "user-1"), "1//refresh-token");
  assert.notEqual(seal("1//refresh-token", key, "user-1"), s);                     // fresh IV each time
  assert.throws(() => open(s, key, "user-2"));
  assert.throws(() => open(s, randomBytes(32), "user-1"));
  const parts = s.split("."); parts[3] = Buffer.from("tampered").toString("base64url");
  assert.throws(() => open(parts.join("."), key, "user-1"));
  assert.throws(() => open("garbage", key, "user-1"));
  assert.ok(!s.includes("refresh-token"));
});
test("crypto box: key must be 32 bytes", () => {
  assert.throws(() => keyFromEnv(undefined)); assert.throws(() => keyFromEnv(Buffer.from("short").toString("base64")));
  assert.equal(keyFromEnv(randomBytes(32).toString("base64")).length, 32);
});

// ---------- Google ----------
test("google: state is bound to the user, expires, and cannot be forged", () => {
  const now = 1_000_000, s = signState("u1", "sec", now);
  assert.equal(verifyState(s, "u1", "sec", now + 1000), true);
  assert.equal(verifyState(s, "u2", "sec", now + 1000), false);
  assert.equal(verifyState(s, "u1", "other", now + 1000), false);
  assert.equal(verifyState(s, "u1", "sec", now + 11 * 60_000), false);
  assert.equal(verifyState(s.slice(0, -2) + "xx", "u1", "sec", now + 1000), false);
  assert.equal(verifyState("junk", "u1", "sec"), false);
});
test("google: consent URL asks for offline access and only the calendar events scope", () => {
  const u = new URL(authUrl("cid", "https://app/cb", "st"));
  assert.equal(u.searchParams.get("access_type"), "offline"); assert.equal(u.searchParams.get("state"), "st");
  assert.match(u.searchParams.get("scope")!, /calendar\.events/); assert.doesNotMatch(u.searchParams.get("scope")!, /drive|gmail/);
});
test("google: code exchange needs a refresh token and reads the email", async () => {
  const id = "h." + Buffer.from(JSON.stringify({ email: "t@x.com" })).toString("base64url") + ".s";
  const ok = await exchangeCode(reply(200, { refresh_token: "r1", id_token: id }) as Fetch, { clientId: "a", clientSecret: "b", redirectUri: "c" }, "code");
  assert.deepEqual(ok, { refreshToken: "r1", email: "t@x.com" });
  await assert.rejects(exchangeCode(reply(200, { access_token: "only" }) as Fetch, { clientId: "a", clientSecret: "b", redirectUri: "c" }, "code"), /no_refresh_token/);
});
test("google: a revoked grant asks the teacher to reconnect", async () => {
  await assert.rejects(accessToken(reply(400, { error: "invalid_grant" }) as Fetch, { clientId: "a", clientSecret: "b" }, "r"), ReconnectRequired);
  assert.equal(await accessToken(reply(200, { access_token: "at" }) as Fetch, { clientId: "a", clientSecret: "b" }, "r"), "at");
});
test("google: creates a Meet event with no attendees and returns the link", async () => {
  let sent: any;
  const f: Fetch = async (_u, init) => { sent = JSON.parse(init!.body!); return { status: 200, ok: true, json: async () => ({ id: "ev1", hangoutLink: "https://meet.google.com/abc-defg-hij" }) }; };
  const r = await createMeet(f, "tok", { title: "Maths", startsAt: "2027-02-03T16:00:00+03:00", endsAt: "2027-02-03T17:00:00+03:00", requestId: "req1" });
  assert.deepEqual(r, { url: "https://meet.google.com/abc-defg-hij", eventId: "ev1" });
  assert.equal(sent.attendees, undefined); assert.equal(sent.conferenceData.createRequest.conferenceSolutionKey.type, "hangoutsMeet");
  assert.equal(sent.start.timeZone, "Africa/Nairobi");
});
test("google: waits for a pending link, then gives up cleanly", async () => {
  let calls = 0;
  const slow: Fetch = async (_u, init) => { calls++; return { status: 200, ok: true, json: async () => (init?.method === "POST" || calls < 3) ? { id: "e" } : { id: "e", conferenceData: { entryPoints: [{ entryPointType: "video", uri: "https://meet.google.com/x-y-z" }] } } }; };
  assert.equal((await createMeet(slow, "t", { title: "t", startsAt: "a", endsAt: "b", requestId: "r" }, async () => {})).url, "https://meet.google.com/x-y-z");
  const never: Fetch = async () => ({ status: 200, ok: true, json: async () => ({ id: "e" }) });
  await assert.rejects(createMeet(never, "t", { title: "t", startsAt: "a", endsAt: "b", requestId: "r" }, async () => {}), /no_meet_link/);
});
test("google: error mapping", async () => {
  const args = { title: "t", startsAt: "a", endsAt: "b", requestId: "r" };
  await assert.rejects(createMeet(reply(401, {}) as Fetch, "t", args), ReconnectRequired);
  await assert.rejects(createMeet(reply(403, {}) as Fetch, "t", args), /forbidden/);
  await assert.rejects(createMeet(reply(500, {}) as Fetch, "t", args), /calendar_500/);
  const http = await createMeet(async () => ({ status: 200, ok: true, json: async () => ({ id: "e", hangoutLink: "http://insecure" }) }), "t", args, async () => {}).catch((e) => e);
  assert.match(String(http), /no_meet_link/);
});

// ---------- realtime ----------
test("realtime: topics and private broadcast body", () => {
  assert.equal(studentTopic("u"), "student:u"); assert.equal(sessionTopic("s"), "session:s");
  const b = broadcastBody([{ topic: "student:u", event: "check", payload: { id: 1 } }]);
  assert.equal(b.messages[0].private, true);
});
test("realtime: sends with the service key and never throws", async () => {
  let seen: any;
  assert.equal(await sendBroadcast(async (u, i) => { seen = { u, i }; return { ok: true, status: 202 }; }, "https://p.supabase.co/", "svc", [{ topic: "a", event: "b", payload: {} }]), true);
  assert.equal(seen.u, "https://p.supabase.co/realtime/v1/api/broadcast"); assert.equal(seen.i.headers.apikey, "svc");
  assert.equal(await sendBroadcast(async () => { throw new Error("x"); }, "https://p", "k", [{ topic: "a", event: "b", payload: {} }]), false);
  assert.equal(await sendBroadcast(async () => ({ ok: false, status: 500 }), "https://p", "k", [{ topic: "a", event: "b", payload: {} }]), false);
  assert.equal(await sendBroadcast(async () => { throw new Error("never called"); }, "https://p", "k", []), true);
});

import { pickOtp } from "../lib/phone/otp.ts";
test("otp: test mode is fixed and silent, and can never switch on in production", () => {
  assert.deepEqual(pickOtp({ OTP_TEST_MODE: "1", NODE_ENV: "development" }), { code: "123456", sendSms: false });
  assert.equal(pickOtp({ OTP_TEST_MODE: "1", NODE_ENV: "production" }, () => "654321").code, "654321");
  assert.equal(pickOtp({ OTP_TEST_MODE: "1", NODE_ENV: "production" }, () => "654321").sendSms, true);
  assert.equal(pickOtp({ NODE_ENV: "development" }, () => "111111").sendSms, true);
});

import { parseC2b, normaliseRef, isPaymentRef, validationResponse, isTrustedSource, urlIsRegistrable, registerUrlBody, CONFIRM_ACK } from "../lib/payments/c2b.ts";
import { deviceLabel } from "../lib/device-label.ts";

test("c2b: parses a Safaricom confirmation and normalises the typed account number", () => {
  const p = parseC2b({ TransactionType: "Pay Bill", TransID: "rktqdm7w6s", TransAmount: "450.00", BusinessShortCode: "600638", BillRefNumber: " eq-ab cd23 ", MSISDN: "2547****149" });
  assert.deepEqual(p, { receipt: "RKTQDM7W6S", amount: 450, ref: "EQABCD23", shortcode: "600638" });
  assert.equal(isPaymentRef("EQABCD23"), true);
});
test("c2b: refuses implausible payloads", () => {
  for (const b of [null, "x", {}, { TransID: "SHORT", TransAmount: "1" }, { TransID: "RKTQDM7W6S", TransAmount: "0" }, { TransID: "RKTQDM7W6S", TransAmount: "abc" }, { TransID: "RKTQDM7W6S", TransAmount: "-5" }, { TransID: "RKTQDM7W6S", TransAmount: "9999999" }])
    assert.equal(parseC2b(b), null);
});
test("c2b: references exclude look-alike characters and wrong shapes", () => {
  for (const r of ["EQ0ABCDE", "EQOABCDE", "EQIABCDE", "EQABC", "XXABCDEF", "EQABCDEFG", "eqabcdef"]) assert.equal(isPaymentRef(r), false, r);
  assert.equal(normaliseRef("eq abc-d2 3"), "EQABCD23");
});
test("c2b: validation answers use Safaricom's codes", () => {
  assert.equal(validationResponse("ok").ResultCode, "0"); assert.equal(validationResponse("bad_account").ResultCode, "C2B00012");
  assert.equal(validationResponse("bad_amount").ResultCode, "C2B00013"); assert.equal(CONFIRM_ACK.ResultCode, 0);
});
test("c2b: trust needs a listed address and our own shortcode", () => {
  assert.equal(isTrustedSource(true, "174379", "174379"), true);
  assert.equal(isTrustedSource(false, "174379", "174379"), false);
  assert.equal(isTrustedSource(true, "999999", "174379"), false);
  assert.equal(isTrustedSource(true, "", ""), false);
});
test("c2b: registration URLs avoid words Safaricom rejects", () => {
  const b = registerUrlBody("174379", "https://eduquench.vercel.app/", "a1b2c3d4e5f6");
  assert.equal(b.ConfirmationURL, "https://eduquench.vercel.app/api/daraja/a1b2c3d4e5f6/c2b/confirmation");
  assert.equal(urlIsRegistrable(b.ConfirmationURL), true); assert.equal(urlIsRegistrable(b.ValidationURL), true);
  assert.equal(urlIsRegistrable("https://x.app/api/mpesa/confirm"), false); assert.equal(urlIsRegistrable("https://x.app/api/a/sqlz"), false);
});
test("device label: readable names, never throws", () => {
  assert.equal(deviceLabel("Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 Chrome/120 Mobile Safari/537.36"), "Chrome on Android");
  assert.equal(deviceLabel("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605 Version/17 Mobile Safari/604"), "Safari on iPhone/iPad");
  assert.equal(deviceLabel("Mozilla/5.0 (Windows NT 10.0) Chrome/120 Edg/120"), "Edge on Windows");
  assert.equal(deviceLabel(null), "browser on Unknown device");
});

import { REFUND_LABEL, isOpen, cleanReceipt, parseKes } from "../lib/refunds.ts";
test("refunds: wording, open states, receipt and amount parsing", () => {
  assert.equal(REFUND_LABEL.requested, "Waiting for the teacher");
  assert.deepEqual((["requested", "teacher_approved", "approved", "rejected", "paid"] as const).map(isOpen), [true, true, true, false, false]);
  assert.equal(cleanReceipt(" qwe1234abc "), "QWE1234ABC"); assert.equal(cleanReceipt("short"), null); assert.equal(cleanReceipt("QWE1234AB!"), null);
  assert.equal(parseKes("1,200"), 1200); assert.equal(parseKes("KES 450.50"), 450.5); assert.equal(parseKes("0"), null); assert.equal(parseKes("-5"), null); assert.equal(parseKes("4.505"), null); assert.equal(parseKes("abc"), null);
});

import { newCertCode, isCertCode, cleanCertCode } from "../lib/certificates/code.ts";
test("certificate codes: 12 characters from the safe alphabet, no repeats in a batch, typed input is cleaned", () => {
  const seen = new Set<string>();
  for (let i = 0; i < 500; i++) { const c = newCertCode(); assert.ok(isCertCode(c), c); seen.add(c); }
  assert.equal(seen.size, 500);
  assert.equal(cleanCertCode(" kq7m-2xw9 ht4p "), "KQ7M2XW9HT4P");
  assert.equal(isCertCode("KQ7M2XW9HT4"), false);
  assert.equal(isCertCode("KQ7M2XW9HT40"), false); // 0 is not in the alphabet
});

import { toXlsx, xmlText, colName, sheetName } from "../lib/reports/xlsx.ts";
import { spawnSync } from "node:child_process";
import { writeFileSync, mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
test("xlsx: helpers", () => {
  assert.equal(colName(0), "A"); assert.equal(colName(25), "Z"); assert.equal(colName(26), "AA"); assert.equal(colName(701), "ZZ"); assert.equal(colName(702), "AAA");
  assert.equal(xmlText('a<b>&"c"\u0000\u0008'), "a&lt;b&gt;&amp;&quot;c&quot;");
  assert.equal(sheetName("Late/early [report]: x?"), "Late early  report   x"); assert.equal(sheetName("x".repeat(60)).length, 31); assert.equal(sheetName("///"), "Sheet1");
});
test("xlsx: file is a zip with the required parts, and an empty report still builds", () => {
  const b = toXlsx([], [{ key: "a", header: "A" }]);
  assert.equal(b.readUInt32LE(0), 0x04034b50); assert.equal(b.readUInt32LE(b.length - 22), 0x06054b50);
  for (const n of ["[Content_Types].xml", "xl/workbook.xml", "xl/worksheets/sheet1.xml", "xl/styles.xml"]) assert.ok(b.includes(Buffer.from(n)), n);
});
test("xlsx: read back with a real spreadsheet reader when one is available (values, text-not-formula, numbers, header, freeze)", (t) => {
  const have = spawnSync("python3", ["-c", "import openpyxl"]); if (have.status !== 0) return t.skip("openpyxl not installed");
  const rows = [{ name: "=HYPERLINK(\"http://x\")", adm: "007", n: 42, f: 1.5, u: "Zoë <&> 'q'" }, { name: "Plain", adm: "", n: 0, f: null, u: "line\nbreak" }];
  const file = join(mkdtempSync(join(tmpdir(), "xl-")), "r.xlsx");
  writeFileSync(file, toXlsx(rows, [{ key: "name", header: "Name", width: 3 }, { key: "adm", header: "Adm" }, { key: "n", header: "N" }, { key: "f", header: "F" }, { key: "u", header: "U" }], "Late/early"));
  const py = `import openpyxl,json,sys
wb=openpyxl.load_workbook(sys.argv[1]);ws=wb.active
print(json.dumps({"title":ws.title,"rows":[[c.value for c in r] for r in ws.iter_rows()],"types":[ws["A2"].data_type,ws["B2"].data_type,ws["C2"].data_type],"bold":ws["A1"].font.b,"freeze":ws.freeze_panes}))`;
  const out = spawnSync("python3", ["-c", py, file]); assert.equal(out.status, 0, String(out.stderr));
  const r = JSON.parse(String(out.stdout));
  assert.equal(r.title, "Late early");
  assert.deepEqual(r.rows, [["Name", "Adm", "N", "F", "U"], ["=HYPERLINK(\"http://x\")", "007", 42, 1.5, "Zoë <&> 'q'"], ["Plain", null, 0, null, "line\nbreak"]]);
  assert.deepEqual(r.types, ["s", "s", "n"]); assert.equal(r.bold, true); assert.equal(r.freeze, "A2");
});

import { generateKeyPairSync, privateDecrypt, constants as cc, X509Certificate } from "node:crypto";
import { securityCredential, b2cConfigured, buildB2cBody, requestB2c, parseB2cResult, parseB2cTimeout, newConversationId } from "../lib/payments/b2c.ts";
test("b2c: the initiator password is RSA-encrypted for Safaricom's certificate and decrypts only with the private key", () => {
  const { publicKey, privateKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });
  const pem = publicKey.export({ type: "spki", format: "pem" }) as string;
  const cred = securityCredential("Sup3r!Secret", pem);
  assert.notEqual(cred, "Sup3r!Secret"); assert.equal(Buffer.from(cred, "base64").length, 256);
  assert.equal(privateDecrypt({ key: privateKey, padding: cc.RSA_PKCS1_PADDING }, Buffer.from(cred, "base64")).toString(), "Sup3r!Secret");
  assert.notEqual(securityCredential("Sup3r!Secret", pem), cred, "padding is randomised");
  void X509Certificate;
});
test("b2c: needs every setting before automatic payout is offered", () => {
  const all = { DARAJA_B2C_ENABLED: "1", DARAJA_B2C_INITIATOR: "i", DARAJA_B2C_PASSWORD: "p", DARAJA_B2C_CERT: "c", DARAJA_B2C_SHORTCODE: "600000", DARAJA_CALLBACK_SECRET: "s", APP_URL: "https://x.test" };
  assert.equal(b2cConfigured(all), true);
  for (const k of Object.keys(all)) assert.equal(b2cConfigured({ ...all, [k]: "" }), false, k);
  assert.equal(b2cConfigured({ ...all, DARAJA_B2C_ENABLED: "0" }), false);
});
test("b2c: request body carries our conversation id and secret callback urls", () => {
  const id = newConversationId(); assert.match(id, /^[A-Za-z0-9-]{16,64}$/);
  const b = buildB2cBody({ conversationId: id, initiator: "init", credential: "cred", shortcode: "600000", phone: "254712345678", amount: 499.6, appUrl: "https://x.test/", secret: "sec" });
  assert.equal(b.OriginatorConversationID, id); assert.equal(b.Amount, 500); assert.equal(b.PartyB, "254712345678"); assert.equal(b.CommandID, "BusinessPayment");
  assert.equal(b.ResultURL, "https://x.test/api/daraja/sec/b2c/result"); assert.equal(b.QueueTimeOutURL, "https://x.test/api/daraja/sec/b2c/timeout");
});
test("b2c: request outcomes are accepted, refused, or uncertain (never retried when unsure)", async () => {
  const mk = (status: number, body: unknown, throws = false) => async () => { if (throws) throw new Error("net"); return { ok: status < 300, status, json: async () => { if (body === "bad") throw new Error("x"); return body; } }; };
  assert.deepEqual(await requestB2c(mk(200, { ResponseCode: "0" }), "https://b", "t", {}), { kind: "accepted" });
  assert.equal((await requestB2c(mk(400, { errorMessage: "Invalid Access Token" }), "https://b", "t", {})).kind, "refused");
  assert.equal((await requestB2c(mk(200, { ResponseCode: "1", ResponseDescription: "Insufficient" }), "https://b", "t", {})).kind, "refused");
  assert.equal((await requestB2c(mk(500, { x: 1 }), "https://b", "t", {})).kind, "uncertain");
  assert.equal((await requestB2c(mk(200, "bad"), "https://b", "t", {})).kind, "uncertain");
  assert.equal((await requestB2c(mk(0, null, true), "https://b", "t", {})).kind, "uncertain");
});
test("b2c: result callback parsing, success and failure, one or many parameters, junk", () => {
  const ok = { Result: { ResultType: 0, ResultCode: 0, ResultDesc: "The service request is processed successfully.", OriginatorConversationID: "conv-1", ConversationID: "AG_1", TransactionID: "SLK1234567",
    ResultParameters: { ResultParameter: [{ Key: "TransactionAmount", Value: 500 }, { Key: "TransactionReceipt", Value: "slk1234567" }] } } };
  assert.deepEqual(parseB2cResult(ok), { conversationId: "conv-1", ok: true, code: "0", desc: "The service request is processed successfully.", receipt: "SLK1234567", amount: 500 });
  const bad = { Result: { ResultCode: 2001, ResultDesc: "The initiator information is invalid.", OriginatorConversationID: "conv-2" } };
  assert.deepEqual(parseB2cResult(bad), { conversationId: "conv-2", ok: false, code: "2001", desc: "The initiator information is invalid.", receipt: null, amount: null });
  assert.equal(parseB2cResult({ Result: { ResultCode: 0 } }), null); assert.equal(parseB2cResult(null), null); assert.equal(parseB2cResult("x"), null); assert.equal(parseB2cResult({}), null);
  assert.equal(parseB2cTimeout({ Result: { ResultCode: 1, OriginatorConversationID: "conv-3" } }), "conv-3");
});

import { sniffType, safeName, storagePath, extFor, prettySize, MAX_BYTES } from "../lib/files/chat-file.ts";
test("chat files: type comes from the first bytes, not the name", () => {
  const b = (...x: number[]) => Uint8Array.from(x);
  assert.equal(sniffType(b(0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0)), "image/png");
  assert.equal(sniffType(b(0xff, 0xd8, 0xff, 0xe0)), "image/jpeg");
  assert.equal(sniffType(Buffer.from("RIFF\u0000\u0000\u0000\u0000WEBPVP8 ", "latin1")), "image/webp");
  assert.equal(sniffType(Buffer.from("%PDF-1.7\n")), "application/pdf");
  assert.equal(sniffType(Buffer.from("<svg xmlns='http://www.w3.org/2000/svg'><script>alert(1)</script></svg>")), null);
  assert.equal(sniffType(Buffer.from("<html><script>alert(1)</script>")), null);
  assert.equal(sniffType(Buffer.from("MZ\u0090\u0000")), null);                          // Windows program
  assert.equal(sniffType(Buffer.from("PK\u0003\u0004")), null);                           // zip / Office
  assert.equal(sniffType(Buffer.from("GIF89a")), null); assert.equal(sniffType(new Uint8Array()), null);
  assert.equal(sniffType(Buffer.from("RIFF\u0000\u0000\u0000\u0000WAVEfmt ", "latin1")), null);   // RIFF but not WebP
  assert.equal(sniffType(Buffer.from("  %PDF-1.7")), null, "the signature must be at the very start");
});
test("chat files: names are cleaned and storage paths match the database check", () => {
  assert.equal(safeName("../../etc/passwd"), "passwd"); assert.equal(safeName("C:\\Users\\me\\notes.pdf"), "notes.pdf");
  assert.equal(safeName('a"b<c>d|e?.png'), "a b c d e .png"); assert.equal(safeName("  ...hidden.png "), "hidden.png"); assert.equal(safeName(""), "file"); assert.equal(safeName("\u0000\u0007"), "file");
  assert.equal(safeName("x".repeat(300)).length, 120); assert.equal(safeName("line\nbreak.png"), "line break.png");
  const org = "a0000000-0000-0000-0000-000000000001", cls = "c0000000-0000-0000-0000-000000000001";
  for (const m of ["image/png", "image/jpeg", "image/webp", "application/pdf"] as const) assert.match(storagePath(org, cls, m), new RegExp(`^${org}/${cls}/[0-9a-f-]{36}\\.${extFor(m)}$`));
  assert.notEqual(storagePath(org, cls, "image/png"), storagePath(org, cls, "image/png"));
  assert.equal(MAX_BYTES, 4194304); assert.equal(prettySize(500), "1 KB"); assert.equal(prettySize(2048), "2 KB"); assert.equal(prettySize(3 * 1024 * 1024), "3.0 MB");
});

// ---------- WhatsApp ----------
import { cleanParam, buildTemplateBody, postWa, sendWaTemplate, verifySignature, signBody, verifyChallenge, isStop, parseStops, waConfigured } from "../lib/whatsapp/cloud.ts";
const waErr = (status: number, code?: number) => async () => ({ status, ok: false, json: async () => ({ error: { code } }) });
test("whatsapp: template body and parameter cleaning", () => {
  assert.equal(cleanParam("a\nb\tc     d"), "a b c    d"); assert.equal(cleanParam("   "), "-"); assert.equal(cleanParam("x".repeat(2000)).length, 1024);
  const b = buildTemplateBody("254711000004", "Refund\nsent", "KES 200") as any;
  assert.equal(b.type, "template"); assert.equal(b.to, "254711000004"); assert.equal(b.template.name, "eduquench_notice");
  assert.deepEqual(b.template.components[0].parameters.map((p: any) => p.text), ["Refund sent", "KES 200"]);
});
test("whatsapp: send outcomes", async () => {
  const ok = async () => ({ status: 200, ok: true, json: async () => ({}) });
  assert.deepEqual(await postWa(ok, "1", "t", {}), { ok: true });
  assert.equal((await postWa(waErr(400, 131026), "1", "t", {}) as any).permanent, true);        // not on WhatsApp
  assert.equal((await postWa(waErr(400, 132001), "1", "t", {}) as any).permanent, true);        // template missing
  assert.equal((await postWa(waErr(429), "1", "t", {}) as any).permanent, false);               // rate limit
  assert.equal((await postWa(waErr(500), "1", "t", {}) as any).permanent, false);
  assert.equal((await postWa(waErr(401, 190), "1", "t", {}) as any).permanent, false);          // token expired: operator fixes, keep retrying
  assert.equal((await postWa(async () => { throw new Error("x"); }, "1", "t", {}) as any).permanent, false);
  assert.equal((await sendWaTemplate(ok, {}, "254711000004", "t", "b") as any).permanent, false); // not configured
});
test("whatsapp: webhook signature and handshake", () => {
  const raw = '{"a":1}', sig = signBody(raw, "s3cret");
  assert.ok(verifySignature(raw, sig, "s3cret"));
  assert.ok(!verifySignature(raw + " ", sig, "s3cret")); assert.ok(!verifySignature(raw, sig, "other")); assert.ok(!verifySignature(raw, null, "s3cret"));
  assert.ok(!verifySignature(raw, "sha256=zz", "s3cret")); assert.ok(!verifySignature(raw, sig, undefined));
  const q = (o: Record<string, string>) => new URLSearchParams(o);
  assert.equal(verifyChallenge(q({ "hub.mode": "subscribe", "hub.verify_token": "v", "hub.challenge": "123" }), "v"), "123");
  assert.equal(verifyChallenge(q({ "hub.mode": "subscribe", "hub.verify_token": "bad", "hub.challenge": "123" }), "v"), null);
  assert.equal(verifyChallenge(q({ "hub.mode": "subscribe", "hub.verify_token": "v", "hub.challenge": "1" }), undefined), null);
  assert.ok(!waConfigured({ WHATSAPP_TOKEN: "a" }));
});
test("whatsapp: STOP detection", () => {
  assert.ok(isStop("STOP") && isStop(" stop. ") && isStop("Opt out") && isStop("Acha")); assert.ok(!isStop("please don't stop the class"));
  const msg = (from: string, type: string, body: string) => ({ from, type, text: { body } });
  const hook = { entry: [{ changes: [{ value: { messages: [msg("254711000004", "text", "STOP"), msg("254711000005", "text", "hello"), msg("254711000006", "image", "STOP"), msg("254711000004", "text", "stop")] } }] }] };
  assert.deepEqual(parseStops(hook), ["254711000004"]);
  assert.deepEqual(parseStops(null), []); assert.deepEqual(parseStops({ entry: "x" }), []); assert.deepEqual(parseStops({ entry: [{}] }), []);
});

// ---------- Virus scan ----------
import { scanEnabled, scanStep, verdictFromStats, processScans, sha256Hex, type ScanFile, type ScanStep } from "../lib/files/scan.ts";
const R = (status: number, body: unknown = {}) => ({ ok: status >= 200 && status < 300, status, json: async () => body });
const stats = (s: object) => ({ data: { attributes: { last_analysis_stats: s, stats: s, status: "completed" } } });
const bytes = new Uint8Array([1, 2, 3]), load = async () => bytes;
test("scan: verdict from engine counts", () => {
  assert.equal(verdictFromStats({ malicious: 0, suspicious: 0, undetected: 60, harmless: 5 }), "clean");
  assert.equal(verdictFromStats({ malicious: 1, undetected: 60 }), "infected");
  assert.equal(verdictFromStats({ suspicious: 3, undetected: 60 }), "infected"); assert.equal(verdictFromStats({ suspicious: 2, undetected: 60 }), "clean");
  assert.equal(verdictFromStats({}), "none"); assert.equal(verdictFromStats(null), "none");
  assert.ok(!scanEnabled({ VT_API_KEY: "k" }) && !scanEnabled({ FILE_SCAN_ENABLED: "1" }) && scanEnabled({ FILE_SCAN_ENABLED: "1", VT_API_KEY: "k" }));
});
test("scan: a known clean or known bad file is judged from its hash without uploading", async () => {
  const calls: string[] = [];
  const f = (code: object) => async (u: string, i: { method: string }) => { calls.push(i.method + " " + u.replace(/[0-9a-f]{64}/, "HASH")); return R(200, stats(code)); };
  assert.deepEqual(await scanStep(f({ undetected: 60 }), "k", { ref: null, name: "a.pdf", load }), { kind: "clean" });
  assert.match((await scanStep(f({ malicious: 4, undetected: 50 }), "k", { ref: null, name: "a.pdf", load }) as any).detail, /4 engines malicious/);
  assert.ok(calls.every((c) => c.startsWith("GET ") && c.endsWith("/files/HASH")));
  assert.equal(sha256Hex(bytes).length, 64);
});
test("scan: an unknown file is uploaded, then polled", async () => {
  const seen: string[] = []; let body: unknown;
  const f = async (u: string, i: { method: string; body?: unknown; headers: Record<string, string> }) => {
    seen.push(i.method + " " + u.replace(/[0-9a-f]{64}/, "HASH")); assert.equal(i.headers["x-apikey"], "k");
    if (u.includes("/files/")) return R(404); body = i.body; return R(200, { data: { id: "an-1" } });
  };
  assert.deepEqual(await scanStep(f, "k", { ref: null, name: "weird\n.pdf", load }), { kind: "wait", ref: "an-1" });
  assert.deepEqual(seen, [`GET https://www.virustotal.com/api/v3/files/HASH`, "POST https://www.virustotal.com/api/v3/files"]); assert.ok(body instanceof FormData);
  const poll = (st: string, s: object) => async () => R(200, { data: { attributes: { status: st, stats: s } } });
  assert.deepEqual(await scanStep(poll("queued", {}), "k", { ref: "an-1", name: "a", load }), { kind: "wait" });
  assert.deepEqual(await scanStep(poll("completed", { undetected: 70 }), "k", { ref: "an-1", name: "a", load }), { kind: "clean" });
  assert.equal((await scanStep(poll("completed", { malicious: 2 }), "k", { ref: "an-1", name: "a", load }) as any).kind, "infected");
  assert.equal((await scanStep(poll("completed", {}), "k", { ref: "an-1", name: "a", load }) as any).kind, "retry");   // nobody answered: not clean
});
test("scan: failures are retries, never clean", async () => {
  const kind = async (fn: any, ref: string | null = null, l = load) => (await scanStep(fn, "k", { ref, name: "a", load: l })).kind;
  assert.equal(await kind(async () => R(429)), "retry"); assert.equal(await kind(async () => R(503)), "retry");
  assert.equal(await kind(async () => { throw new Error("x"); }), "retry"); assert.equal(await kind(async () => R(401)), "retry");
  assert.equal(await kind(async () => R(404), "gone"), "retry"); assert.equal(await kind(async () => R(200), null, async () => (null as never)), "retry");
  const up = async (u: string) => (u.includes("/files/") ? R(404) : R(200, { data: {} }));
  assert.equal(await kind(up), "retry");                                                  // upload answered without an analysis id
});
test("scan: the worker records each verdict and one bad file does not stop the rest", async () => {
  const files: ScanFile[] = ["a", "b", "c", "d"].map((id) => ({ id, path: `p/${id}`, name: id, scan_ref: null, scan_attempts: 0 }));
  const steps: Record<string, ScanStep | "throw"> = { a: { kind: "clean" }, b: "throw", c: { kind: "wait", ref: "r1" }, d: { kind: "infected", detail: "3 engines" } };
  const log: string[] = [];
  const out = await processScans({ list: async () => files, step: async (f) => { const s = steps[f.id]; if (s === "throw") throw new Error("boom"); return s; },
    setRef: async (id, ref) => { log.push(`ref ${id} ${ref}`); }, report: async (id, v, d) => { log.push(`${id} ${v} ${d}`); }, onInfected: async (f) => { log.push(`delete ${f.id}`); } });
  assert.deepEqual(out, { checked: 4, clean: 1, infected: 1, waiting: 1, retried: 1 });
  assert.deepEqual(log, ["a clean null", "b retry boom", "ref c r1", "c wait null", "d infected 3 engines", "delete d"]);
});

// ---------- Meet participant reports ----------
import { meetingCode, mergedSeconds, fetchMeetParticipants, lookupEmail, REPORT_SCOPE } from "../lib/google/meet-reports.ts";
test("meet reports: meeting code and merged seconds", () => {
  assert.equal(meetingCode("https://meet.google.com/abc-defg-hij"), "abc-defg-hij"); assert.equal(meetingCode("https://meet.google.com/abc-defg-hij?authuser=1"), "abc-defg-hij");
  assert.equal(meetingCode("https://meet.google.com/lookup/xyz"), null); assert.equal(meetingCode("https://zoom.us/j/123"), null); assert.equal(meetingCode(null), null);
  assert.equal(mergedSeconds([{ start: "2026-12-01T10:00:00Z", end: "2026-12-01T10:10:00Z" }, { start: "2026-12-01T10:05:00Z", end: "2026-12-01T10:20:00Z" }, { start: "2026-12-01T10:30:00Z", end: "2026-12-01T10:40:00Z" }]), 1800);
  assert.equal(mergedSeconds([]), 0); assert.equal(mergedSeconds([{ start: "x", end: "y" }, { start: "2026-12-01T10:10:00Z", end: "2026-12-01T10:00:00Z" }]), 0);
  assert.match(REPORT_SCOPE, /meetings\.space\.readonly$/);
});
const meetFake = (routes: Record<string, { status?: number; body?: unknown }>) => async (url: string) => {
  const key = Object.keys(routes).find((k) => url.includes(k)); const r = key ? routes[key] : { status: 404 };
  return { status: r.status ?? 200, ok: (r.status ?? 200) < 300, json: async () => r.body ?? {} };
};
const win = { startsAt: "2026-12-01T10:00:00Z", endsAt: "2026-12-01T11:00:00Z" };
test("meet reports: participants with sessions, kinds and pages", async () => {
  const f = meetFake({
    "conferenceRecords?": { body: { conferenceRecords: [{ name: "conferenceRecords/r1", startTime: "2026-12-01T09:58:00Z", endTime: "2026-12-01T11:02:00Z" }, { name: "conferenceRecords/old", startTime: "2026-11-20T09:00:00Z", endTime: "2026-11-20T10:00:00Z" }] } },
    "r1/participants?": { body: { participants: [
      { name: "conferenceRecords/r1/participants/a", signedinUser: { user: "users/111", displayName: "Amina" } },
      { name: "conferenceRecords/r1/participants/b", anonymousUser: { displayName: "Guest" } },
      { name: "conferenceRecords/r1/participants/c", phoneUser: { displayName: "+2547***" } }] } },
    "participants/a/participantSessions": { body: { participantSessions: [{ startTime: "2026-12-01T10:00:00Z", endTime: "2026-12-01T10:30:00Z" }, { startTime: "2026-12-01T10:20:00Z", endTime: "2026-12-01T11:00:00Z" }] } },
    "participants/b/participantSessions": { body: { participantSessions: [{ startTime: "2026-12-01T10:00:00Z", endTime: "2026-12-01T10:05:00Z" }] } },
    "participants/c/participantSessions": { body: { participantSessions: [] } },
  });
  const r = await fetchMeetParticipants(f, "tok", { code: "abc-defg-hij", ...win, email: async (u) => (u === "users/111" ? "amina@example.com" : null) });
  assert.equal(r.kind, "ok"); if (r.kind !== "ok") return;
  assert.equal(r.participants.length, 2);                                                  // the phone participant had no sessions: skipped
  const a = r.participants.find((p) => p.kind === "signed_in")!;
  assert.deepEqual([a.user, a.name, a.email, a.seconds], ["users/111", "Amina", "amina@example.com", 3600]);
  assert.equal(r.participants.find((p) => p.kind === "anonymous")!.email, null);
});
test("meet reports: failure kinds", async () => {
  const run = (routes: Record<string, { status?: number; body?: unknown }>) => fetchMeetParticipants(meetFake(routes), "t", { code: "abc-defg-hij", ...win }).then((r) => r.kind);
  assert.equal(await run({ "conferenceRecords?": { status: 403 } }), "reconnect"); assert.equal(await run({ "conferenceRecords?": { status: 401 } }), "reconnect");
  assert.equal(await run({ "conferenceRecords?": { status: 429 } }), "retry"); assert.equal(await run({ "conferenceRecords?": { status: 503 } }), "retry");
  assert.equal(await run({ "conferenceRecords?": { body: {} } }), "no_data");
  assert.equal(await run({ "conferenceRecords?": { body: { conferenceRecords: [{ name: "conferenceRecords/old", startTime: "2026-11-20T09:00:00Z", endTime: "2026-11-20T10:00:00Z" }] } } }), "no_data");
  assert.equal(await run({ "conferenceRecords?": { body: { conferenceRecords: [{ name: "conferenceRecords/r", startTime: "2026-12-01T10:00:00Z" }] } } }), "retry");   // still running
  assert.equal(await run({ "conferenceRecords?": { body: { conferenceRecords: [{ name: "conferenceRecords/r", startTime: "2026-12-01T10:00:00Z", endTime: "2026-12-01T11:00:00Z" }] } }, "r/participants?": { status: 500 } }), "retry");
  assert.equal((await fetchMeetParticipants(async () => { throw new Error("x"); }, "t", { code: "abc-defg-hij", ...win })).kind, "retry");
});
test("meet reports: email lookup is best effort and gives up after repeated misses", async () => {
  assert.equal(await lookupEmail(meetFake({ "people/111": { body: { emailAddresses: [{ value: "B@x.com" }, { value: "A@X.com", metadata: { primary: true } }] } } }), "t", "users/111"), "a@x.com");
  assert.equal(await lookupEmail(meetFake({ "people/111": { status: 403 } }), "t", "users/111"), null);
  assert.equal(await lookupEmail(meetFake({}), "t", "users/../x"), null);
  let calls = 0;
  const parts = Array.from({ length: 8 }, (_, i) => ({ name: `conferenceRecords/r1/participants/p${i}`, signedinUser: { user: `users/${i}`, displayName: `P${i}` } }));
  const routes: Record<string, { body: unknown }> = { "conferenceRecords?": { body: { conferenceRecords: [{ name: "conferenceRecords/r1", startTime: "2026-12-01T10:00:00Z", endTime: "2026-12-01T11:00:00Z" }] } }, "r1/participants?": { body: { participants: parts } } };
  for (let i = 0; i < 8; i++) routes[`participants/p${i}/participantSessions`] = { body: { participantSessions: [{ startTime: "2026-12-01T10:00:00Z", endTime: "2026-12-01T10:30:00Z" }] } };
  const r = await fetchMeetParticipants(meetFake(routes), "t", { code: "abc-defg-hij", ...win, email: async () => { calls++; return null; } });
  assert.equal(r.kind, "ok"); assert.equal(calls, 5);                                       // stops asking after five misses in a row
});
