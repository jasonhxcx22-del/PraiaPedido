-- ============================================================================
-- PraiaPedido — Migração: Motor Dinâmico de Ofertas & Combos com IA
-- Como aplicar:
--   1. Abra o painel do Supabase -> SQL Editor -> New query
--   2. Cole todo este arquivo e clique em "Run"
-- ============================================================================

-- 1. Tabela de regras flexíveis de upsell/combos por barraca
create table if not exists public.upsell_rules (
  id uuid primary key default gen_random_uuid(),
  barraca_id uuid not null references public.barracas(id) on delete cascade,
  ativo boolean not null default true,
  prioridade integer not null default 50,
  tipo text not null check (tipo in ('double', 'bebida_comida', 'comida_bebida', 'item_combo', 'cat_combo')),
  gatilho_item_id uuid references public.menu_items(id) on delete cascade,
  gatilho_cat text not null default '',
  oferta_item_id uuid not null references public.menu_items(id) on delete cascade,
  desc_pct integer not null default 15 check (desc_pct between 5 and 70),
  hora_inicio integer not null default 0 check (hora_inicio between 0 and 23),
  hora_fim integer not null default 23 check (hora_fim between 0 and 23),
  titulo text not null default '',
  motivo text not null default '',
  origem text not null default 'manual' check (origem in ('ia', 'auto', 'manual')),
  created_at timestamptz not null default now()
);

create index if not exists idx_upsell_rules_barraca
  on public.upsell_rules (barraca_id, ativo, prioridade desc);

-- 2. RLS & Grants (Donos gerenciam; equipe lê; cliente lê apenas regras ativas via RPC)
alter table public.upsell_rules enable row level security;

revoke all on public.upsell_rules from anon;
grant select, insert, update, delete on public.upsell_rules to authenticated;

drop policy if exists upsell_select_own on public.upsell_rules;
create policy upsell_select_own on public.upsell_rules for select to authenticated
  using ((select private.is_any_member(barraca_id)));

drop policy if exists upsell_insert_own on public.upsell_rules;
create policy upsell_insert_own on public.upsell_rules for insert to authenticated
  with check ((select private.is_dono(barraca_id)));

drop policy if exists upsell_update_own on public.upsell_rules;
create policy upsell_update_own on public.upsell_rules for update to authenticated
  using ((select private.is_dono(barraca_id)))
  with check ((select private.is_dono(barraca_id)));

drop policy if exists upsell_delete_own on public.upsell_rules;
create policy upsell_delete_own on public.upsell_rules for delete to authenticated
  using ((select private.is_dono(barraca_id)));

-- 3. Migrar flags legadas existentes (double_ativo / bump_ativo) para regras dinâmicas caso barraca ainda não tenha regras
insert into public.upsell_rules (barraca_id, ativo, prioridade, tipo, gatilho_item_id, oferta_item_id, desc_pct, titulo, motivo, origem)
select m.barraca_id, true, 85, 'double', m.id, m.id, coalesce(m.double_desc_pct, 35),
  'Dose Dupla Relâmpago', 'Migrado da configuração de Dose Dupla do item.', 'auto'
from public.menu_items m
where m.ativo = true and coalesce(m.double_ativo, false) = true
  and not exists (
    select 1 from public.upsell_rules r where r.barraca_id = m.barraca_id and r.tipo = 'double' and r.oferta_item_id = m.id
  );

insert into public.upsell_rules (barraca_id, ativo, prioridade, tipo, oferta_item_id, desc_pct, titulo, motivo, origem)
select m.barraca_id, true, 70, 'bebida_comida', m.id, coalesce(m.bump_desc_pct, 15),
  'Para acompanhar sua bebida', 'Migrado da configuração de Combo Bebida → Comida.', 'auto'
from public.menu_items m
where m.ativo = true and coalesce(m.bump_ativo, false) = true
  and not exists (
    select 1 from public.upsell_rules r where r.barraca_id = m.barraca_id and r.tipo = 'bebida_comida' and r.oferta_item_id = m.id
  );

