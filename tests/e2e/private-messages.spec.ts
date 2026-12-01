import { test, expect } from "@playwright/test";
import { U, ID, login } from "./helpers";

test("student writes privately to the teachers and sees who can read it", async ({ page }) => {
  await login(page, U.student1);
  await page.goto(`/chat/${ID.cls}/messages`);
  await expect(page.getByText("school's administrators can read")).toBeVisible();
  const text = `I missed Tuesday ${Date.now()}`;
  await page.getByLabel("Message").fill(text); await page.getByRole("button", { name: "Send" }).click();
  await expect(page.getByText(text)).toBeVisible();
});

test("teacher sees the thread, replies, and another student cannot open it", async ({ page, browser }) => {
  await login(page, U.teacher);
  await page.goto(`/chat/${ID.cls}/messages`);
  await expect(page.getByRole("heading", { name: "Private messages" })).toBeVisible();
  await page.getByRole("link", { name: "Open" }).first().click();
  const reply = `Catch up with the notes ${Date.now()}`;
  await page.getByLabel("Message").fill(reply); await page.getByRole("button", { name: "Send" }).click();
  await expect(page.getByText(reply)).toBeVisible();
  const other = await browser.newPage(); await login(other, U.student2);
  const r = await other.goto(`/chat/${ID.cls}/messages/${ID.student1}`); expect(r?.status()).toBe(404);
});
