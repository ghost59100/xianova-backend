#!/usr/bin/env node
import { createHmac, randomBytes } from "node:crypto";
import { writeFileSync } from "node:fs";

const PROJECT_REF = process.env.PROJECT_REF || "pykhpekuzasicopdfhud";
const ACCESS_TOKEN = process.env.SUPABASE_ACCESS_TOKEN;
const HOOK_URI =
  process.env.HOOK_URI || `https://${PROJECT_REF}.supabase.co/functions/v1/send-email-hook`;
const SECRET_FILE = process.env.HOOK_SECRET_FILE || "/tmp/send-email-hook-secret";
const API_BASE = "https://api.supabase.com/v1";
const verifyOnly = process.argv.includes("--verify");

if (!ACCESS_TOKEN) {
  console.error("SUPABASE_ACCESS_TOKEN is required");
  process.exit(1);
}

async function api(path, init = {}) {
  const res = await fetch(`${API_BASE}${path}`, {
    ...init,
    headers: {
      Authorization: `Bearer ${ACCESS_TOKEN}`,
      "Content-Type": "application/json",
      ...(init.headers || {})
    }
  });
  const text = await res.text();
  let body = {};
  if (text) {
    try {
      body = JSON.parse(text);
    } catch (_err) {
      body = text;
    }
  }
  if (!res.ok) {
    const detail = typeof body === "string" ? body : JSON.stringify(body);
    throw new Error(`${init.method || "GET"} ${path} -> ${res.status}: ${detail}`);
  }
  return body;
}

function parseSecrets(raw) {
  if (!raw || typeof raw !== "string") return [];
  const parts = raw.split(",").map((part) => part.trim()).filter(Boolean);
  const secrets = [];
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

function canonicalSecret(raw) {
  const [secret] = parseSecrets(raw);
  return secret ? `v1,whsec_${secret}` : "";
}

async function getAuthConfig() {
  return await api(`/projects/${PROJECT_REF}/config/auth`);
}

function describeConfig(config) {
  const secrets = parseSecrets(config.hook_send_email_secrets);
  return {
    enabled: config.hook_send_email_enabled === true,
    uri: config.hook_send_email_uri || "",
    secretCount: secrets.length
  };
}

async function assertConfig(expectedSecret) {
  const config = await getAuthConfig();
  const state = describeConfig(config);
  console.log(
    `Auth hook config: enabled=${state.enabled} uri=${state.uri || "(unset)"} secrets=${state.secretCount}`
  );
  if (!state.enabled) throw new Error("hook_send_email_enabled is not true");
  if (state.uri !== HOOK_URI) {
    throw new Error(`hook_send_email_uri is ${state.uri || "(unset)"}, expected ${HOOK_URI}`);
  }
  if (expectedSecret && !parseSecrets(config.hook_send_email_secrets).includes(expectedSecret)) {
    throw new Error("Auth hook secret does not match the edge function secret");
  }
}

async function assertFunctionSecurity(secret) {
  const unsignedBody = JSON.stringify({ user: {}, email_data: {} });
  let unsignedStatus = 0;
  for (let attempt = 1; attempt <= 5; attempt++) {
    const res = await fetch(HOOK_URI, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: unsignedBody
    });
    unsignedStatus = res.status;
    if (unsignedStatus === 401) break;
    await new Promise((resolve) => setTimeout(resolve, 3000));
  }
  if (unsignedStatus !== 401) {
    throw new Error(`Expected unsigned request to be rejected with 401, got ${unsignedStatus}`);
  }

  const webhookId = `verify-${Date.now()}`;
  const webhookTimestamp = Math.floor(Date.now() / 1000).toString();
  const signature = createHmac("sha256", Buffer.from(secret, "base64"))
    .update(`${webhookId}.${webhookTimestamp}.${unsignedBody}`)
    .digest("base64");
  const signed = await fetch(HOOK_URI, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "webhook-id": webhookId,
      "webhook-timestamp": webhookTimestamp,
      "webhook-signature": `v1,${signature}`
    },
    body: unsignedBody
  });
  const signedBody = await signed.text();
  if (signed.status !== 400) {
    throw new Error(`Expected signed invalid payload to return 400, got ${signed.status}: ${signedBody}`);
  }
  console.log("Edge function security: unsigned=401, signed=400");
}

async function main() {
  if (verifyOnly) {
    const config = await getAuthConfig();
    const secret = canonicalSecret(config.hook_send_email_secrets);
    await assertConfig(secret ? parseSecrets(secret)[0] : "");
    if (!secret) throw new Error("Auth hook has no secret configured");
    await assertFunctionSecurity(parseSecrets(secret)[0]);
    return;
  }

  const config = await getAuthConfig();
  const state = describeConfig(config);
  let secret = canonicalSecret(config.hook_send_email_secrets);
  if (!secret) {
    secret = `v1,whsec_${randomBytes(32).toString("base64")}`;
  }

  const needsPatch = !state.enabled || state.uri !== HOOK_URI || state.secretCount === 0;
  if (needsPatch) {
    await api(`/projects/${PROJECT_REF}/config/auth`, {
      method: "PATCH",
      body: JSON.stringify({
        hook_send_email_enabled: true,
        hook_send_email_uri: HOOK_URI,
        hook_send_email_secrets: secret
      })
    });
    console.log(`Updated send-email auth hook -> ${HOOK_URI}`);
  } else {
    console.log(`Send-email auth hook already enabled -> ${state.uri}`);
  }

  await api(`/projects/${PROJECT_REF}/secrets`, {
    method: "POST",
    body: JSON.stringify([{ name: "SEND_EMAIL_HOOK_SECRET", value: secret }])
  });
  writeFileSync(SECRET_FILE, secret, { mode: 0o600 });
  console.log("Synced SEND_EMAIL_HOOK_SECRET to the edge function");

  await assertConfig(parseSecrets(secret)[0]);
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : String(err));
  process.exit(1);
});