-- 4. Atualizar client_get_state para enviar traduções + upsellRules ativas (sem expor motivo ou custo)
create or replace function public.client_get_state(p_tok text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_com public.comandas;
  v_bar public.barracas;
  v_menu jsonb;
  v_peds jsonb;
  v_rules jsonb;
  v_pagos_ids jsonb;
  v_pess_safe jsonb;
begin
  select * into v_com
  from public.comandas
  where tok = trim(coalesce(p_tok, ''))
    and aberta = true
  limit 1;

  if not found then
    return jsonb_build_object('ok', false, 'error', 'Comanda não encontrada ou já encerrada.');
  end if;

  select * into v_bar from public.barracas where id = v_com.barraca_id;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', m.id,
    'cat', m.cat,
    'set', m.setor,
    'nome', m.nome,
    'desc', m.descr,
    'nomeEn', coalesce(m.nome_en, ''),
    'descEn', coalesce(m.descr_en, ''),
    'nomeEs', coalesce(m.nome_es, ''),
    'descEs', coalesce(m.descr_es, ''),
    'preco', m.preco,
    'estoque', m.estoque,
    'minimo', m.minimo,
    'doubleAtivo', coalesce(m.double_ativo, false),
    'doublePct', coalesce(m.double_desc_pct, 35),
    'bumpAtivo', coalesce(m.bump_ativo, false),
    'bumpPct', coalesce(m.bump_desc_pct, 15)
  ) order by m.cat, m.nome), '[]'::jsonb)
  into v_menu
  from public.menu_items m
  where m.barraca_id = v_bar.id and m.ativo = true;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', r.id,
    'tipo', r.tipo,
    'gatilhoItemId', r.gatilho_item_id,
    'gatilhoCat', coalesce(r.gatilho_cat, ''),
    'ofertaItemId', r.oferta_item_id,
    'descPct', r.desc_pct,
    'horaInicio', r.hora_inicio,
    'horaFim', r.hora_fim,
    'titulo', coalesce(r.titulo, ''),
    'prioridade', r.prioridade
  ) order by r.prioridade desc, r.created_at desc), '[]'::jsonb)
  into v_rules
  from public.upsell_rules r
  join public.menu_items m on m.id = r.oferta_item_id
  where r.barraca_id = v_bar.id
    and r.ativo = true
    and m.ativo = true;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', p.id,
    'gs', p.gs,
    'pid', p.pid,
    'pn', p.pn,
    'por', p.por,
    'obs', coalesce(p.obs, ''),
    'obsOrig', coalesce(p.obs_orig, ''),
    'obsLang', coalesce(p.obs_lang, 'pt'),
    'em', extract(epoch from p.em) * 1000,
    'itens', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'mid', elem->>'mid',
        'n', elem->>'n',
        'q', (elem->>'q')::int,
        'd', coalesce((elem->>'d')::int, 0),
        's', coalesce(elem->>'s', 'novo'),
        'x', coalesce((elem->>'x')::int, 0),
        'xm', elem->>'xm',
        'promo', elem->>'promo'
      )), '[]'::jsonb)
      from jsonb_array_elements(p.itens) as elem
    )
  ) order by p.em asc), '[]'::jsonb)
  into v_peds
  from public.pedidos p
  where p.comanda_id = v_com.id;

  select coalesce(jsonb_object_agg(
    kv.key,
    jsonb_build_object(
      'id', coalesce(kv.value->>'id', kv.key),
      'nome', coalesce(kv.value->>'nome', 'Cliente'),
      'fone', coalesce(kv.value->>'fone', '')
    )
  ), '{}'::jsonb)
  into v_pess_safe
  from jsonb_each(coalesce(v_com.pess, '{}'::jsonb)) as kv;

  select coalesce(jsonb_agg(elem->>'pid'), '[]'::jsonb)
  into v_pagos_ids
  from jsonb_array_elements(coalesce(v_com.pagos, '[]'::jsonb)) as elem;

  return jsonb_build_object(
    'ok', true,
    'barraca', jsonb_build_object('nome', v_bar.nome, 'pal', v_bar.pal, 'slug', v_bar.slug),
    'comanda', jsonb_build_object(
      'id', v_com.id,
      'gs', v_com.gs,
      'pin', v_com.pin,
      'tok', v_com.tok,
      'abertaEm', extract(epoch from v_com.aberta_em) * 1000,
      'pess', v_pess_safe,
      'ch', v_com.ch,
      'pagosIds', v_pagos_ids
    ),
    'menu', v_menu,
    'upsellRules', v_rules,
    'pedidos', v_peds
  );
