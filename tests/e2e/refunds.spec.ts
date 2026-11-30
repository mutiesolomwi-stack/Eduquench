import { test, expect } from "@playwright/test";
import { U, login } from "./helpers";

test("refunds: an unknown or foreign receipt gets the same generic answer, and bad input is rejected", async ({ page }) => {
  await login(page, U.student1);
  await page.goto("/refunds");
  await page.getByLabel("M-Pesa code of the payment").fill("ZZZ9X8Y7W6");
  await page.getByLabel(/Amount to refund/).fill("100");
  await page.getByLabel("Why").fill("paid by mistake");
  await page.getByRole("button", { name: "Request refund" }).click();
  await expect(page.getByRole("alert")).toContainText("not found, or you cannot request");
  await page.getByLabel("M-Pesa code of the payment").fill("bad");
  await page.getByLabel(/Amount to refund/).fill("100");
  await page.getByLabel("Why").fill("paid by mistake");
  await page.getByRole("button", { name: "Request refund" }).click();
  await expect(page.getByRole("alert")).toContainText("Enter the M-Pesa code");
});

test("refunds: students never see approval or payout buttons", async ({ page }) => {
  await login(page, U.student1);
  await page.goto("/refunds");
  await expect(page.getByRole("button", { name: /Give final approval|Mark paid|Approve/ })).toHaveCount(0);
});
