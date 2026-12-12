/**
 * PraiaPedido — Cliente Supabase (Produção) + Realtime + Fila Offline 4G
 *
 * - Usa APENAS a Publishable key (nunca secret/service_role)
 * - Isolamento multi-barraca (barraca_id) garantido por RLS no banco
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

  // ---- Auth (Dono / Equipe) ----

  async function getSession() {
    var client = initClient();
    if (!client) return null;
    var res = await client.auth.getSession();
    return res.data ? res.data.session : null;
  }

  async function signUp(email, password, barracaNome, gsCount) {
    var client = initClient();
    if (!client) throw new Error("Biblioteca Supabase indisponível (sem internet).");
    var res = await client.auth.signUp({ email: email, password: password });
    if (res.error) throw res.error;
    // Se sessão já veio ativa (Confirm email desabilitado), já cria a barraca
    if (res.data && res.data.session) {
      await ensureOwnerBarraca(barracaNome, gsCount);
    }
    return res.data;
  }

  async function signIn(email, password) {
    var client = initClient();
    if (!client) throw new Error("Biblioteca Supabase indisponível (sem internet).");
    var res = await client.auth.signInWithPassword({ email: email, password: password });
    if (res.error) throw res.error;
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

  // ---- Carregamento Completo do Estado do Dono/Equipe ----

  async function loadOwnerState(fallbackNome, fallbackGs) {
    var client = initClient();
    if (!client) throw new Error("Supabase offline.");

    var bRes = await client.from("barracas").select("*").limit(1);
    if (bRes.error) throw bRes.error;

    var bar = (bRes.data && bRes.data[0]) || null;
    if (!bar) {
      bar = await ensureOwnerBarraca(fallbackNome || "Barraca Sol & Mar", fallbackGs || 20);
    }

    var results = await Promise.all([
      client.from("menu_items").select("*").eq("barraca_id", bar.id).order("created_at", { ascending: true }),
      client.from("comandas").select("*").eq("barraca_id", bar.id).eq("aberta", true).order("gs", { ascending: true }),
      client.from("pedidos").select("*").eq("barraca_id", bar.id).order("em", { ascending: true }),
      client.from("historico_vendas").select("*").eq("barraca_id", bar.id).order("fechada_em", { ascending: false }).limit(200),
      client.from("estoque_log").select("*").eq("barraca_id", bar.id).order("ts", { ascending: false }).limit(120)
    ]);

    results.forEach(function (r) { if (r.error) throw r.error; });

    var menu = (results[0].data || []).filter(function (m) { return m.ativo !== false; }).map(function (m) {
      return {
        id: m.id,
        cat: m.cat,
        set: m.setor,
        nome: m.nome,
        desc: m.descr || "",
        preco: Number(m.preco),
        custo: Number(m.custo || 0),
        estoque: Number(m.estoque || 0),
        minimo: Number(m.minimo || 0)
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
      // Mantém pedidos de comandas abertas ou do dia atual (para aba Prontos hoje do KDS)
      var isToday = new Date(p.em).toDateString() === new Date().toDateString();
      if (comMap[p.comanda_id] || isToday) {
        pedMap[p.id] = {
          id: p.id,
          com: p.comanda_id,
          gs: Number(p.gs),
          pid: p.pid,
          pn: p.pn,
          por: p.por,
          em: new Date(p.em).getTime(),
          ph: p.pronto_em ? new Date(p.pronto_em).getTime() : null,
          itens: Array.isArray(p.itens) ? p.itens : []
        };
      }
    });

    var historico = (results[3].data || []).map(function (h) {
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

    var estLog = (results[4].data || []).map(function (e) {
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

    return {
      barraca_id: bar.id,
      slug: bar.slug,
      cfg: {
        nome: bar.nome,
        gs: Number(bar.gs_count || 20),
        pin: String(bar.staff_pin || "1234").trim(),
        pal: bar.pal || "3",
        menu: menu
      },
      com: comMap,
      ped: pedMap,
      historico: historico,
      estLog: estLog
    };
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

  // ---- Operações de Escrita do Dono / Equipe ----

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
      preco: item.preco,
      custo: item.custo || 0,
      estoque: item.estoque,
      minimo: item.minimo || 0,
      ativo: true
    };
    if (isEdit) {
      var u = await client.from("menu_items").update(payload).eq("id", item.id).select().single();
      if (u.error) throw u.error;
      return u.data;
    } else {
      var ins = await client.from("menu_items").insert(payload).select().single();
      if (ins.error) throw ins.error;
      return ins.data;
    }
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

  async function createWaiterOrder(barracaId, comanda, pid, pn, itens) {
    var client = initClient();
    var res = await client.from("pedidos").insert({
      barraca_id: barracaId,
      comanda_id: comanda.id,
      gs: comanda.gs,
      pid: pid,
      pn: pn,
      por: "garçom",
      idempotency_key: genIdempotencyKey(),
      itens: itens
    }).select().single();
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

  async function clientRegisterGuest(tok, nome, fone) {
    var client = initClient();
    if (!client) return { ok: false, error: "Sem conexão." };
    var res = await client.rpc("client_register_guest", { p_tok: tok, p_nome: nome, p_fone: fone });
    if (res.error) return { ok: false, error: res.error.message };
    return res.data;
  }

  async function clientPlaceOrder(tok, pid, items) {
    var key = genIdempotencyKey();
    var payload = { type: "order", tok: tok, pid: pid, items: items, idempotencyKey: key, createdAt: Date.now() };
    var client = initClient();

    if (!client || !navigator.onLine) {
      var q1 = loadQueue();
      q1.push(payload);
      saveQueue(q1);
      return { ok: true, queued: true };
    }

    try {
      var res = await client.rpc("client_place_order", {
        p_tok: tok,
        p_pid: pid,
        p_items: items,
        p_idempotency_key: key
      });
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
          var r1 = await client.rpc("client_place_order", {
            p_tok: job.tok,
            p_pid: job.pid,
            p_items: job.items,
            p_idempotency_key: job.idempotencyKey
          });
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
    loadOwnerState: loadOwnerState,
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
    clientEnterByPin: clientEnterByPin,
    clientGetState: clientGetState,
    clientRegisterGuest: clientRegisterGuest,
    clientPlaceOrder: clientPlaceOrder,
    clientCallService: clientCallService,
    getPendingQueueCount: getPendingQueueCount,
    onQueueChange: onQueueChange,
    flushOfflineQueue: flushOfflineQueue
  };
})(window);
