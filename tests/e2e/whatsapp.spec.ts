import { test, expect } from "@playwright/test";

// Needs the app running. Webhook checks need WHATSAPP_APP_SECRET / WHATSAPP_VERIFY_TOKEN set on the server.
test("webhook refuses an unsigned message", async ({ request }) => {
  const r = await request.post("/api/whatsapp/webhook", { data: { entry: [] } });
  expect(r.status()).toBe(401);
});
test("webhook handshake refuses a wrong token", async ({ request }) => {
  const r = await request.get("/api/whatsapp/webhook?hub.mode=subscribe&hub.verify_token=wrong&hub.challenge=1");
  expect(r.status()).toBe(403);
});
