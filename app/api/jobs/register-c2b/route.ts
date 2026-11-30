import { NextResponse, type NextRequest } from "next/server";
import { authorisedJob, denied } from "@/lib/jobs";
import { need } from "@/lib/env";
import { registerUrlBody, urlIsRegistrable } from "@/lib/payments/c2b";
import { registerC2bUrls } from "@/lib/payments/daraja-client";

/** Run once after deploy: `curl -X POST -H "Authorization: Bearer $CRON_SECRET" $APP_URL/api/jobs/register-c2b`. */
export async function POST(req: NextRequest) {
  if (!authorisedJob(req)) return denied();
  const body = registerUrlBody(need("DARAJA_SHORTCODE"), need("APP_URL"), need("DARAJA_CALLBACK_SECRET"));
  if (!urlIsRegistrable(body.ConfirmationURL) || !urlIsRegistrable(body.ValidationURL)) return NextResponse.json({ error: "url_contains_forbidden_word" }, { status: 422 });
  return NextResponse.json(await registerC2bUrls(body));
}
