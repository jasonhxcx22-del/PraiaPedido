-- ============================================================================
-- PraiaPedido — Migração: Observação nos Pedidos + 4 Paletas + Celular Único Seguro
-- Como aplicar:
--   1. Abra o painel do Supabase -> SQL Editor -> New query
--   2. Cole todo este arquivo e clique em "Run"
-- ============================================================================

-- 1. Liberar paleta '4' (Azul Praia) na tabela barracas e definir como padrão
alter table public.barracas drop constraint if exists barracas_pal_check;
alter table public.barracas add constraint barracas_pal_check check (pal in ('1', '2', '3', '4'));
alter table public.barracas alter column pal set default '4';

-- 2. Adicionar coluna obs (observação do pedido) em public.pedidos
alter table public.pedidos add column if not exists obs text not null default '';

-- 3. Atualizar client_get_state: retorna obs, oculta preços e nunca expõe device_id de terceiros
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

  -- Cardápio ativo (sem custo!)
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', m.id,
    'cat', m.cat,
    'set', m.setor,
    'nome', m.nome,
    'desc', m.descr,
    'preco', m.preco,
    'estoque', m.estoque,
    'minimo', m.minimo
  ) order by m.cat, m.nome), '[]'::jsonb)
  into v_menu
  from public.menu_items m
  where m.barraca_id = v_bar.id and m.ativo = true;

  -- Pedidos da comanda com PREÇOS REMOVIDOS pelo servidor + observação
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', p.id,
    'gs', p.gs,
    'pid', p.pid,
    'pn', p.pn,
    'por', p.por,
    'obs', coalesce(p.obs, ''),
    'em', extract(epoch from p.em) * 1000,
    'itens', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'n', elem->>'n',
        'q', (elem->>'q')::int,
        'd', coalesce((elem->>'d')::int, 0),
        's', coalesce(elem->>'s', 'novo'),
        'x', coalesce((elem->>'x')::int, 0),
        'xm', elem->>'xm'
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

-- 4. Identificação blindada: celular único em TODAS as comandas abertas da barraca + vínculo ao aparelho
drop function if exists public.client_register_guest(text, text, text);
drop function if exists public.client_register_guest(text, text, text, text);

create or replace function public.client_register_guest(
  p_tok text,
  p_nome text,
  p_fone text,
  p_device_id text default ''
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_com public.comandas;
  v_fone text := regexp_replace(coalesce(p_fone, ''), '[^0-9]', '', 'g');
  v_nome text := left(trim(coalesce(p_nome, '')), 50);
  v_dev text := left(trim(coalesce(p_device_id, '')), 80);
  v_existing_guest jsonb;
  v_existing_dev text;
  v_other_gs integer;
  v_new_pess jsonb;
begin
  if length(v_nome) < 2 then
    return jsonb_build_object('ok', false, 'error', 'Digite seu nome ou apelido.');
  end if;
  if length(v_fone) < 10 or length(v_fone) > 11 then
    return jsonb_build_object('ok', false, 'error', 'Digite o celular com DDD (10 ou 11 dígitos).');
  end if;

  select * into v_com
  from public.comandas
  where tok = trim(coalesce(p_tok, '')) and aberta = true
  for update;

  if not found then
    return jsonb_build_object('ok', false, 'error', 'Comanda encerrada ou inválida.');
  end if;

  -- Regra 1: Bloqueia mesmo número em OUTRO guarda-sol aberto da mesma barraca
  select c.gs into v_other_gs
  from public.comandas c
  where c.barraca_id = v_com.barraca_id
    and c.aberta = true
    and c.id <> v_com.id
    and coalesce(c.pess, '{}'::jsonb) ? v_fone
  limit 1;

  if v_other_gs is not null then
    return jsonb_build_object(
      'ok', false,
      'error', 'Este celular já está ativo no Guarda-Sol #' || lpad(v_other_gs::text, 2, '0') || '. Se trocou de mesa, solicite a transferência ao atendente.'
    );
  end if;

  -- Regra 2: Bloqueia mesmo número no MESMO guarda-sol se for outro aparelho
  if coalesce(v_com.pess, '{}'::jsonb) ? v_fone then
    v_existing_guest := v_com.pess -> v_fone;
    v_existing_dev := coalesce(v_existing_guest->>'device_id', '');
    if v_existing_dev <> '' and v_dev <> '' and v_existing_dev = v_dev then
      return jsonb_build_object('ok', true, 'pid', v_fone, 'reconnected', true);
    end if;
    return jsonb_build_object(
      'ok', false,
      'error', 'Este celular já está cadastrado neste guarda-sol. Cada pessoa deve se cadastrar com seu próprio número.'
    );
  end if;

  v_new_pess := coalesce(v_com.pess, '{}'::jsonb) || jsonb_build_object(
    v_fone, jsonb_build_object('id', v_fone, 'nome', v_nome, 'fone', v_fone, 'device_id', v_dev)
  );

  update public.comandas set pess = v_new_pess where id = v_com.id;

  return jsonb_build_object('ok', true, 'pid', v_fone);
end;
$$;

-- 5. Atualizar client_place_order para salvar observação com segurança
drop function if exists public.client_place_order(text, text, jsonb, text);
drop function if exists public.client_place_order(text, text, jsonb, text, text);

create or replace function public.client_place_order(
  p_tok text,
  p_pid text,
  p_items jsonb,
  p_idempotency_key text,
  p_obs text default ''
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
  v_mi public.menu_items;
  v_built jsonb := '[]'::jsonb;
  v_new_id uuid;
  v_obs text := left(trim(coalesce(p_obs, '')), 240);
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

  for v_elem in select * from jsonb_array_elements(p_items)
  loop
    v_mid := (v_elem->>'mid')::uuid;
    v_qty := greatest(1, least(50, coalesce((v_elem->>'q')::int, 1)));
    v_div := case when coalesce((v_elem->>'d')::int, 0) = 1 then 1 else 0 end;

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
  end loop;

  insert into public.pedidos (barraca_id, comanda_id, gs, pid, pn, por, obs, idempotency_key, itens)
  values (v_com.barraca_id, v_com.id, v_com.gs, p_pid, coalesce(v_guest->>'nome', 'Cliente'), 'cliente', v_obs, nullif(trim(coalesce(p_idempotency_key, '')), ''), v_built)
  returning id into v_new_id;

  return jsonb_build_object('ok', true, 'id', v_new_id);
end;
$$;

revoke all on function public.client_get_state(text) from public;
revoke all on function public.client_register_guest(text, text, text, text) from public;
revoke all on function public.client_place_order(text, text, jsonb, text, text) from public;
grant execute on function public.client_get_state(text) to anon, authenticated;
grant execute on function public.client_register_guest(text, text, text, text) to anon, authenticated;
grant execute on function public.client_place_order(text, text, jsonb, text, text) to anon, authenticated;
