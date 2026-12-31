import { createClient } from "npm:@supabase/supabase-js@2.49.4";
const ORIGIN = "https://orbit.mloh606.workers.dev";
const REDIRECT = ORIGIN + "/reset-password.html";
const headers = {
  "Access-Control-Allow-Origin": ORIGIN,
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json",
  "Cache-Control": "no-store",
  "Vary": "Origin",
};
const respond = (status, message, accepted = false) =>
  new Response(JSON.stringify({ accepted, message }), { status, headers });
Deno.serve(async (req) => {
  if (req.headers.get("origin") && req.headers.get("origin") !== ORIGIN)
    return respond(403, "Origin not authorised.");
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers });
  if (req.method !== "POST") return respond(405, "Method not allowed.");
  try {
    const jwt = req.headers.get("authorization");
    if (!jwt?.startsWith("Bearer ")) return respond(401, "Sign in to ORBIT first.");
    const url = Deno.env.get("SUPABASE_URL"), key = Deno.env.get("SUPABASE_ANON_KEY"), secret = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    if (!url || !key || !secret) return respond(503, "Recovery service unavailable.");
    const caller = createClient(url, key, { global: { headers: { Authorization: jwt } }, auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false } });
    const { data: user, error: identityError } = await caller.auth.getUser(jwt.slice(7));
    if (identityError || !user.user) return respond(401, "Sign in to ORBIT first.");
    const body = await req.json();
    if (typeof body?.subsidiary !== "string" || !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(body.subsidiary) || typeof body.email !== "string" || !body.email.trim() || body.email.length > 254)
      return respond(400, "Select a registered account.");
    const { data: recipient, error: denied } = await caller.rpc("orbit_password_recovery_v1", { p_subsidiary: body.subsidiary, p_email: body.email });
    if (denied) {
      if (denied.code === "P0001" && /recently made|limit reached/.test(denied.message)) return respond(429, denied.message);
      return respond(403, "Recovery request not authorised. Check your administrator access and authenticator.");
    }
    if (!recipient?.email || typeof recipient.email !== "string") return respond(403, "Registered account not eligible.");
    // Privileged native link generation is invoked only after the caller's verified, scoped RPC.
    const privileged = createClient(url, secret, { auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false } });
    const { data: linkData, error } = await privileged.auth.admin.generateLink({ type: "recovery", email: recipient.email, options: { redirectTo: REDIRECT } });
    const token = linkData?.properties?.hashed_token;
    if (error || typeof token !== "string" || !token || linkData?.properties?.verification_type !== "recovery") {
      console.warn("orbit_password_recovery_generation_failed", { actor: user.user.id, status: error?.status, code: error?.code });
      return respond(error?.status === 429 ? 429 : 502, "Recovery link could not be generated. Wait before retrying.");
    }
    // Fragment avoids transmitting the bearer token in ordinary page requests or referrer headers.
    // No token is logged, stored in the audit register, or sent by email.
    const privateLink = REDIRECT + "#" + new URLSearchParams({type:"recovery",token_hash:token}).toString();
    const message = "Hi, please use the private link below to reset your ORBIT password.\n\n" + privateLink +
      "\n\nOnce completed, sign in with your new password: " + ORIGIN + "/\n\nPlease keep this single-use recovery link private.";
    console.info("orbit_password_recovery_link_generated", { actor: user.user.id, subsidiary: body.subsidiary });
    return respond(200, message, true);
  } catch {
    return respond(503, "Recovery service temporarily unavailable.");
  }
});
