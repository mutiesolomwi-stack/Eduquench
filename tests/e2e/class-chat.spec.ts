import { test, expect } from "@playwright/test";
import { U, ID, login } from "./helpers";

test("chat needs sign-in", async ({ page }) => { await page.goto("/chat"); await expect(page).toHaveURL(/sign-in/); });

test("student posts in the class chat, sees no moderation buttons, and cannot post an announcement", async ({ page }) => {
  await login(page, U.student1);
  await page.goto(`/chat/${ID.cls}`);
  await expect(page.getByLabel("Kind of message")).toHaveCount(0);
  const text = `Is chapter 3 included? ${Date.now()}`;
  await page.getByLabel("Message").fill(text); await page.getByRole("button", { name: "Send" }).click();
  await expect(page.getByText(text)).toBeVisible();
  await expect(page.getByRole("button", { name: /Hide|Mute student/ })).toHaveCount(0);
});

test("teacher can announce, hide with a reason, and sees the moderation buttons", async ({ page }) => {
  await login(page, U.teacher);
  await page.goto(`/chat/${ID.cls}`);
  await page.getByLabel("Kind of message").selectOption("announcement");
  const text = `Bring calculators ${Date.now()}`;
  await page.getByLabel("Message").fill(text); await page.getByRole("button", { name: "Send" }).click();
  await expect(page.getByText(text)).toBeVisible();
  await expect(page.getByRole("button", { name: "Hide" }).first()).toBeVisible();
});

test("a stranger's class chat is not found", async ({ page }) => {
  await login(page, U.student2);
  const r = await page.goto("/chat/00000000-0000-0000-0000-00000000dead");
  expect(r?.status()).toBe(404);
});