end;
$$;

-- 5. Atualizar client_place_order (7 argumentos) validando regras dinâmicas (ruleId) + legado (double/bump)
drop function if exists public.client_place_order(text, text, jsonb, text, text, text, text);

create or replace function public.client_place_order(
  p_tok text,
  p_pid text,
  p_items jsonb,
  p_idempotency_key text,
  p_obs text default '',
  p_obs_orig text default '',
  p_obs_lang text default 'pt'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_com public.comandas;
  v_existing_id uuid;
  v_guest jsonb;
  v_elem jsonb;
  v_mid uuid;
  v_qty integer;
  v_div integer;
  v_promo text;
  v_rule_id_txt text;
  v_rule public.upsell_rules;
  v_mi public.menu_items;
  v_built jsonb := '[]'::jsonb;
  v_new_id uuid;
  v_obs text := left(trim(coalesce(p_obs, '')), 240);
  v_obs_orig text := left(trim(coalesce(p_obs_orig, '')), 240);
  v_obs_lang text := case when lower(trim(coalesce(p_obs_lang, 'pt'))) in ('en', 'es') then lower(trim(p_obs_lang)) else 'pt' end;
  v_has_bar boolean := false;
  v_has_other_kitchen boolean := false;
  v_has_kitchen boolean := false;
  v_has_other_bar boolean := false;
  v_rule_valid boolean := false;
  v_now_hr integer := extract(hour from (now() at time zone 'America/Sao_Paulo'))::integer;
  v_hour_ok boolean := false;
  v_promo_used boolean := false;
  v_promo_price numeric(10, 2);
  v_promo_label text;
begin
  if p_idempotency_key is not null and length(trim(p_idempotency_key)) > 0 then
    select id into v_existing_id from public.pedidos where idempotency_key = p_idempotency_key limit 1;
    if found then
      return jsonb_build_object('ok', true, 'id', v_existing_id, 'dedup', true);
    end if;
  end if;

  select * into v_com
  from public.comandas
  where tok = trim(coalesce(p_tok, '')) and aberta = true
  limit 1;

  if not found then
    return jsonb_build_object('ok', false, 'error', 'Comanda encerrada ou inválida.');
  end if;

  v_guest := v_com.pess -> p_pid;
  if v_guest is null then
    return jsonb_build_object('ok', false, 'error', 'Identifique-se antes de fazer o pedido.');
  end if;

  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then
    return jsonb_build_object('ok', false, 'error', 'Nenhum item selecionado.');
  end if;

  -- Sinais gerais do carrinho (para validação anti-fraude de combos)
  select
    coalesce(bool_or(lower(m.setor) in ('bar', 'bebidas') and coalesce(el->>'promo', '') = ''), false),
    coalesce(bool_or(lower(m.setor) not in ('bar', 'bebidas') and coalesce(el->>'promo', '') = ''), false),
    coalesce(bool_or(lower(m.setor) not in ('bar', 'bebidas') and coalesce(el->>'promo', '') in ('', 'double')), false),
    coalesce(bool_or(lower(m.setor) in ('bar', 'bebidas') and coalesce(el->>'promo', '') in ('', 'double')), false)
  into v_has_bar, v_has_other_kitchen, v_has_kitchen, v_has_other_bar
  from jsonb_array_elements(p_items) as el
  join public.menu_items m on m.id = (el->>'mid')::uuid
  where m.barraca_id = v_com.barraca_id and m.ativo = true;

  for v_elem in select * from jsonb_array_elements(p_items)
  loop
    v_mid := (v_elem->>'mid')::uuid;
    v_qty := greatest(1, least(50, coalesce((v_elem->>'q')::int, 1)));
    v_div := case when coalesce((v_elem->>'d')::int, 0) = 1 then 1 else 0 end;
    v_promo := coalesce(v_elem->>'promo', '');
    v_rule_id_txt := trim(coalesce(v_elem->>'ruleId', ''));

    select * into v_mi
    from public.menu_items
    where id = v_mid and barraca_id = v_com.barraca_id and ativo = true
    for update;

    if not found then
      return jsonb_build_object('ok', false, 'error', 'Um dos itens não está mais disponível.');
    end if;

    if v_mi.estoque < v_qty then
      return jsonb_build_object('ok', false, 'error', 'Estoque insuficiente para ' || v_mi.nome || ' (restam ' || v_mi.estoque || ').');
    end if;

    update public.menu_items set estoque = estoque - v_qty where id = v_mi.id;

    insert into public.estoque_log (barraca_id, menu_item_id, nome, tipo, qtd, saldo, obs)
    values (v_com.barraca_id, v_mi.id, v_mi.nome, 'venda', -v_qty, v_mi.estoque - v_qty, 'GS ' || v_com.gs);

    -- Caminho 1: Regra dinâmica (public.upsell_rules) validada no servidor
    v_rule_valid := false;
    if not v_promo_used and v_rule_id_txt ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
      select * into v_rule
      from public.upsell_rules
      where id = v_rule_id_txt::uuid
        and barraca_id = v_com.barraca_id
        and ativo = true
        and oferta_item_id = v_mi.id
      limit 1;

      if found then
        if v_rule.hora_inicio <= v_rule.hora_fim then
          v_hour_ok := (v_now_hr >= v_rule.hora_inicio and v_now_hr <= v_rule.hora_fim);
        else
          v_hour_ok := (v_now_hr >= v_rule.hora_inicio or v_now_hr <= v_rule.hora_fim);
        end if;

        if v_hour_ok then
          if v_rule.tipo = 'double' and v_qty >= 2 then
            v_rule_valid := true;
          elsif v_rule.tipo = 'bebida_comida' and v_has_bar and not v_has_other_kitchen and v_qty >= 1 then
            v_rule_valid := true;
          elsif v_rule.tipo = 'comida_bebida' and v_has_kitchen and not v_has_other_bar and v_qty >= 1 then
            v_rule_valid := true;
          elsif v_rule.tipo = 'item_combo' and v_rule.gatilho_item_id is not null and v_qty >= 1 then
            select exists (
              select 1 from jsonb_array_elements(p_items) as el
              where (el->>'mid')::uuid = v_rule.gatilho_item_id
                and coalesce((el->>'q')::int, 0) >= 1
            ) into v_rule_valid;
          elsif v_rule.tipo = 'cat_combo' and length(trim(coalesce(v_rule.gatilho_cat, ''))) > 0 and v_qty >= 1 then
            select exists (
              select 1 from jsonb_array_elements(p_items) as el
              join public.menu_items gm on gm.id = (el->>'mid')::uuid
              where gm.barraca_id = v_com.barraca_id
                and gm.id <> v_mi.id
                and lower(trim(gm.cat)) = lower(trim(v_rule.gatilho_cat))
                and coalesce((el->>'q')::int, 0) >= 1
            ) into v_rule_valid;
          end if;
        end if;
      end if;
    end if;

    if v_rule_valid then
      v_promo_used := true;
      v_promo_price := round((v_mi.preco * (100 - v_rule.desc_pct)) / 100.0, 2);
      v_promo_label := case when v_rule.tipo = 'double' then ' (2ª Dose -' else ' (Combo -' end || v_rule.desc_pct || '%)';

      if v_qty > 1 then
        v_built := v_built || jsonb_build_array(jsonb_build_object(
          'mid', v_mi.id,
          'n', v_mi.nome,
          'p', v_mi.preco,
          'custo', v_mi.custo,
          'q', v_qty - 1,
          'd', v_div,
          's', 'novo',
          'set', v_mi.setor
        ));
      end if;

      v_built := v_built || jsonb_build_array(jsonb_build_object(
        'mid', v_mi.id,
        'n', v_mi.nome || v_promo_label,
        'p', v_promo_price,
        'custo', v_mi.custo,
        'q', 1,
        'd', v_div,
        's', 'novo',
        'set', v_mi.setor,
        'promo', v_rule.tipo
      ));

    -- Caminho 2: Compatibilidade legada (flags double_ativo / bump_ativo no próprio item)
    elsif v_promo = 'double' and not v_promo_used and coalesce(v_mi.double_ativo, false) = true and v_qty >= 2 then
      v_promo_used := true;
      v_promo_price := round((v_mi.preco * (100 - coalesce(v_mi.double_desc_pct, 35))) / 100.0, 2);

      v_built := v_built || jsonb_build_array(jsonb_build_object(
        'mid', v_mi.id,
        'n', v_mi.nome,
        'p', v_mi.preco,
        'custo', v_mi.custo,
        'q', v_qty - 1,
        'd', v_div,
        's', 'novo',
        'set', v_mi.setor
      ));

      v_built := v_built || jsonb_build_array(jsonb_build_object(
        'mid', v_mi.id,
        'n', v_mi.nome || ' (2ª Dose -' || coalesce(v_mi.double_desc_pct, 35) || '%)',
        'p', v_promo_price,
        'custo', v_mi.custo,
        'q', 1,
        'd', v_div,
        's', 'novo',
        'set', v_mi.setor,
        'promo', 'double'
      ));
    elsif v_promo = 'bump' and not v_promo_used and coalesce(v_mi.bump_ativo, false) = true and v_has_bar and not v_has_other_kitchen and v_qty >= 1 then
      v_promo_used := true;
      v_promo_price := round((v_mi.preco * (100 - coalesce(v_mi.bump_desc_pct, 15))) / 100.0, 2);

      v_built := v_built || jsonb_build_array(jsonb_build_object(
        'mid', v_mi.id,
        'n', v_mi.nome || ' (Oferta -' || coalesce(v_mi.bump_desc_pct, 15) || '%)',
        'p', v_promo_price,
        'custo', v_mi.custo,
        'q', 1,
        'd', v_div,
        's', 'novo',
        'set', v_mi.setor,
        'promo', 'bump'
      ));

      if v_qty > 1 then
        v_built := v_built || jsonb_build_array(jsonb_build_object(
          'mid', v_mi.id,
          'n', v_mi.nome,
          'p', v_mi.preco,
          'custo', v_mi.custo,
          'q', v_qty - 1,
          'd', v_div,
          's', 'novo',
          'set', v_mi.setor
        ));
      end if;
    else
      v_built := v_built || jsonb_build_array(jsonb_build_object(
        'mid', v_mi.id,
        'n', v_mi.nome,
        'p', v_mi.preco,
        'custo', v_mi.custo,
        'q', v_qty,
        'd', v_div,
        's', 'novo',
        'set', v_mi.setor
      ));
    end if;
  end loop;

  insert into public.pedidos (barraca_id, comanda_id, gs, pid, pn, por, obs, obs_orig, obs_lang, idempotency_key, itens)
  values (
    v_com.barraca_id,
    v_com.id,
    v_com.gs,
    p_pid,
    coalesce(v_guest->>'nome', 'Cliente'),
    'cliente',
    v_obs,
    v_obs_orig,
    v_obs_lang,
    nullif(trim(coalesce(p_idempotency_key, '')), ''),
    v_built
  )
  returning id into v_new_id;

  return jsonb_build_object('ok', true, 'id', v_new_id);
end;
$$;

revoke all on function public.client_get_state(text) from public;
revoke all on function public.client_place_order(text, text, jsonb, text, text, text, text) from public;
grant execute on function public.client_get_state(text) to anon, authenticated;
grant execute on function public.client_place_order(text, text, jsonb, text, text, text, text) to anon, authenticated;
