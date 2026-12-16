/**
 * PraiaPedido — Cliente Supabase (Produção) + Perfis (Dono/Atendente/Cozinha) + Realtime + Fila Offline 4G
 *
 * - Usa APENAS a Publishable key (nunca secret/service_role)
 * - Perfis reais validados por RLS no banco: dono, atendente, cozinha
 * - Convites por e-mail autorizado + link para WhatsApp (?convite=TOKEN)
 * - Cliente (banhista) opera exclusivamente via RPCs validadas por token
 * - Fila offline com idempotency_key para tolerância ao 4G fraco da praia
 */
(function (global) {
  "use strict";

  var SUPABASE_URL = "https://mnzksffcymgegugivhpm.supabase.co";
  var SUPABASE_PUBLISHABLE_KEY = "sb_publishable_vCrB2R-IVuJyPHmfgxZT5g_OqxH9ERn";
  var QUEUE_KEY = "pp_offline_queue_v1";

  var sb = null;
  var realtimeChannel = null;
  var flushing = false;
  var queueListeners = [];

  function initClient() {
    if (sb) return sb;
    if (global.supabase && typeof global.supabase.createClient === "function") {
      sb = global.supabase.createClient(SUPABASE_URL, SUPABASE_PUBLISHABLE_KEY, {
        auth: {
          persistSession: true,
          autoRefreshToken: true,
          detectSessionInUrl: true
        }
      });
    }
    return sb;
  }

  function isAvailable() {
    return !!initClient();
  }

  function loadQueue() {
    try {
      var raw = localStorage.getItem(QUEUE_KEY);
      return raw ? JSON.parse(raw) : [];
    } catch (e) {
      return [];
    }
  }

  function saveQueue(q) {
    try { localStorage.setItem(QUEUE_KEY, JSON.stringify(q)); } catch (e) {}
    queueListeners.forEach(function (fn) { try { fn(q.length); } catch (e) {} });
  }

  function getPendingQueueCount() {
    return loadQueue().length;
  }

  function onQueueChange(fn) {
    queueListeners.push(fn);
  }

  function genIdempotencyKey() {
    return "idk-" + Date.now().toString(36) + "-" + Math.random().toString(36).slice(2, 10);
  }

  function isNetworkError(err) {
    if (!navigator.onLine) return true;
    var msg = String((err && (err.message || err.details)) || err || "").toLowerCase();
    return msg.indexOf("failed to fetch") !== -1 ||
      msg.indexOf("network") !== -1 ||
      msg.indexOf("load failed") !== -1 ||
      msg.indexOf("fetch") !== -1;
  }

  // ---- Auth (Dono / Atendente / Cozinha) ----

  async function getSession() {
    var client = initClient();
    if (!client) return null;
    var res = await client.auth.getSession();
    return res.data ? res.data.session : null;
  }

  async function signUp(email, password, barracaNome, gsCount, inviteToken, memberNome) {
    var client = initClient();
    if (!client) throw new Error("Biblioteca Supabase indisponível (sem internet).");
    var res = await client.auth.signUp({ email: email, password: password });
    if (res.error) throw res.error;
    if (res.data && res.data.session) {
      if (inviteToken) {
        await claimMyMembership(inviteToken, memberNome);
      } else {
        // Verifica primeiro se já existe convite autorizado por e-mail
        var claimed = await claimMyMembership(null, memberNome);
        if (!claimed || !claimed.has_barraca) {
          await ensureOwnerBarraca(barracaNome, gsCount);
        }
      }
    }
    return res.data;
  }

  async function signIn(email, password, inviteToken, memberNome) {
    var client = initClient();
    if (!client) throw new Error("Biblioteca Supabase indisponível (sem internet).");
    var res = await client.auth.signInWithPassword({ email: email, password: password });
    if (res.error) throw res.error;
    if (inviteToken) {
      await claimMyMembership(inviteToken, memberNome);
    }
    return res.data;
  }

  async function signOut() {
    unsubscribeRealtime();
    var client = initClient();
    if (!client) return;
    await client.auth.signOut();
  }

  async function ensureOwnerBarraca(nome, gsCount) {
    var client = initClient();
    var res = await client.rpc("setup_owner_barraca", {
      p_nome: nome || "Minha Barraca",
      p_gs: Number(gsCount) || 20
    });
    if (res.error) throw res.error;
    return res.data;
  }

  // ---- Convites & Vínculo de Equipe ----

  async function getInvitePreview(token) {
    var client = initClient();
    if (!client) return { ok: false, error: "Sem conexão com o servidor." };
    var res = await client.rpc("get_invite_preview", { p_token: token });
    if (res.error) return { ok: false, error: res.error.message };
    return res.data;
  }

  async function claimMyMembership(token, nome) {
    var client = initClient();
    if (!client) return null;
    var res = await client.rpc("claim_my_membership", {
      p_token: token || null,
      p_nome: nome || null
    });
    if (res.error) {
      // Compatibilidade se o usuário ainda não rodou migration_roles.sql
      var msg = String(res.error.message || "");
      if (msg.indexOf("claim_my_membership") !== -1) return null;
      throw res.error;
    }
    return res.data;
  }

  // ---- Carregamento do Estado conforme o Perfil (dono | atendente | cozinha) ----

  async function loadOwnerState(fallbackNome, fallbackGs, inviteToken, memberNome) {
    var client = initClient();
    if (!client) throw new Error("Supabase offline.");

    var session = await getSession();
    var userEmail = session && session.user ? session.user.email : "";

    var myRole = "dono";
    var myNome = userEmail ? userEmail.split("@")[0] : "Dono";
    var targetBarracaId = null;

    // 1. Tenta vincular convites pendentes e descobrir o cargo real no banco
    var claim = null;
    try {
      claim = await claimMyMembership(inviteToken, memberNome);
    } catch (e) {
      claim = null;
    }

    if (claim && claim.ok === false && claim.error) {
      throw new Error(claim.error);
    }

    if (claim && claim.has_barraca) {
      myRole = claim.role || "dono";
      myNome = claim.nome || myNome;
      targetBarracaId = claim.barraca_id;
    }

    // 2. Busca a barraca correspondente
    var bQuery = client.from("barracas").select("*");
    if (targetBarracaId) bQuery = bQuery.eq("id", targetBarracaId);
    var bRes = await bQuery.limit(1);
    if (bRes.error) throw bRes.error;

    var bar = (bRes.data && bRes.data[0]) || null;
    if (!bar) {
      // Usuário novo criando sua própria barraca (vira Dono)
      bar = await ensureOwnerBarraca(fallbackNome || "Barraca Sol & Mar", fallbackGs || 20);
      myRole = "dono";
    }

    // 3. Carrega apenas as tabelas permitidas para o cargo (RLS no banco também reforça!)
    var baseQueries = [
      client.from("menu_items").select("*").eq("barraca_id", bar.id).order("created_at", { ascending: true }),
      client.from("comandas").select("*").eq("barraca_id", bar.id).eq("aberta", true).order("gs", { ascending: true }),
      client.from("pedidos").select("*").eq("barraca_id", bar.id).order("em", { ascending: true })
    ];

    if (myRole === "dono") {
      baseQueries.push(
        client.from("historico_vendas").select("*").eq("barraca_id", bar.id).order("fechada_em", { ascending: false }).limit(200),
        client.from("estoque_log").select("*").eq("barraca_id", bar.id).order("ts", { ascending: false }).limit(120),
        client.from("barraca_membros").select("*").eq("barraca_id", bar.id).order("created_at", { ascending: true }),
        client.from("barraca_convites").select("*").eq("barraca_id", bar.id).eq("usado", false).order("created_at", { ascending: false }),
        client.from("upsell_rules").select("*").eq("barraca_id", bar.id).order("prioridade", { ascending: false }).order("created_at", { ascending: false })
      );
    }

    var results = await Promise.all(baseQueries);
    // Primeiras 3 são obrigatórias; membros/convites podem não existir antes da migração
    for (var idx = 0; idx < 3; idx++) {
      if (results[idx].error) throw results[idx].error;
    }

    var menu = (results[0].data || []).filter(function (m) { return m.ativo !== false; }).map(function (m) {
      return {
        id: m.id,
        cat: m.cat,
        set: m.setor,
        nome: m.nome,
        desc: m.descr || "",
        nomeEn: m.nome_en || "",
        descEn: m.descr_en || "",
        nomeEs: m.nome_es || "",
        descEs: m.descr_es || "",
        preco: Number(m.preco),
        custo: Number(m.custo || 0),
        estoque: Number(m.estoque || 0),
        minimo: Number(m.minimo || 0),
        doubleAtivo: !!m.double_ativo,
        doublePct: Number(m.double_desc_pct || 35),
        bumpAtivo: !!m.bump_ativo,
        bumpPct: Number(m.bump_desc_pct || 15)
      };
    });

    var comMap = {};
    (results[1].data || []).forEach(function (c) {
      comMap[c.id] = {
        id: c.id,
        gs: Number(c.gs),
        aberta: !!c.aberta,
        abertaEm: new Date(c.aberta_em).getTime(),
        tok: c.tok,
        pin: String(c.pin || "").trim(),
        pess: c.pess || {},
        pagos: Array.isArray(c.pagos) ? c.pagos : [],
        ch: c.ch || {}
      };
    });

    var pedMap = {};
    (results[2].data || []).forEach(function (p) {
      var isToday = new Date(p.em).toDateString() === new Date().toDateString();
      if (comMap[p.comanda_id] || isToday) {
        pedMap[p.id] = {
          id: p.id,
          com: p.comanda_id,
          gs: Number(p.gs),
          pid: p.pid,
          pn: p.pn,
          por: p.por,
          obs: p.obs || "",
          obsOrig: p.obs_orig || "",
          obsLang: p.obs_lang || "pt",
          em: new Date(p.em).getTime(),
          ph: p.pronto_em ? new Date(p.pronto_em).getTime() : null,
          itens: Array.isArray(p.itens) ? p.itens : []
        };
      }
    });

    var historico = [];
    var estLog = [];
    var membros = [];
    var convites = [];
    var upsellRules = [];

    if (myRole === "dono") {
      if (results[3] && !results[3].error) {
        historico = (results[3].data || []).map(function (h) {
          return {
            id: h.id,
            gs: Number(h.gs),
            clienteNome: h.cliente_nome,
            subtotal: Number(h.subtotal),
            taxa: Number(h.taxa || 0),
            total: Number(h.total),
            pagamento: h.pagamento || "pix",
            fechadaEm: new Date(h.fechada_em).getTime(),
            itens: Array.isArray(h.itens) ? h.itens : []
          };
        });
      }
      if (results[4] && !results[4].error) {
        estLog = (results[4].data || []).map(function (e) {
          return {
            id: e.id,
            ts: new Date(e.ts).getTime(),
            mid: e.menu_item_id,
            nome: e.nome,
            tipo: e.tipo,
            qtd: Number(e.qtd),
            saldo: Number(e.saldo),
            obs: e.obs || ""
          };
        });
      }
      if (results[5] && !results[5].error) {
        membros = results[5].data || [];
      }
      if (results[6] && !results[6].error) {
        convites = results[6].data || [];
      }
      if (results[7] && !results[7].error) {
        upsellRules = (results[7].data || []).map(function (r) {
          return {
            id: r.id,
            ativo: !!r.ativo,
            prioridade: Number(r.prioridade || 50),
            tipo: r.tipo,
            gatilhoItemId: r.gatilho_item_id || null,
            gatilhoCat: r.gatilho_cat || "",
            ofertaItemId: r.oferta_item_id,
            descPct: Number(r.desc_pct || 15),
            horaInicio: Number(r.hora_inicio == null ? 0 : r.hora_inicio),
            horaFim: Number(r.hora_fim == null ? 23 : r.hora_fim),
            titulo: r.titulo || "",
            motivo: r.motivo || "",
            origem: r.origem || "manual"
          };
        });
      }
    }

    return {
      barraca_id: bar.id,
      slug: bar.slug,
      myRole: myRole,
      myNome: myNome,
      myEmail: userEmail,
      myUserId: session && session.user ? session.user.id : null,
      cfg: {
        nome: bar.nome,
        gs: Number(bar.gs_count || 20),
        pin: String(bar.staff_pin || "1234").trim(),
        pal: bar.pal || "4",
        menu: menu
      },
      com: comMap,
      ped: pedMap,
      historico: historico,
      estLog: estLog,
      membros: membros,
      convites: convites,
      upsellRules: upsellRules
    };
  }

  // ---- Gestão de Equipe (somente Dono) ----

  async function createInvite(barracaId, nomeOrOpts, emailArg, roleArg) {
    var client = initClient();
    var session = await getSession();
    var nome = (nomeOrOpts && typeof nomeOrOpts === "object") ? nomeOrOpts.nome : nomeOrOpts;
    var email = (nomeOrOpts && typeof nomeOrOpts === "object") ? nomeOrOpts.email : emailArg;
    var role = (nomeOrOpts && typeof nomeOrOpts === "object") ? nomeOrOpts.role : roleArg;
    var res = await client.from("barraca_convites").insert({
      barraca_id: barracaId,
      nome: String(nome || "").trim(),
      email: String(email || "").trim().toLowerCase(),
      role: role || "atendente",
      created_by: session && session.user ? session.user.id : null
    }).select().single();
    if (res.error) throw res.error;
    return res.data;
  }

  async function deleteInvite(inviteId) {
    var res = await initClient().from("barraca_convites").delete().eq("id", inviteId);
    if (res.error) throw res.error;
  }

  async function updateMemberRole(memberId, role) {
    var res = await initClient().from("barraca_membros").update({ role: role }).eq("id", memberId);
    if (res.error) throw res.error;
  }

  async function removeMember(memberId) {
    var res = await initClient().from("barraca_membros").delete().eq("id", memberId);
    if (res.error) throw res.error;
  }

  // ---- Realtime (Dono / Atendente / Cozinha) ----

  function unsubscribeRealtime() {
    if (realtimeChannel && sb) {
      try { sb.removeChannel(realtimeChannel); } catch (e) {}
    }
    realtimeChannel = null;
  }

  function subscribeOwnerRealtime(barracaId, onAnyChange, onNewOrder) {
    unsubscribeRealtime();
    var client = initClient();
    if (!client || !barracaId) return;

    var filter = "barraca_id=eq." + barracaId;
    realtimeChannel = client.channel("pp-barraca-" + barracaId)
      .on("postgres_changes", { event: "*", schema: "public", table: "comandas", filter: filter }, function () {
        if (onAnyChange) onAnyChange();
      })
      .on("postgres_changes", { event: "INSERT", schema: "public", table: "pedidos", filter: filter }, function () {
        if (onNewOrder) onNewOrder();
        if (onAnyChange) onAnyChange();
      })
      .on("postgres_changes", { event: "UPDATE", schema: "public", table: "pedidos", filter: filter }, function () {
        if (onAnyChange) onAnyChange();
      })
      .on("postgres_changes", { event: "*", schema: "public", table: "menu_items", filter: filter }, function () {
        if (onAnyChange) onAnyChange();
      })
      .on("postgres_changes", { event: "INSERT", schema: "public", table: "historico_vendas", filter: filter }, function () {
        if (onAnyChange) onAnyChange();
      })
      .subscribe();
  }

  // ---- Operações de Escrita ----

  async function updateBarraca(barracaId, fields) {
    var res = await initClient().from("barracas").update(fields).eq("id", barracaId);
    if (res.error) throw res.error;
  }

  async function saveMenuItem(barracaId, item, isEdit) {
    var client = initClient();
    var payload = {
      barraca_id: barracaId,
      cat: item.cat,
      setor: item.set,
      nome: item.nome,
      descr: item.desc || "",
      nome_en: item.nomeEn || "",
      descr_en: item.descEn || "",
      nome_es: item.nomeEs || "",
      descr_es: item.descEs || "",
      preco: item.preco,
      custo: item.custo || 0,
      estoque: item.estoque,
      minimo: item.minimo || 0,
      double_ativo: !!item.doubleAtivo,
      double_desc_pct: Number(item.doublePct || 35),
      bump_ativo: !!item.bumpAtivo,
      bump_desc_pct: Number(item.bumpPct || 15),
      ativo: true
    };
    async function execSave(dataPayload) {
      if (isEdit) {
        return await client.from("menu_items").update(dataPayload).eq("id", item.id).select().single();
      }
      return await client.from("menu_items").insert(dataPayload).select().single();
    }
    var res = await execSave(payload);
    if (res.error) {
      var errMsg = String(res.error.message || "");
      var fallbackPayload = Object.assign({}, payload);
      var changedFallback = false;
      if (errMsg.indexOf("nome_en") !== -1 || errMsg.indexOf("descr_en") !== -1 || errMsg.indexOf("nome_es") !== -1 || errMsg.indexOf("descr_es") !== -1) {
        delete fallbackPayload.nome_en;
        delete fallbackPayload.descr_en;
        delete fallbackPayload.nome_es;
        delete fallbackPayload.descr_es;
        changedFallback = true;
      }
      if (errMsg.indexOf("double_") !== -1 || errMsg.indexOf("bump_") !== -1) {
        delete fallbackPayload.double_ativo;
        delete fallbackPayload.double_desc_pct;
        delete fallbackPayload.bump_ativo;
        delete fallbackPayload.bump_desc_pct;
        changedFallback = true;
      }
      if (changedFallback) res = await execSave(fallbackPayload);
    }
    if (res.error) throw res.error;
    return res.data;
  }

  async function softDeleteMenuItem(itemId) {
    var res = await initClient().from("menu_items").update({ ativo: false }).eq("id", itemId);
    if (res.error) throw res.error;
  }

  async function updateMenuItemStock(barracaId, item, newStock, tipo, delta, obs) {
    var client = initClient();
    var u = await client.from("menu_items").update({ estoque: newStock }).eq("id", item.id);
    if (u.error) throw u.error;
    var l = await client.from("estoque_log").insert({
      barraca_id: barracaId,
      menu_item_id: item.id,
      nome: item.nome,
      tipo: tipo,
      qtd: delta,
      saldo: newStock,
      obs: obs || ""
    });
    if (l.error) throw l.error;
  }

  async function openComanda(barracaId, gs, pin) {
    var res = await initClient().from("comandas").insert({
      barraca_id: barracaId,
      gs: gs,
      aberta: true,
      pin: pin
    }).select().single();
    if (res.error) throw res.error;
    return res.data;
  }

  async function updateComanda(comandaId, fields) {
    var res = await initClient().from("comandas").update(fields).eq("id", comandaId);
    if (res.error) throw res.error;
  }

  async function createWaiterOrder(barracaId, comanda, pid, pn, itens, obs) {
    var client = initClient();
    var cleanObs = String(obs || "").trim().slice(0, 240);
    var row = {
      barraca_id: barracaId,
      comanda_id: comanda.id,
      gs: comanda.gs,
      pid: pid,
      pn: pn,
      por: "garçom",
      obs: cleanObs,
      idempotency_key: genIdempotencyKey(),
      itens: itens
    };
    var res = await client.from("pedidos").insert(row).select().single();
    if (res.error && String(res.error.message || "").indexOf("obs") !== -1) {
      delete row.obs;
      res = await client.from("pedidos").insert(row).select().single();
    }
    if (res.error) throw res.error;
    return res.data;
  }

  async function updatePedido(pedidoId, fields) {
    var res = await initClient().from("pedidos").update(fields).eq("id", pedidoId);
    if (res.error) throw res.error;
  }

  async function insertSaleHistory(barracaId, sale) {
    var res = await initClient().from("historico_vendas").insert({
      barraca_id: barracaId,
      comanda_id: sale.comandaId || null,
      gs: sale.gs,
      cliente_nome: sale.clienteNome,
      subtotal: sale.subtotal,
      taxa: sale.taxa,
      total: sale.total,
      pagamento: sale.pagamento,
      itens: sale.itens
    });
    if (res.error) throw res.error;
  }

  async function closeAllOpenComandas(barracaId) {
    var res = await initClient().from("comandas").update({
      aberta: false,
      fechada_em: new Date().toISOString()
    }).eq("barraca_id", barracaId).eq("aberta", true);
    if (res.error) throw res.error;
  }

  // ---- Regras Dinâmicas de Combos / Upsell ----

  async function saveUpsellRule(barracaId, rule) {
    var client = initClient();
    var payload = {
      barraca_id: barracaId,
      ativo: rule.ativo !== false,
      prioridade: Math.max(1, Math.min(100, Number(rule.prioridade || 60))),
      tipo: rule.tipo,
      gatilho_item_id: rule.gatilhoItemId || null,
      gatilho_cat: rule.gatilhoCat || "",
      oferta_item_id: rule.ofertaItemId,
      desc_pct: Math.max(5, Math.min(70, Number(rule.descPct || 15))),
      hora_inicio: Math.max(0, Math.min(23, Number(rule.horaInicio == null ? 0 : rule.horaInicio))),
      hora_fim: Math.max(0, Math.min(23, Number(rule.horaFim == null ? 23 : rule.horaFim))),
      titulo: String(rule.titulo || "").trim().slice(0, 80),
      motivo: String(rule.motivo || "").trim().slice(0, 200),
      origem: rule.origem || "manual"
    };
    var res = rule.id
      ? await client.from("upsell_rules").update(payload).eq("id", rule.id).select().single()
      : await client.from("upsell_rules").insert(payload).select().single();
    if (res.error) throw res.error;
    return res.data;
  }

  async function replaceAiUpsellRules(barracaId, rules) {
    var client = initClient();
    var delRes = await client.from("upsell_rules").delete().eq("barraca_id", barracaId).in("origem", ["ia", "auto"]);
    if (delRes.error) throw delRes.error;
    if (!rules || !rules.length) return [];
    var rows = rules.map(function (r) {
      return {
        barraca_id: barracaId,
        ativo: r.ativo !== false,
        prioridade: Math.max(1, Math.min(100, Number(r.prioridade || 60))),
        tipo: r.tipo,
        gatilho_item_id: r.gatilhoItemId || null,
        gatilho_cat: r.gatilhoCat || "",
        oferta_item_id: r.ofertaItemId,
        desc_pct: Math.max(5, Math.min(70, Number(r.descPct || 15))),
        hora_inicio: Math.max(0, Math.min(23, Number(r.horaInicio == null ? 0 : r.horaInicio))),
        hora_fim: Math.max(0, Math.min(23, Number(r.horaFim == null ? 23 : r.horaFim))),
        titulo: String(r.titulo || "").trim().slice(0, 80),
        motivo: String(r.motivo || "").trim().slice(0, 200),
        origem: r.origem || "auto"
      };
    });
    var insRes = await client.from("upsell_rules").insert(rows).select();
    if (insRes.error) throw insRes.error;
    return insRes.data || [];
  }

  async function toggleUpsellRule(ruleId, ativo) {
    var res = await initClient().from("upsell_rules").update({ ativo: !!ativo }).eq("id", ruleId);
    if (res.error) throw res.error;
  }

  async function deleteUpsellRule(ruleId) {
    var res = await initClient().from("upsell_rules").delete().eq("id", ruleId);
    if (res.error) throw res.error;
  }

  // ---- Edge Function de Tradução + Sugestão de Combos (Gemini 2.5 Flash com fallback gracioso) ----

  async function callTranslateEdge(body, timeoutMs) {
    if (!navigator.onLine || typeof fetch !== "function") return null;
    var ctrl = typeof AbortController === "function" ? new AbortController() : null;
    var timer = setTimeout(function () { if (ctrl) try { ctrl.abort(); } catch (e) {} }, timeoutMs || 4500);
    try {
      var session = await getSession();
      var token = (session && session.access_token) ? session.access_token : SUPABASE_PUBLISHABLE_KEY;
      var resp = await fetch(SUPABASE_URL + "/functions/v1/translate", {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          "apikey": SUPABASE_PUBLISHABLE_KEY,
          "Authorization": "Bearer " + token
        },
        body: JSON.stringify(body),
        signal: ctrl ? ctrl.signal : undefined
      });
      clearTimeout(timer);
      if (!resp.ok) return null;
      var data = await resp.json();
      return (data && data.ok) ? data : null;
    } catch (e) {
      clearTimeout(timer);
      return null;
    }
  }

  async function translateMenuItemAI(nome, desc) {
    var data = await callTranslateEdge({ mode: "menu_item", nome: nome, desc: desc || "" });
    if (!data) return null;
    return {
      nomeEn: data.nome_en || "",
      descEn: data.desc_en || "",
      nomeEs: data.nome_es || "",
      descEs: data.desc_es || ""
    };
  }

  async function translateObsToPtAI(text, lang) {
    var data = await callTranslateEdge({ mode: "obs_to_pt", text: text, lang: lang || "en" });
    return (data && data.pt) ? String(data.pt).trim() : null;
  }

  async function suggestUpsellsAI(menu, salesSummary) {
    var data = await callTranslateEdge({ mode: "suggest_upsells", menu: menu, salesSummary: salesSummary || {} }, 10000);
    if (!data || !Array.isArray(data.rules) || !data.rules.length) return null;
    return data.rules.map(function (r) {
      return {
        ativo: true,
        prioridade: Number(r.prioridade || 70),
        tipo: r.tipo,
        gatilhoItemId: r.gatilho_item_id || null,
        gatilhoCat: r.gatilho_cat || "",
        ofertaItemId: r.oferta_item_id,
        descPct: Number(r.desc_pct || 15),
        horaInicio: Number(r.hora_inicio == null ? 0 : r.hora_inicio),
        horaFim: Number(r.hora_fim == null ? 23 : r.hora_fim),
        titulo: r.titulo || "",
        motivo: r.motivo || "",
        origem: "ia"
      };
    });
  }

  // ---- RPCs do Cliente (Banhista) + Fila Offline 4G ----

  async function clientEnterByPin(slug, gs, pin) {
    var client = initClient();
    if (!client) return { ok: false, error: "Sem conexão com o servidor." };
    var res = await client.rpc("client_enter_by_pin", {
      p_slug: slug,
      p_gs: Number(gs),
      p_pin: String(pin || "").trim()
    });
    if (res.error) return { ok: false, error: res.error.message };
    return res.data;
  }

  async function clientGetState(tok) {
    var client = initClient();
    if (!client) return { ok: false, error: "Sem conexão." };
    var res = await client.rpc("client_get_state", { p_tok: tok });
    if (res.error) return { ok: false, error: res.error.message };
    return res.data;
  }

  function getDeviceId() {
    var key = "pp_device_id";
    try {
      var id = localStorage.getItem(key);
      if (!id) {
        id = "dev-" + Date.now().toString(36) + "-" + Math.random().toString(36).slice(2, 10);
        localStorage.setItem(key, id);
      }
      return id;
    } catch (e) {
      return "dev-mem-" + Math.random().toString(36).slice(2, 10);
    }
  }

  async function clientRegisterGuest(tok, nome, fone) {
    var client = initClient();
    if (!client) return { ok: false, error: "Sem conexão." };
    var devId = getDeviceId();
    var res = await client.rpc("client_register_guest", {
      p_tok: tok,
      p_nome: nome,
      p_fone: fone,
      p_device_id: devId
    });
    if (res.error && String(res.error.message || "").indexOf("client_register_guest") !== -1) {
      res = await client.rpc("client_register_guest", { p_tok: tok, p_nome: nome, p_fone: fone });
    }
    if (res.error) return { ok: false, error: res.error.message };
    return res.data;
  }

  async function rpcPlaceOrderSafe(client, params) {
    var res = await client.rpc("client_place_order", {
      p_tok: params.tok,
      p_pid: params.pid,
      p_items: params.items,
      p_idempotency_key: params.idempotencyKey,
      p_obs: params.obs || "",
      p_obs_orig: params.obsOrig || "",
      p_obs_lang: params.obsLang || "pt"
    });
    if (res.error && String(res.error.message || "").indexOf("client_place_order") !== -1) {
      res = await client.rpc("client_place_order", {
        p_tok: params.tok,
        p_pid: params.pid,
        p_items: params.items,
        p_idempotency_key: params.idempotencyKey,
        p_obs: params.obs || ""
      });
    }
    if (res.error && String(res.error.message || "").indexOf("client_place_order") !== -1) {
      res = await client.rpc("client_place_order", {
        p_tok: params.tok,
        p_pid: params.pid,
        p_items: params.items,
        p_idempotency_key: params.idempotencyKey
      });
    }
    return res;
  }

  async function clientPlaceOrder(tok, pid, items, obs, obsOrig, obsLang) {
    var key = genIdempotencyKey();
    var cleanObs = String(obs || "").trim().slice(0, 240);
    var cleanOrig = String(obsOrig || "").trim().slice(0, 240);
    var cleanLang = (obsLang === "en" || obsLang === "es") ? obsLang : "pt";
    var payload = { type: "order", tok: tok, pid: pid, items: items, obs: cleanObs, obsOrig: cleanOrig, obsLang: cleanLang, idempotencyKey: key, createdAt: Date.now() };
    var client = initClient();

    if (!client || !navigator.onLine) {
      var q1 = loadQueue();
      q1.push(payload);
      saveQueue(q1);
      return { ok: true, queued: true };
    }

    try {
      var res = await rpcPlaceOrderSafe(client, payload);
      if (res.error) {
        if (isNetworkError(res.error)) {
          var q2 = loadQueue();
          q2.push(payload);
          saveQueue(q2);
          return { ok: true, queued: true };
        }
        return { ok: false, error: res.error.message };
      }
      return res.data;
    } catch (err) {
      if (isNetworkError(err)) {
        var q3 = loadQueue();
        q3.push(payload);
        saveQueue(q3);
        return { ok: true, queued: true };
      }
      return { ok: false, error: String(err && err.message ? err.message : err) };
    }
  }

  async function clientCallService(tok, pid, tipo) {
    var payload = { type: "call", tok: tok, pid: pid, tipo: tipo, createdAt: Date.now() };
    var client = initClient();
    if (!client || !navigator.onLine) {
      var q1 = loadQueue();
      q1.push(payload);
      saveQueue(q1);
      return { ok: true, queued: true };
    }
    try {
      var res = await client.rpc("client_call_service", { p_tok: tok, p_pid: pid, p_tipo: tipo });
      if (res.error) {
        if (isNetworkError(res.error)) {
          var q2 = loadQueue();
          q2.push(payload);
          saveQueue(q2);
          return { ok: true, queued: true };
        }
        return { ok: false, error: res.error.message };
      }
      return res.data;
    } catch (err) {
      if (isNetworkError(err)) {
        var q3 = loadQueue();
        q3.push(payload);
        saveQueue(q3);
        return { ok: true, queued: true };
      }
      return { ok: false, error: String(err && err.message ? err.message : err) };
    }
  }

  async function flushOfflineQueue() {
    if (flushing || !navigator.onLine) return 0;
    var client = initClient();
    if (!client) return 0;
    var queue = loadQueue();
    if (!queue.length) return 0;

    flushing = true;
    var remaining = [];
    var sentCount = 0;

    for (var i = 0; i < queue.length; i++) {
      var job = queue[i];
      try {
        if (job.type === "order") {
          var r1 = await rpcPlaceOrderSafe(client, job);
          if (r1.error && isNetworkError(r1.error)) remaining.push(job);
          else sentCount++;
        } else if (job.type === "call") {
          var r2 = await client.rpc("client_call_service", {
            p_tok: job.tok,
            p_pid: job.pid,
            p_tipo: job.tipo
          });
          if (r2.error && isNetworkError(r2.error)) remaining.push(job);
          else sentCount++;
        }
      } catch (e) {
        if (isNetworkError(e)) remaining.push(job);
      }
    }

    saveQueue(remaining);
    flushing = false;
    return sentCount;
  }

  global.PraiaCloud = {
    URL: SUPABASE_URL,
    isAvailable: isAvailable,
    getSession: getSession,
    signUp: signUp,
    signIn: signIn,
    signOut: signOut,
    ensureOwnerBarraca: ensureOwnerBarraca,
    getInvitePreview: getInvitePreview,
    claimMyMembership: claimMyMembership,
    loadOwnerState: loadOwnerState,
    createInvite: createInvite,
    deleteInvite: deleteInvite,
    updateMemberRole: updateMemberRole,
    removeMember: removeMember,
    subscribeOwnerRealtime: subscribeOwnerRealtime,
    unsubscribeRealtime: unsubscribeRealtime,
    updateBarraca: updateBarraca,
    saveMenuItem: saveMenuItem,
    softDeleteMenuItem: softDeleteMenuItem,
    updateMenuItemStock: updateMenuItemStock,
    openComanda: openComanda,
    updateComanda: updateComanda,
    createWaiterOrder: createWaiterOrder,
    updatePedido: updatePedido,
    insertSaleHistory: insertSaleHistory,
    closeAllOpenComandas: closeAllOpenComandas,
    saveUpsellRule: saveUpsellRule,
    replaceAiUpsellRules: replaceAiUpsellRules,
    toggleUpsellRule: toggleUpsellRule,
    deleteUpsellRule: deleteUpsellRule,
    getDeviceId: getDeviceId,
    clientEnterByPin: clientEnterByPin,
    clientGetState: clientGetState,
    clientRegisterGuest: clientRegisterGuest,
    clientPlaceOrder: clientPlaceOrder,
    clientCallService: clientCallService,
    translateMenuItemAI: translateMenuItemAI,
    translateObsToPtAI: translateObsToPtAI,
    suggestUpsellsAI: suggestUpsellsAI,
    getPendingQueueCount: getPendingQueueCount,
    onQueueChange: onQueueChange,
    flushOfflineQueue: flushOfflineQueue
  };
})(window);
