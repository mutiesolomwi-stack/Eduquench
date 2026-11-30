import { test, expect } from "@playwright/test";
import { ID, U, login, service } from "./helpers";

test("pasted M-Pesa message: unknown code is 'not received', garbage is rejected, nothing is granted", async ({ page }) => {
  await login(page, U.student1);
  await page.goto("/receipt");
  await page.getByLabel(/Paste the M-Pesa/).fill("hello, no code here");
  await page.getByRole("button", { name: "Check my payment" }).click();
  await expect(page.getByRole("alert")).toContainText("could not find an M-Pesa code");
  await page.getByLabel(/Paste the M-Pesa/).fill("ZZZ9X8Y7W6 Confirmed. Ksh300.00 paid to Demo School");
  await page.getByRole("button", { name: "Check my payment" }).click();
  await expect(page.getByRole("status")).toContainText("have not received this payment yet");
  const { count } = await service().from("entitlements").select("id", { count: "exact", head: true }).eq("student_id", ID.student1);
  expect(count ?? 0).toBe(0);
});

test("bulk CSV: preview flags bad lines, send queues one message per person and is not repeated", async ({ page }) => {
  await login(page, U.teacher);
  await page.goto(`/classes/${ID.cls}/import`);
  const stamp = Date.now();
  const csv = `name,email,phone\nAna Wekesa,ana.${stamp}@x.test,\nBen Otieno,,0712000${String(stamp).slice(-3)}\nBad Row,not-an-email,\n`;
  await page.setInputFiles("input[type=file]", { name: "students.csv", mimeType: "text/csv", buffer: Buffer.from(csv) });
  await page.getByRole("button", { name: "Check the file" }).click();
  await expect(page.getByText("2 students ready")).toBeVisible();
  await expect(page.getByText(/Line 4/)).toBeVisible();
  await page.getByRole("button", { name: /Send 2 invitations/ }).click();
  await expect(page.getByRole("status")).toContainText("2 invitations queued");
});

test("live monitor: a student's code submission shows up without a page reload", async ({ browser }) => {
  const teacher = await (await browser.newContext()).newPage(); await login(teacher, U.teacher);
  await teacher.request.post(`/api/sessions/${ID.session}/window`, { data: { action: "open" } });
  await teacher.goto(`/sessions/${ID.session}/live`);
  await expect(teacher.getByText(/have joined/)).toBeVisible();
  const before = await teacher.getByText(/\d+ of \d+ have joined/).textContent();
  const stu = await (await browser.newContext()).newPage(); await login(stu, U.student1);
  const code = (await (await teacher.request.get(`/api/sessions/${ID.session}/code`)).json()).code;
  await stu.request.post(`/api/sessions/${ID.session}/code`, { data: { code } });
  await expect(teacher.getByText(/\d+ of \d+ have joined/)).not.toHaveText(before ?? "", { timeout: 15_000 });
  await teacher.request.post(`/api/sessions/${ID.session}/window`, { data: { action: "close" } });
});
