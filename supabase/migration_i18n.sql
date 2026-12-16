-- ============================================================================
-- PraiaPedido — Migração: Cardápio Trilíngue (PT/EN/ES) + Tradução Reversa de Obs
-- Como aplicar:
--   1. Abra o painel do Supabase -> SQL Editor -> New query
--   2. Cole todo este arquivo e clique em "Run"
-- ============================================================================

-- 1. Colunas de tradução em public.menu_items (EN e ES salvos 1x no cadastro)
alter table public.menu_items add column if not exists nome_en text not null default '';
alter table public.menu_items add column if not exists descr_en text not null default '';
alter table public.menu_items add column if not exists nome_es text not null default '';
alter table public.menu_items add column if not exists descr_es text not null default '';

-- 2. Colunas de observação original e idioma em public.pedidos (para auditoria no KDS)
alter table public.pedidos add column if not exists obs_orig text not null default '';
alter table public.pedidos add column if not exists obs_lang text not null default 'pt';

-- 3. Pré-popular traduções gastronômicas naturais para itens padrão brasileiros
update public.menu_items set
  nome_en = case when nome_en = '' then 'Fresh Coconut Water' else nome_en end,
  descr_en = case when descr_en = '' then 'Chilled green coconut or 400ml cup served on the beach' else descr_en end,
  nome_es = case when nome_es = '' then 'Agua de Coco Natural' else nome_es end,
  descr_es = case when descr_es = '' then 'Bien fría en el coco o en vaso de 400ml frente al mar' else descr_es end
where nome ilike '%água de coco%' or nome ilike '%agua de coco%';

update public.menu_items set
  nome_en = case when nome_en = '' then 'Ice-Cold Beer 600ml' else nome_en end,
  descr_en = case when descr_en = '' then 'Served ice-cold with sharing glasses' else descr_en end,
  nome_es = case when nome_es = '' then 'Cerveza Bien Fría 600ml' else nome_es end,
  descr_es = case when descr_es = '' then 'Servida helada con vasos para compartir' else descr_es end
where nome ilike '%cerveja%';

update public.menu_items set
  nome_en = case when nome_en = '' then 'Lime Caipirinha' else nome_en end,
  descr_en = case when descr_en = '' then 'Fresh Tahiti lime, ice, sugar and artisanal cachaça' else descr_en end,
  nome_es = case when nome_es = '' then 'Caipiriña de Lima' else nome_es end,
  descr_es = case when descr_es = '' then 'Lima fresca, hielo, azúcar y cachaça artesanal' else descr_es end
where nome ilike '%caipirinha%';

update public.menu_items set
  nome_en = case when nome_en = '' then 'Chilled Soda Can 350ml' else nome_en end,
  descr_en = case when descr_en = '' then 'Cola, guaraná or lemon-lime served cold' else descr_en end,
  nome_es = case when nome_es = '' then 'Refresco en Lata 350ml' else nome_es end,
  descr_es = case when descr_es = '' then 'Cola, guaraná o lima-limón bien fríos' else descr_es end
where nome ilike '%refrigerante%';

update public.menu_items set
  nome_en = case when nome_en = '' then 'Crispy Breaded Fish Strips' else nome_en end,
  descr_en = case when descr_en = '' then '500g crispy fish fillet strips with tartar sauce and lime' else descr_en end,
  nome_es = case when nome_es = '' then 'Tiras de Pescado Empanizado' else nome_es end,
  descr_es = case when descr_es = '' then '500g de filete crujiente con salsa tártara y limón' else descr_es end
where nome ilike '%isca de peixe%';

update public.menu_items set
  nome_en = case when nome_en = '' then 'Garlic Sautéed Shrimp' else nome_en end,
  descr_en = case when descr_en = '' then '400g shrimp sautéed in olive oil and golden garlic' else descr_en end,
  nome_es = case when nome_es = '' then 'Camarones al Ajillo' else nome_es end,
  descr_es = case when descr_es = '' then '400g de camarones salteados en aceite de oliva y ajo dorado' else descr_es end
where nome ilike '%camarão%' and nome not ilike '%pastel%';

update public.menu_items set
  nome_en = case when nome_en = '' then 'Crispy French Fries' else nome_en end,
  descr_en = case when descr_en = '' then '500g freshly fried golden crispy portion' else descr_en end,
  nome_es = case when nome_es = '' then 'Papas Fritas Crujientes' else nome_es end,
  descr_es = case when descr_es = '' then 'Porción entera de 500g recién hecha y bien crujiente' else descr_es end
where nome ilike '%batata frita%';

update public.menu_items set
  nome_en = case when nome_en = '' then 'Crispy Shrimp Pastry' else nome_en end,
  descr_en = case when descr_en = '' then 'Golden crispy pastry filled with seasoned shrimp and cream cheese' else descr_en end,
  nome_es = case when nome_es = '' then 'Empanada Crujiente de Camarón' else nome_es end,
  descr_es = case when descr_es = '' then 'Masa crujiente rellena de camarón sazonado y queso crema' else descr_es end
