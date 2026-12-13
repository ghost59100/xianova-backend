import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import nodemailer from "npm:nodemailer@6.9.13";

const JSON_HEADERS = { "Content-Type": "application/json" };
const encoder = new TextEncoder();

type HookPayload = {
  user?: { email?: string };
  email?: string;
  token?: string;
  email_data?: {
    email?: string;
    token?: string;
    email_action_type?: string;
    old_email?: string;
    new_email?: string;
  };
};

type GmailAccount = { user: string; pass: string };

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: JSON_HEADERS });
}

function parseJsonEnv<T>(name: string): T[] {
  try {
    const value = JSON.parse(Deno.env.get(name) || "[]");
    return Array.isArray(value) ? value : [];
  } catch (_err) {
    return [];
  }
}

function parseSecrets(raw: string | undefined): string[] {
  if (!raw) return [];
  const parts = raw.split(",").map((part) => part.trim()).filter(Boolean);
  const secrets: string[] = [];
  for (let i = 0; i < parts.length; i++) {
    const part = parts[i];
    if (part === "v1" && parts[i + 1]?.startsWith("whsec_")) {
      secrets.push(parts[++i].slice("whsec_".length));
    } else if (part.startsWith("v1,whsec_")) {
      secrets.push(part.slice("v1,whsec_".length));
    } else if (part.startsWith("whsec_")) {
      secrets.push(part.slice("whsec_".length));
    } else if (part !== "v1") {
      secrets.push(part);
    }
  }
  return secrets;
}

function base64ToBytes(base64: string): Uint8Array {
  const normalized = base64.replace(/-/g, "+").replace(/_/g, "/");
  const padded = normalized.padEnd(normalized.length + ((4 - (normalized.length % 4)) % 4), "=");
  const binary = atob(padded);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) {
    bytes[i] = binary.charCodeAt(i);
  }
  return bytes;
}

function constantTimeEqual(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff === 0;
}

async function verifySignature(
  rawBody: string,
  headers: Headers,
  rawSecrets: string
): Promise<boolean> {
  const secrets = parseSecrets(rawSecrets);
  if (secrets.length === 0) return false;

  const webhookId = headers.get("webhook-id");
  const webhookTimestamp = headers.get("webhook-timestamp");
  const webhookSignature = headers.get("webhook-signature");
  if (!webhookId || !webhookTimestamp || !webhookSignature) return false;

  const timestamp = Number(webhookTimestamp);
  if (!Number.isFinite(timestamp) || Math.abs(Date.now() / 1000 - timestamp) > 300) {
    return false;
  }

  const provided = webhookSignature
    .split(/\s+/)
    .map((signature) => signature.trim())
    .filter(Boolean)
    .map((signature) => (signature.startsWith("v1,") ? signature.slice(3) : signature));
  if (provided.length === 0) return false;

  const signedContent = encoder.encode(`${webhookId}.${webhookTimestamp}.${rawBody}`);

  for (const secret of secrets) {
    const key = await crypto.subtle.importKey(
      "raw",
      base64ToBytes(secret),
      { name: "HMAC", hash: "SHA-256" },
      false,
      ["sign"]
    );
    const digest = new Uint8Array(await crypto.subtle.sign("HMAC", key, signedContent));
    const expected = btoa(String.fromCharCode(...digest));
    for (const signature of provided) {
      if (constantTimeEqual(base64ToBytes(signature), base64ToBytes(expected))) {
        return true;
      }
    }
  }

  return false;
}

serve(async (req) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: JSON_HEADERS });
  }
  if (req.method !== "POST") {
    return json({ error: "Method not allowed" }, 405);
  }

  const rawBody = await req.text();
  const hookSecret = Deno.env.get("SEND_EMAIL_HOOK_SECRET") ??
    Deno.env.get("SEND_EMAIL_HOOK_SECRETS");

  if (hookSecret) {
    const valid = await verifySignature(rawBody, req.headers, hookSecret);
    if (!valid) {
      console.warn("Rejected send-email hook request with invalid signature");
      return json({ error: "Invalid webhook signature" }, 401);
    }
  } else {
    console.warn("SEND_EMAIL_HOOK_SECRET is not set; skipping signature verification");
  }

  let payload: HookPayload;
  try {
    payload = JSON.parse(rawBody) as HookPayload;
  } catch (_err) {
    return json({ error: "Invalid JSON payload" }, 400);
  }

  const emailData = payload.email_data ?? {};
  const userEmail = emailData.email ?? payload.user?.email ?? payload.email;
  const token = emailData.token ?? payload.token;

  if (!userEmail || !token) {
    return json({ error: "Missing email or token" }, 400);
  }

  const gmailAccounts = parseJsonEnv<GmailAccount>("GMAIL_ACCOUNTS_JSON");
  const resendKeys = parseJsonEnv<string>("RESEND_KEYS_JSON");

  const subject = `Your XIANOVA Verification Code: ${token}`;
  const html = `
    <div style="font-family:sans-serif;background:#08080F;color:#FFF;padding:24px;border-radius:12px;">
      <h2 style="color:#F5B942;margin-top:0;">XIANOVA Verification Code</h2>
      <p style="color:#CCC;">Your 6-digit cultivation OTP code is:</p>
      <div style="background:#12121F;border:1px solid #8A4FFF;padding:16px;border-radius:8px;text-align:center;margin:16px 0;">
        <span style="font-size:32px;font-weight:bold;letter-spacing:8px;color:#FFF;">${token}</span>
      </div>
      <p style="color:#888;font-size:12px;">Enter this 6-digit code inside the XIANOVA app.</p>
    </div>
  `;

  const shuffledGmail = [...gmailAccounts].sort(() => Math.random() - 0.5);
  for (const account of shuffledGmail) {
    try {
      const transporter = nodemailer.createTransport({
        host: "smtp.gmail.com",
        port: 465,
        secure: true,
        auth: { user: account.user, pass: account.pass }
      });
      await transporter.sendMail({
        from: `"XIANOVA" <${account.user}>`,
        to: userEmail,
        subject,
        html
      });
      return json({ success: true, provider: "gmail" });
    } catch (err) {
      console.error("Gmail send failed:", String(err));
    }
  }

  const shuffledResend = [...resendKeys].sort(() => Math.random() - 0.5);
  for (const key of shuffledResend) {
    try {
      const res = await fetch("https://api.resend.com/emails", {
        method: "POST",
        headers: {
          "Authorization": `Bearer ${key}`,
          "Content-Type": "application/json"
        },
        body: JSON.stringify({
          from: "XIANOVA <onboarding@resend.dev>",
          to: [userEmail],
          subject,
          html
        })
      });
      if (res.ok) {
        return json({ success: true, provider: "resend" });
      }
      console.error("Resend send failed:", res.status, await res.text());
    } catch (err) {
      console.error("Resend request failed:", String(err));
    }
  }

  return json({ error: "All email providers exhausted" }, 500);
});
