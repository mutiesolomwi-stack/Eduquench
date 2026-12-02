import { test, expect } from "@playwright/test";

test("payout result and timeout callbacks answer 404 to a wrong secret and never reveal anything", async ({ request }) => {
  for (const p of ["result", "timeout"]) {
    const r = await request.post(`/api/daraja/not-the-secret/b2c/${p}`, { data: { Result: { ResultCode: 0, OriginatorConversationID: "x" } } });
    expect(r.status()).toBe(404); expect(await r.text()).toBe("");
  }
});