where nome ilike '%pastel%' and nome ilike '%camar%';

update public.menu_items set
  nome_en = case when nome_en = '' then 'Fresh Chicken Sandwich' else nome_en end,
  descr_en = case when descr_en = '' then 'Whole wheat bread, shredded chicken, grated carrot and light mayo' else descr_en end,
  nome_es = case when nome_es = '' then 'Sándwich Natural de Pollo' else nome_es end,
  descr_es = case when descr_es = '' then 'Pan integral, pollo desmenuzado, zanahoria rallada y mayonesa ligera' else descr_es end
where nome ilike '%sanduíche%' or nome ilike '%sanduiche%';

update public.menu_items set
  nome_en = case when nome_en = '' then 'Açaí Bowl 300ml' else nome_en end,
  descr_en = case when descr_en = '' then 'Served with sliced banana and crunchy granola' else descr_en end,
  nome_es = case when nome_es = '' then 'Bowl de Açaí 300ml' else nome_es end,
  descr_es = case when descr_es = '' then 'Acompañado de plátano en rodajas y granola crujiente' else descr_es end
where nome ilike '%açaí%' or nome ilike '%acai%';

update public.menu_items set
  nome_en = case when nome_en = '' then 'Tropical Fruit Popsicle' else nome_en end,
  descr_en = case when descr_en = '' then 'Coconut, lime, strawberry or passion fruit flavors' else descr_en end,
  nome_es = case when nome_es = '' then 'Paleta de Frutas Tropicales' else nome_es end,
  descr_es = case when descr_es = '' then 'Sabores de coco, limón, fresa o maracuyá' else descr_es end
where nome ilike '%picolé%' or nome ilike '%picole%';

update public.menu_items set
  nome_en = case when nome_en = '' then 'Brazilian Fish Moqueca (Serves 2)' else nome_en end,
  descr_en = case when descr_en = '' then 'Fish stew in coconut milk & mild palm oil, served with rice and pirão' else descr_en end,
  nome_es = case when nome_es = '' then 'Moqueca de Pescado (Para 2)' else nome_es end,
  descr_es = case when descr_es = '' then 'Pescado en leche de coco y aceite de palma suave, con arroz y pirão' else descr_es end
where nome ilike '%moqueca%';

-- 4. Atualizar client_get_state para retornar traduções do cardápio + obs_orig/obs_lang dos pedidos (preços continuam ocultos nos pedidos!)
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

  -- Cardápio ativo (sem custo!) com flags de Upsell + traduções EN/ES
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

  -- Pedidos da comanda com PREÇOS REMOVIDOS pelo servidor + observação e idioma original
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

  -- Pessoas da mesa sem expor device_id privado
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
    'pedidos', v_peds
  );
end;
$$;

-- 5. Atualizar client_place_order (7 argumentos) preservando 100% da validação de Upsell + salvando obs_orig e obs_lang
drop function if exists public.client_place_order(text, text, jsonb, text, text);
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
  v_mi public.menu_items;
  v_built jsonb := '[]'::jsonb;
  v_new_id uuid;
  v_obs text := left(trim(coalesce(p_obs, '')), 240);
  v_obs_orig text := left(trim(coalesce(p_obs_orig, '')), 240);
  v_obs_lang text := case when lower(trim(coalesce(p_obs_lang, 'pt'))) in ('en', 'es') then lower(trim(p_obs_lang)) else 'pt' end;
  v_has_bar boolean := false;
  v_has_other_kitchen boolean := false;
  v_promo_used boolean := false;
  v_promo_price numeric(10, 2);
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

  -- Verifica elegibilidade da Regra 2 (Bebida -> Comida) antes de processar o carrinho
  select
    coalesce(bool_or(lower(m.setor) in ('bar', 'bebidas') and coalesce(el->>'promo', '') <> 'bump'), false),
    coalesce(bool_or(lower(m.setor) not in ('bar', 'bebidas') and coalesce(el->>'promo', '') <> 'bump'), false)
  into v_has_bar, v_has_other_kitchen
  from jsonb_array_elements(p_items) as el
  join public.menu_items m on m.id = (el->>'mid')::uuid
  where m.barraca_id = v_com.barraca_id and m.ativo = true;

  for v_elem in select * from jsonb_array_elements(p_items)
  loop
    v_mid := (v_elem->>'mid')::uuid;
    v_qty := greatest(1, least(50, coalesce((v_elem->>'q')::int, 1)));
    v_div := case when coalesce((v_elem->>'d')::int, 0) = 1 then 1 else 0 end;
    v_promo := coalesce(v_elem->>'promo', '');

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

    if v_promo = 'double' and not v_promo_used and coalesce(v_mi.double_ativo, false) = true and v_qty >= 2 then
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
