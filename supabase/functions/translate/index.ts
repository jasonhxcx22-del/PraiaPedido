// PraiaPedido — Supabase Edge Function: translate
// Deploy no painel do Supabase: Edge Functions -> Create Function ("translate")
// Configure o secret GEMINI_API_KEY nas configurações da Edge Function.

const CORS_HEADERS: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json; charset=utf-8"
};

function jsonResponse(body: Record<string, unknown>, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: CORS_HEADERS });
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: CORS_HEADERS });
  }
  if (req.method !== "POST") {
    return jsonResponse({ ok: false, error: "Method not allowed" }, 405);
  }

  const apiKey = Deno.env.get("GEMINI_API_KEY");
  if (!apiKey) {
    return jsonResponse({ ok: false, error: "GEMINI_API_KEY não configurada." }, 503);
  }

  let body: Record<string, unknown>;
  try {
    body = await req.json();
  } catch {
    return jsonResponse({ ok: false, error: "JSON inválido." }, 400);
  }

  const mode = String(body.mode || "");
  let prompt = "";

  if (mode === "menu_item") {
    const nome = String(body.nome || "").trim().slice(0, 120);
    const desc = String(body.desc || "").trim().slice(0, 300);
    if (!nome) {
      return jsonResponse({ ok: false, error: "Nome do item é obrigatório." }, 400);
    }
    prompt = [
      "Você é um tradutor gastronômico especializado em cardápios de quiosques e barracas de praia brasileiros.",
      "Traduza o item abaixo do Português para Inglês americano natural e Espanhol natural para turistas.",
      "Regras críticas: NUNCA faça traduções literais estranhas (ex: 'Isca de Peixe' = 'Crispy Breaded Fish Strips' / 'Tiras de Pescado Empanizado', jamais 'Fish Bait'; mantenha termos icônicos como 'Caipirinha' / 'Açaí' / 'Moqueca' com explicação natural quando útil).",
      `Nome (PT): ${nome}`,
      `Descrição (PT): ${desc || "(sem descrição)"}`,
      'Responda APENAS com um JSON válido no formato: {"nome_en":"...","desc_en":"...","nome_es":"...","desc_es":"..."}'
    ].join("\n");
  } else if (mode === "obs_to_pt") {
    const text = String(body.text || "").trim().slice(0, 240);
    const rawLang = String(body.lang || "en").toLowerCase();
    const lang = rawLang === "es" ? "Espanhol" : "Inglês";
    if (!text) {
      return jsonResponse({ ok: false, error: "Texto da observação é obrigatório." }, 400);
    }
    prompt = [
      `Traduza esta observação de pedido de um turista (${lang}) para Português brasileiro curto, direto e claro para a cozinha/bar (KDS).`,
      "Mantenha fielmente alergias, restrições, ponto da carne, gelo, açúcar e detalhes de preparo.",
      `Observação: ${text}`,
      'Responda APENAS com um JSON válido no formato: {"pt":"..."}'
    ].join("\n");
  } else if (mode === "suggest_upsells") {
    const rawMenu = Array.isArray(body.menu) ? body.menu.slice(0, 60) : [];
    const salesSummary = (body.salesSummary && typeof body.salesSummary === "object") ? body.salesSummary : {};
    if (rawMenu.length < 2) {
      return jsonResponse({ ok: false, error: "Cardápio precisa de pelo menos 2 itens." }, 400);
    }
    const compactMenu = rawMenu.map((m: Record<string, unknown>) => ({
      id: String(m.id || ""),
      nome: String(m.nome || "").slice(0, 80),
      cat: String(m.cat || ""),
      setor: String(m.set || m.setor || ""),
      preco: Number(m.preco || 0),
      custo: Number(m.custo || 0),
      estoque: Number(m.estoque || 0)
    }));
    prompt = [
      "Você é um consultor especialista em receita e engenharia de cardápio para barracas de praia e quiosques no Brasil.",
      "Analise o cardápio (preço, custo, margem, setor, estoque) e o resumo de vendas abaixo para criar de 5 a 7 regras dinâmicas de Order Bump / Combo que aumentam o ticket médio sem dar prejuízo.",
      "Tipos permitidos de regra (`tipo`):",
      "1. `double`: Dose Dupla no mesmo item (requer `gatilho_item_id = oferta_item_id`, bom para drinks/bebidas de alta margem e estoque >= 2).",
      "2. `bebida_comida`: Quando o cliente pediu APENAS bebidas (sem comida), oferecer um petisco/porção (`gatilho_item_id = null`).",
      "3. `comida_bebida`: Quando o cliente pediu comida/porção sem nenhuma bebida, oferecer uma bebida gelada (`gatilho_item_id = null`).",
      "4. `item_combo`: Quando pedir `gatilho_item_id`, oferecer `oferta_item_id` (diferente do gatilho) baseado em o que sai junto ou margem.",
      "5. `cat_combo`: Quando pedir qualquer item da categoria `gatilho_cat` (ex: 'Pratos'), oferecer `oferta_item_id` (ex: Sobremesa).",
      "Regras obrigatórias:",
      "- Use EXATAMENTE os `id` e nomes de categoria existentes no cardápio.",
      "- Nunca sugira item com estoque <= 0 e garanta margem residual mínima de 25% após o desconto (`preco_oferta >= custo * 1.35`, evitando prejuízo).",
      "- No campo `motivo`, escreva para o dono pensando em lucro real e giro (ex: por que a combinação sobe o ticket sem canibalizar vendas à vista; não invente valores financeiros pois a tela calcula automaticamente).",
      "- Varie os tipos e inclua faixas horárias úteis (`hora_inicio` e `hora_fim` entre 0 e 23, ex: 8..11 manhã ou 12..18 almoço/tarde ou 0..23 o dia todo).",
      `Cardápio: ${JSON.stringify(compactMenu)}`,
      `Resumo de vendas: ${JSON.stringify(salesSummary)}`,
      'Responda APENAS JSON válido no formato: {"rules":[{"tipo":"...","gatilho_item_id":"uuid ou null","gatilho_cat":"","oferta_item_id":"uuid","desc_pct":15,"hora_inicio":0,"hora_fim":23,"prioridade":80,"titulo":"título curto para o cliente","motivo":"justificativa curta de margem/horário para o dono"}]}'
    ].join("\n");
  } else {
    return jsonResponse({ ok: false, error: "Modo inválido." }, 400);
  }

  try {
    const res = await fetch(
      `https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent?key=${encodeURIComponent(apiKey)}`,
      {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          contents: [{ parts: [{ text: prompt }] }],
          generationConfig: {
            temperature: 0.2,
            responseMimeType: "application/json"
          }
        })
      }
    );

    if (!res.ok) {
      const errTxt = await res.text();
      return jsonResponse({ ok: false, error: `Gemini error ${res.status}: ${errTxt.slice(0, 180)}` }, 502);
    }

    const data = await res.json();
    const rawText = data?.candidates?.[0]?.content?.parts?.[0]?.text || "";
    const parsed = JSON.parse(rawText);

    if (mode === "menu_item") {
      return jsonResponse({
        ok: true,
        nome_en: String(parsed.nome_en || "").trim(),
        desc_en: String(parsed.desc_en || "").trim(),
        nome_es: String(parsed.nome_es || "").trim(),
        desc_es: String(parsed.desc_es || "").trim()
      });
    }

    if (mode === "suggest_upsells") {
      const allowedTypes = new Set(["double", "bebida_comida", "comida_bebida", "item_combo", "cat_combo"]);
      const rawMenu = Array.isArray(body.menu) ? body.menu : [];
      const validIds = new Set(rawMenu.map((m: Record<string, unknown>) => String(m.id || "")));
      const cleanRules = (Array.isArray(parsed.rules) ? parsed.rules : [])
        .filter((r: Record<string, unknown>) => allowedTypes.has(String(r.tipo || "")) && validIds.has(String(r.oferta_item_id || "")))
        .slice(0, 8)
        .map((r: Record<string, unknown>, idx: number) => {
          const tipo = String(r.tipo);
          const ofertaId = String(r.oferta_item_id);
          const gIdRaw = r.gatilho_item_id ? String(r.gatilho_item_id) : "";
          const gatilhoItemId = tipo === "double"
            ? ofertaId
            : (tipo === "item_combo" && validIds.has(gIdRaw) && gIdRaw !== ofertaId ? gIdRaw : null);
          return {
            tipo,
            gatilho_item_id: gatilhoItemId,
            gatilho_cat: tipo === "cat_combo" ? String(r.gatilho_cat || "").trim().slice(0, 60) : "",
            oferta_item_id: ofertaId,
            desc_pct: Math.max(5, Math.min(70, Math.round(Number(r.desc_pct || 15)))),
            hora_inicio: Math.max(0, Math.min(23, Math.round(Number(r.hora_inicio ?? 0)))),
            hora_fim: Math.max(0, Math.min(23, Math.round(Number(r.hora_fim ?? 23)))),
            prioridade: Math.max(1, Math.min(100, Math.round(Number(r.prioridade || (90 - idx * 5))))),
            titulo: String(r.titulo || "").trim().slice(0, 80),
            motivo: String(r.motivo || "").trim().slice(0, 200)
          };
        });
      return jsonResponse({ ok: true, rules: cleanRules });
    }

    return jsonResponse({
      ok: true,
      pt: String(parsed.pt || "").trim()
    });
  } catch (err) {
    return jsonResponse({ ok: false, error: String(err) }, 500);
  }
});
