import { serve } from "https://deno.land/std@0.168.0/http/server.ts"

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
}

serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders })

  try {
    const { prompt, mode = "chat" } = await req.json()
    if (!prompt) throw new Error("Prompt is required")

    const systemPrompt = mode === "search"
      ? "You are Dao Oracle AI inside the XIANOVA cultivation social app. Give concise, helpful answers in the user's language (Bengali, Banglish, Hindi, or English)."
      : "You are Dao Oracle AI, the intelligent cultivation assistant of XIANOVA. Help users with reels ideas, cultivation stages, sects, and general questions clearly and concisely."

    const mistralKeys = (Deno.env.get("MISTRAL_KEYS") || "").split(",").filter(Boolean)
    const openrouterKeys = (Deno.env.get("OPENROUTER_KEYS") || "").split(",").filter(Boolean)
    const geminiKeys = (Deno.env.get("GEMINI_KEYS") || "").split(",").filter(Boolean)

    const pool = [
      ...mistralKeys.sort(() => Math.random() - 0.5).map(k => ({ provider: "mistral", key: k.trim() })),
      ...openrouterKeys.sort(() => Math.random() - 0.5).map(k => ({ provider: "openrouter", key: k.trim() })),
      ...geminiKeys.sort(() => Math.random() - 0.5).map(k => ({ provider: "gemini", key: k.trim() })),
    ]

    for (const item of pool) {
      try {
        if (item.provider === "mistral") {
          const res = await fetch("https://api.mistral.ai/v1/chat/completions", {
            method: "POST",
            headers: { "Authorization": `Bearer ${item.key}`, "Content-Type": "application/json" },
            body: JSON.stringify({
              model: "mistral-small-latest",
              messages: [{ role: "system", content: systemPrompt }, { role: "user", content: prompt }],
              max_tokens: 450
            })
          })
          if (res.ok) {
            const data = await res.json()
            return new Response(JSON.stringify({ reply: data.choices[0].message.content, provider: "Mistral" }), { headers: { ...corsHeaders, "Content-Type": "application/json" } })
          }
        } else if (item.provider === "openrouter") {
          const res = await fetch("https://openrouter.ai/api/v1/chat/completions", {
            method: "POST",
            headers: { "Authorization": `Bearer ${item.key}`, "Content-Type": "application/json" },
            body: JSON.stringify({
              model: "meta-llama/llama-3.3-70b-instruct:free",
              messages: [{ role: "system", content: systemPrompt }, { role: "user", content: prompt }],
              max_tokens: 450
            })
          })
          if (res.ok) {
            const data = await res.json()
            return new Response(JSON.stringify({ reply: data.choices[0].message.content, provider: "OpenRouter" }), { headers: { ...corsHeaders, "Content-Type": "application/json" } })
          }
        } else if (item.provider === "gemini") {
          const res = await fetch(`https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent?key=${item.key}`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({
              contents: [{ parts: [{ text: `${systemPrompt}\n\nUser: ${prompt}` }] }]
            })
          })
          if (res.ok) {
            const data = await res.json()
            const text = data?.candidates?.[0]?.content?.parts?.[0]?.text
            if (text) return new Response(JSON.stringify({ reply: text, provider: "Gemini" }), { headers: { ...corsHeaders, "Content-Type": "application/json" } })
          }
        }
      } catch (_) {}
    }

    return new Response(JSON.stringify({ reply: "Dao Oracle is meditating right now. Please try again in a moment." }), { status: 503, headers: { ...corsHeaders, "Content-Type": "application/json" } })
  } catch (err) {
    return new Response(JSON.stringify({ error: err.message }), { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } })
  }
})
