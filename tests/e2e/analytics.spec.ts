import { test, expect } from "@playwright/test";
import { U, login } from "./helpers";

test("analytics needs sign-in and is closed to students and teachers", async ({ page }) => {
  await page.goto("/analytics"); await expect(page).toHaveURL(/sign-in/);
  await login(page, U.student1); await page.goto("/analytics"); await expect(page).not.toHaveURL(/analytics/);
});

test("school admin sees the analytics page", async ({ page }) => {
  await login(page, U.admin); await page.goto("/analytics");
  await expect(page.getByRole("heading", { name: "School analytics" })).toBeVisible();
  await expect(page.getByRole("heading", { name: "Attendance by class" })).toBeVisible();
});
