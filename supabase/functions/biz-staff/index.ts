// Supabase Edge Function: biz-staff (nyansatek-misc project)
//
// Lets the OWNER of a business in one of the NYANSATEK business apps (Accounts, Hotel & Lodge,
// Church, Clinic, Gym, Pharmacy, Transport) add staff logins, change their role, switch them
// off and reset their passwords. Creating Supabase Auth users needs the service role key,
// which must never reach the browser, so it happens here.
//
// Staff sign in with a username. Behind the scenes their login email is
//   <username>@<app>.staff.nyansatek.systems
// which nobody ever has to type or receive mail at.
//
// Body: { action: 'create' | 'update' | 'reset', orgId, ... }
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const reply = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const authHeader = req.headers.get("Authorization") || "";
    const token = authHeader.replace(/^Bearer\s+/i, "");
    if (!token) return reply({ error: "Not signed in" }, 401);

    const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: who, error: whoErr } = await admin.auth.getUser(token);
    if (whoErr || !who?.user) return reply({ error: "Your session has ended. Sign in again." }, 401);

    const body = await req.json().catch(() => ({}));
    const orgId = String(body.orgId || "");
    const { data: me } = await admin.from("biz_members").select("org_id, app, is_owner, active")
      .eq("org_id", orgId).eq("user_id", who.user.id).maybeSingle();
    if (!me || !me.active || !me.is_owner) return reply({ error: "Only the owner can manage users" }, 403);
    const app = me.app as string;

    const roleOk = (r: unknown) => typeof r === "string" && r.trim().length > 0 && r.length <= 40;

    if (body.action === "create") {
      const name = String(body.name || "").trim();
      const username = String(body.username || "").trim().toLowerCase();
      const password = String(body.password || "");
      const role = String(body.role || "").trim();
      if (!name) return reply({ error: "Enter the person's name" }, 400);
      if (!/^[a-z0-9][a-z0-9._-]{2,29}$/.test(username))
        return reply({ error: "Username: 3 to 30 letters or numbers (dots, dashes allowed), no spaces" }, 400);
      if (password.length < 8) return reply({ error: "The password must be at least 8 characters" }, 400);
      if (!roleOk(role)) return reply({ error: "Choose a role" }, 400);
      const { data: taken } = await admin.from("biz_members").select("user_id").eq("app", app).ilike("username", username).maybeSingle();
      if (taken) return reply({ error: "That username is taken. Try adding part of your business name, e.g. ama.sunrise" }, 400);

      const { data: created, error: cErr } = await admin.auth.admin.createUser({
        email: `${username}@${app}.staff.nyansatek.systems`,
        password, email_confirm: true,
        user_metadata: { full_name: name, app, staff: true },
      });
      if (cErr || !created?.user) return reply({ error: `Could not create the login: ${cErr?.message}` }, 400);
      const { error: mErr } = await admin.from("biz_members").insert({
        org_id: orgId, user_id: created.user.id, app, role, is_owner: false,
        display_name: name, username, active: true, must_change_password: true,
      });
      if (mErr) {
        await admin.auth.admin.deleteUser(created.user.id).catch(() => {});
        return reply({ error: `Could not add the user: ${mErr.message}` }, 400);
      }
      return reply({ ok: true, userId: created.user.id, username });
    }

    const userId = String(body.userId || "");
    const { data: target } = await admin.from("biz_members").select("user_id, is_owner, username")
      .eq("org_id", orgId).eq("user_id", userId).maybeSingle();
    if (!target) return reply({ error: "User not found" }, 404);

    if (body.action === "update") {
      const patch: Record<string, unknown> = {};
      if (body.name !== undefined) patch.display_name = String(body.name).trim();
      if (body.role !== undefined) { if (!roleOk(body.role)) return reply({ error: "Choose a role" }, 400); patch.role = String(body.role).trim(); }
      if (body.active !== undefined) {
        if (target.is_owner) return reply({ error: "The owner's login cannot be switched off" }, 400);
        patch.active = !!body.active;
      }
      const { error } = await admin.from("biz_members").update(patch).eq("org_id", orgId).eq("user_id", userId);
      if (error) return reply({ error: error.message }, 400);
      return reply({ ok: true });
    }

    if (body.action === "reset") {
      if (target.is_owner) return reply({ error: "The owner resets their own password from the sign-in screen" }, 400);
      const password = String(body.password || "");
      if (password.length < 8) return reply({ error: "The password must be at least 8 characters" }, 400);
      const { error } = await admin.auth.admin.updateUserById(userId, { password });
      if (error) return reply({ error: error.message }, 400);
      await admin.from("biz_members").update({ must_change_password: true }).eq("org_id", orgId).eq("user_id", userId);
      return reply({ ok: true });
    }

    return reply({ error: "Unknown action" }, 400);
  } catch (err) {
    return reply({ error: String((err as Error)?.message || err) }, 500);
  }
});
