import { createClient } from "npm:@supabase/supabase-js@2.119.2";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
// Prefer the current key names; legacy fallbacks keep existing Supabase projects working.
const PUBLISHABLE_KEY = Deno.env.get("SUPABASE_PUBLISHABLE_KEY") ?? Deno.env.get("SUPABASE_ANON_KEY")!;
const SECRET_KEY = Deno.env.get("SUPABASE_SECRET_KEY") ?? Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const ALLOWED_ORIGINS = new Set([
  "https://inventra-stock-manager.quartzninja5.chatgpt.site",
  "https://markopolo200dollars.github.io",
  "http://localhost:5173",
]);
const headersFor = (origin: string | null) => ({
  "Access-Control-Allow-Origin": origin && ALLOWED_ORIGINS.has(origin) ? origin : "null",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Vary": "Origin",
});
const reply = (body: unknown, status: number, cors: Record<string, string>) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

Deno.serve(async (req: Request) => {
  const origin = req.headers.get("origin");
  const cors = headersFor(origin);
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
  if (req.method !== "POST") return reply({ error: "Method not allowed" }, 405, cors);
  if (!origin || !ALLOWED_ORIGINS.has(origin)) return reply({ error: "Origin not allowed" }, 403, cors);

  const authorization = req.headers.get("authorization");
  if (!authorization?.startsWith("Bearer ")) return reply({ error: "Sign in required" }, 401, cors);
  const caller = createClient(SUPABASE_URL, PUBLISHABLE_KEY, {
    global: { headers: { Authorization: authorization } },
    auth: { autoRefreshToken: false, persistSession: false },
  });
  const { data: authData, error: authError } = await caller.auth.getUser();
  const actor = authData.user;
  if (authError || !actor) return reply({ error: "Invalid or expired session" }, 401, cors);

  let input: { action?: string; organization_id?: string; email?: string };
  try { input = await req.json(); } catch { return reply({ error: "Invalid JSON body" }, 400, cors); }
  const organizationId = input.organization_id;
  if (!organizationId) return reply({ error: "Business workspace is required" }, 400, cors);

  const { data: actorMembership, error: membershipError } = await caller
    .from("memberships").select("role").eq("organization_id", organizationId).eq("user_id", actor.id).maybeSingle();
  if (membershipError) return reply({ error: "Could not verify workspace access" }, 500, cors);
  if (actorMembership?.role !== "admin") return reply({ error: "Administrator access required" }, 403, cors);

  if (input.action === "list") {
    const { data: rows, error } = await caller.from("memberships")
      .select("organization_id,user_id,email,role,created_at")
      .eq("organization_id", organizationId).order("created_at", { ascending: true });
    if (error) return reply({ error: "Could not load workspace members" }, 500, cors);
    return reply({ members: rows ?? [] }, 200, cors);
  }

  if (input.action !== "invite") return reply({ error: "Unsupported action" }, 400, cors);
  const email = String(input.email ?? "").trim().toLowerCase();
  if (email.length > 254 || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
    return reply({ error: "Enter a valid email address" }, 400, cors);
  }
  const { data: duplicate } = await caller.from("memberships").select("user_id")
    .eq("organization_id", organizationId).eq("email", email).maybeSingle();
  if (duplicate) return reply({ error: "This email is already a member of the workspace" }, 409, cors);

  const admin = createClient(SUPABASE_URL, SECRET_KEY, {
    auth: { autoRefreshToken: false, persistSession: false },
  });
  const { data: invited, error: inviteError } = await admin.auth.admin.inviteUserByEmail(email, {
    redirectTo: origin === "https://markopolo200dollars.github.io"
      ? `${origin}/inventra-stock-manager/`
      : origin,
  });
  if (inviteError || !invited.user) {
    return reply({ error: inviteError?.message ?? "Could not create the employee invitation" }, 400, cors);
  }
  const { error: attachError } = await admin.from("memberships").insert({
    organization_id: organizationId,
    user_id: invited.user.id,
    email,
    role: "employee",
  });
  if (attachError) {
    await admin.auth.admin.deleteUser(invited.user.id);
    return reply({ error: "Invitation could not be attached to the workspace" }, 500, cors);
  }
  return reply({ message: `Invitation sent to ${email}` }, 200, cors);
});

