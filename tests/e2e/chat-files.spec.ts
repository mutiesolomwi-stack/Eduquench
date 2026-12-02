import { test, expect } from "@playwright/test";
import { U, ID, login } from "./helpers";

const PNG = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==", "base64");

test("student attaches a picture, classmates open it, and a program file is refused", async ({ page, browser }) => {
  await login(page, U.student1); await page.goto(`/chat/${ID.cls}`);
  await page.getByLabel("Message").fill(`diagram ${Date.now()}`);
  await page.getByLabel(/Attach a picture/).setInputFiles({ name: "diagram.png", mimeType: "image/png", buffer: PNG });
  await page.getByRole("button", { name: "Send" }).click();
  const link = page.getByRole("link", { name: "diagram.png" }).first(); await expect(link).toBeVisible();
  const href = await link.getAttribute("href");
  const other = await browser.newPage(); await login(other, U.student2);
  const res = await other.request.get(href!); expect(res.status()).toBe(200); expect(res.headers()["content-type"]).toBe("image/png"); expect(res.headers()["x-content-type-options"]).toBe("nosniff");
  await page.getByLabel("Message").fill("bad file");
  await page.getByLabel(/Attach a picture/).setInputFiles({ name: "photo.png", mimeType: "image/png", buffer: Buffer.from("MZ not really a png") });
  await page.getByRole("button", { name: "Send" }).click();
  await expect(page.getByRole("alert")).toContainText("Only pictures");
});

test("a file link needs sign-in and unknown ids are 404", async ({ request, page }) => {
  expect((await request.get("/api/chat-files/00000000-0000-0000-0000-00000000dead")).status()).toBe(403);
  await login(page, U.student1);
  expect((await page.request.get("/api/chat-files/00000000-0000-0000-0000-00000000dead")).status()).toBe(404);
});
