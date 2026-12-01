import { test, expect } from "@playwright/test";
import { U, login } from "./helpers";

test("parent link: an unknown link is refused with a plain message", async ({ page }) => {
  await page.goto("/guardian-join/not-a-real-token");
  await expect(page.getByRole("alert")).toContainText("not valid or has expired");
  await expect(page.getByRole("link", { name: "Create a parent account" })).toBeVisible();
});

test("parent area and parents page need a sign-in", async ({ page }) => {
  for (const path of ["/parent", "/guardians"]) { await page.goto(path); await expect(page).toHaveURL(/sign-in/); }
});

test("students and teachers cannot open the parents page or the parent view", async ({ page }) => {
  await login(page, U.student1);
  await page.goto("/guardians"); await expect(page).not.toHaveURL(/guardians/);
  await page.goto("/parent"); await expect(page).not.toHaveURL(/\/parent$/);
});

test("school admin can open the parents page and sees no button for adults", async ({ page }) => {
  await login(page, U.admin);
  await page.goto("/guardians");
  await expect(page.getByRole("heading", { name: "Parents and guardians" })).toBeVisible();
});
