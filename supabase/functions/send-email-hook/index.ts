import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import nodemailer from "npm:nodemailer@6.9.13";

serve(async (req) => {
  try {
    const payload = await req.json();
    const userEmail = payload?.user?.email;
    const token = payload?.email_data?.token;

    if (!userEmail || !token) {
      return new Response(JSON.stringify({ error: "Missing email or token" }), { status: 400 });
    }

    const GMAIL_ACCOUNTS = JSON.parse(Deno.env.get("GMAIL_ACCOUNTS_JSON") || "[]");
    const RESEND_KEYS = JSON.parse(Deno.env.get("RESEND_KEYS_JSON") || "[]");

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

    const shuffledGmail = [...GMAIL_ACCOUNTS].sort(() => Math.random() - 0.5);
    for (const acc of shuffledGmail) {
      try {
        const transporter = nodemailer.createTransport({
          host: "smtp.gmail.com",
          port: 465,
          secure: true,
          auth: { user: acc.user, pass: acc.pass }
        });
        await transporter.sendMail({
          from: `"XIANOVA" <${acc.user}>`,
          to: userEmail,
          subject,
          html
        });
        return new Response(JSON.stringify({ success: true, provider: "gmail" }), {
          status: 200,
          headers: { "Content-Type": "application/json" }
        });
      } catch (_e) {}
    }

    const shuffledResend = [...RESEND_KEYS].sort(() => Math.random() - 0.5);
    for (const key of shuffledResend) {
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
        return new Response(JSON.stringify({ success: true, provider: "resend" }), {
          status: 200,
          headers: { "Content-Type": "application/json" }
        });
      }
    }

    return new Response(JSON.stringify({ error: "All email providers exhausted" }), { status: 500 });
  } catch (err) {
    return new Response(JSON.stringify({ error: String(err) }), { status: 500 });
  }
});
