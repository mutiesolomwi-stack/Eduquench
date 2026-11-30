import { test, expect } from "@playwright/test";
import { ID, U, login, service } from "./helpers";

const secret = process.env.DARAJA_CALLBACK_SECRET!;
const confirm = (request: import("@playwright/test").APIRequestContext, body: object) =>
  request.post(`/api/daraja/${secret}/c2b/confirmation`, { data: { TransactionType: "Pay Bill", BusinessShortCode: process.env.DARAJA_SHORTCODE, ...body } });

test("Paybill: wrong secret is a 404, an unlisted source is held (never granted), the student is told", async ({ page, request }) => {
  expect((await request.post("/api/daraja/not-the-secret/c2b/confirmation", { data: {} })).status()).toBe(404);
  await login(page, U.student1);
  await page.goto("/dashboard");
  const ref = (await page.getByText(/Account/).first().locator("strong").last().textContent())!;
  expect(ref).toMatch(/^EQ[A-HJKMNP-Z2-9]{6}$/);
  const receipt = ("T" + Date.now().toString(36).toUpperCase() + "ABCDEFGHIJ").slice(0, 10);
  const res = await confirm(request, { TransID: receipt, TransAmount: "300", BillRefNumber: ref });   // local requests are never from a Safaricom address
  expect(res.ok()).toBeTruthy();
  const { count } = await service().from("payments").select("id", { count: "exact", head: true }).eq("mpesa_receipt", receipt);
  expect(count ?? 0).toBe(0);
  await page.goto("/notifications");
  await expect(page.getByText("waiting for your school")).toBeVisible();
});

test("held payment: school admin sees it on the match page; a teacher cannot", async ({ browser }) => {
  const admin = await (await browser.newContext()).newPage(); await login(admin, U.admin);
  await admin.goto("/unmatched");
  await expect(admin.getByRole("heading", { name: "Payments to match" })).toBeVisible();
  const teacher = await (await browser.newContext()).newPage(); await login(teacher, U.teacher);
  await teacher.goto("/unmatched");
  await expect(teacher).not.toHaveURL(/unmatched/);
});

test("devices: a second browser asks for approval and the student can cancel the request", async ({ browser }) => {
  const a = await (await browser.newContext()).newPage(); await login(a, U.student2);
  await a.goto("/devices"); await a.getByRole("button", { name: "Request to use this device" }).click();
  await expect(a.getByText("This device")).toBeVisible();
  const b = await (await browser.newContext()).newPage(); await login(b, U.student2);
  await b.goto("/devices"); await b.getByRole("button", { name: "Request to use this device" }).click();
  await expect(b.getByText("Waiting for your teacher to approve")).toBeVisible();
  await b.getByRole("button", { name: "Cancel request" }).click();
  await expect(b.getByText("Waiting for your teacher to approve")).toHaveCount(0);
});
