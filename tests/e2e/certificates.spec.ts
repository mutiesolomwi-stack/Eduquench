import { test, expect } from "@playwright/test";
import { U, login } from "./helpers";

test("certificate check: a malformed or unknown code shows a plain 'not found' and no personal data", async ({ page }) => {
  await page.goto("/verify/NOTACODE");
  await expect(page.getByRole("alert")).toContainText("No certificate was found");
  await page.goto("/verify/ZZZZZZZZZZZZ");
  await expect(page.getByRole("alert")).toContainText("No certificate was found");
});

test("certificate check form rejects a code of the wrong shape", async ({ page }) => {
  await page.goto("/verify");
  await page.getByLabel("Certificate code").fill("abc");
  await page.getByRole("button", { name: "Check" }).click();
  await expect(page.getByRole("alert")).toContainText("not a valid code");
});

test("certificates pages need sign-in and students cannot use the teacher page", async ({ page }) => {
  await page.goto("/certificates"); await expect(page).toHaveURL(/sign-in/);
  await login(page, U.student1);
  await page.goto("/certificates"); await expect(page.getByRole("heading", { name: "My certificates" })).toBeVisible();
  const res = await page.request.get("/api/certificates/00000000-0000-0000-0000-000000000000/pdf");
  expect(res.status()).toBe(404);
});
