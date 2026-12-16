-- ============================================================================
-- PraiaPedido — Schema SQL de Produção para Supabase (Multi-Tenant + RLS + Realtime)
-- Como aplicar:
--   1. Abra o painel do Supabase -> menu esquerdo "SQL Editor" -> "New query"
--   2. Cole todo este arquivo e clique em "Run"
-- ============================================================================

create extension if not exists "pgcrypto";

-- Schema privado para funções internas de autorização (não exposto pela Data API)
create schema if not exists private;

-- ============================================================================
-- 1. TABELAS PRINCIPAIS
-- ============================================================================

create table if not exists public.barracas (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references auth.users(id) on delete cascade,
  slug text not null unique,
  nome text not null default 'Minha Barraca',
  gs_count integer not null default 20 check (gs_count between 1 and 100),
  pal text not null default '3' check (pal in ('1', '2', '3')),
  staff_pin char(4) not null default '1234',
  created_at timestamptz not null default now()
);
create index if not exists idx_barracas_owner_id on public.barracas (owner_id);

create table if not exists public.menu_items (
  id uuid primary key default gen_random_uuid(),
  barraca_id uuid not null references public.barracas(id) on delete cascade,
  cat text not null default 'Bebidas',
  setor text not null default 'Cozinha',
  nome text not null,
  descr text not null default '',
  preco numeric(10, 2) not null check (preco > 0),
  custo numeric(10, 2) not null default 0 check (custo >= 0),
  estoque integer not null default 20 check (estoque >= 0),
  minimo integer not null default 5 check (minimo >= 0),
  ativo boolean not null default true,
  created_at timestamptz not null default now()
);
create index if not exists idx_menu_items_barraca on public.menu_items (barraca_id);

create table if not exists public.comandas (
  id uuid primary key default gen_random_uuid(),
  barraca_id uuid not null references public.barracas(id) on delete cascade,
  gs integer not null check (gs between 1 and 200),
  aberta boolean not null default true,
  aberta_em timestamptz not null default now(),
  fechada_em timestamptz,
  tok text not null unique default substr(replace(gen_random_uuid()::text, '-', ''), 1, 16),
  pin char(4) not null,
  pess jsonb not null default '{}'::jsonb,
  pagos jsonb not null default '[]'::jsonb,
  ch jsonb not null default '{}'::jsonb
);
create index if not exists idx_comandas_barraca_aberta on public.comandas (barraca_id, aberta);
create index if not exists idx_comandas_tok on public.comandas (tok);

create table if not exists public.pedidos (
  id uuid primary key default gen_random_uuid(),
  barraca_id uuid not null references public.barracas(id) on delete cascade,
  comanda_id uuid not null references public.comandas(id) on delete cascade,
  gs integer not null,
  pid text not null,
  pn text not null,
  por text not null default 'cliente' check (por in ('cliente', 'garçom')),
  em timestamptz not null default now(),
  pronto_em timestamptz,
  idempotency_key text unique,
  itens jsonb not null default '[]'::jsonb
);
create index if not exists idx_pedidos_barraca on public.pedidos (barraca_id, em asc);
create index if not exists idx_pedidos_comanda on public.pedidos (comanda_id, em asc);

create table if not exists public.historico_vendas (
  id uuid primary key default gen_random_uuid(),
  barraca_id uuid not null references public.barracas(id) on delete cascade,
  comanda_id uuid references public.comandas(id) on delete set null,
  gs integer not null,
  cliente_nome text not null default 'Cliente',
  subtotal numeric(10, 2) not null default 0,
  taxa numeric(10, 2) not null default 0,
  total numeric(10, 2) not null default 0,
  pagamento text not null default 'pix' check (pagamento in ('pix', 'cartao', 'dinheiro')),
  fechada_em timestamptz not null default now(),
  itens jsonb not null default '[]'::jsonb
);
create index if not exists idx_historico_barraca_data on public.historico_vendas (barraca_id, fechada_em desc);

create table if not exists public.estoque_log (
  id uuid primary key default gen_random_uuid(),
  barraca_id uuid not null references public.barracas(id) on delete cascade,
  menu_item_id uuid references public.menu_items(id) on delete set null,
  nome text not null,
  tipo text not null check (tipo in ('entrada', 'venda', 'perda', 'ajuste', 'estorno')),
  qtd integer not null,
  saldo integer not null,
  obs text not null default '',
  ts timestamptz not null default now()
);
create index if not exists idx_estoque_log_barraca on public.estoque_log (barraca_id, ts desc);

-- ============================================================================
-- 2. SEGURANÇA: ROW LEVEL SECURITY (RLS) + HELPER PRIVADO
-- ============================================================================

create or replace function private.owns_barraca(p_barraca_id uuid)
returns boolean
language sql
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.barracas b
    where b.id = p_barraca_id
      and b.owner_id = (select auth.uid())
  );
$$;

revoke all on function private.owns_barraca(uuid) from public, anon, authenticated;
grant execute on function private.owns_barraca(uuid) to authenticated;

-- Habilita RLS em 100% das tabelas expostas
alter table public.barracas enable row level security;
alter table public.menu_items enable row level security;
alter table public.comandas enable row level security;
alter table public.pedidos enable row level security;
alter table public.historico_vendas enable row level security;
alter table public.estoque_log enable row level security;

-- Remove permissões diretas do papel anônimo (clientes usam apenas RPCs validadas por token!)
revoke all on public.barracas, public.menu_items, public.comandas, public.pedidos, public.historico_vendas, public.estoque_log from anon;
grant select, insert, update, delete on public.barracas, public.menu_items, public.comandas, public.pedidos, public.historico_vendas, public.estoque_log to authenticated;

-- Policies: BARRACAS
drop policy if exists barracas_select_own on public.barracas;
create policy barracas_select_own on public.barracas for select to authenticated
  using ((select auth.uid()) = owner_id);

drop policy if exists barracas_insert_own on public.barracas;
create policy barracas_insert_own on public.barracas for insert to authenticated
  with check ((select auth.uid()) = owner_id);

drop policy if exists barracas_update_own on public.barracas;
create policy barracas_update_own on public.barracas for update to authenticated
  using ((select auth.uid()) = owner_id)
  with check ((select auth.uid()) = owner_id);

drop policy if exists barracas_delete_own on public.barracas;
create policy barracas_delete_own on public.barracas for delete to authenticated
  using ((select auth.uid()) = owner_id);

-- Policies: MENU_ITEMS
drop policy if exists menu_select_own on public.menu_items;
create policy menu_select_own on public.menu_items for select to authenticated
  using ((select private.owns_barraca(barraca_id)));

drop policy if exists menu_insert_own on public.menu_items;
create policy menu_insert_own on public.menu_items for insert to authenticated
  with check ((select private.owns_barraca(barraca_id)));

drop policy if exists menu_update_own on public.menu_items;
create policy menu_update_own on public.menu_items for update to authenticated
  using ((select private.owns_barraca(barraca_id)))
  with check ((select private.owns_barraca(barraca_id)));

drop policy if exists menu_delete_own on public.menu_items;
create policy menu_delete_own on public.menu_items for delete to authenticated
  using ((select private.owns_barraca(barraca_id)));

-- Policies: COMANDAS
drop policy if exists comandas_select_own on public.comandas;
create policy comandas_select_own on public.comandas for select to authenticated
  using ((select private.owns_barraca(barraca_id)));

drop policy if exists comandas_insert_own on public.comandas;
create policy comandas_insert_own on public.comandas for insert to authenticated
  with check ((select private.owns_barraca(barraca_id)));

drop policy if exists comandas_update_own on public.comandas;
create policy comandas_update_own on public.comandas for update to authenticated
  using ((select private.owns_barraca(barraca_id)))
  with check ((select private.owns_barraca(barraca_id)));

drop policy if exists comandas_delete_own on public.comandas;
create policy comandas_delete_own on public.comandas for delete to authenticated
  using ((select private.owns_barraca(barraca_id)));

-- Policies: PEDIDOS
drop policy if exists pedidos_select_own on public.pedidos;
create policy pedidos_select_own on public.pedidos for select to authenticated
  using ((select private.owns_barraca(barraca_id)));

drop policy if exists pedidos_insert_own on public.pedidos;
create policy pedidos_insert_own on public.pedidos for insert to authenticated
  with check ((select private.owns_barraca(barraca_id)));

drop policy if exists pedidos_update_own on public.pedidos;
create policy pedidos_update_own on public.pedidos for update to authenticated
  using ((select private.owns_barraca(barraca_id)))
  with check ((select private.owns_barraca(barraca_id)));

drop policy if exists pedidos_delete_own on public.pedidos;
create policy pedidos_delete_own on public.pedidos for delete to authenticated
  using ((select private.owns_barraca(barraca_id)));

-- Policies: HISTORICO_VENDAS
drop policy if exists hist_select_own on public.historico_vendas;
create policy hist_select_own on public.historico_vendas for select to authenticated
  using ((select private.owns_barraca(barraca_id)));

drop policy if exists hist_insert_own on public.historico_vendas;
create policy hist_insert_own on public.historico_vendas for insert to authenticated
  with check ((select private.owns_barraca(barraca_id)));

-- Policies: ESTOQUE_LOG
drop policy if exists estlog_select_own on public.estoque_log;
create policy estlog_select_own on public.estoque_log for select to authenticated
  using ((select private.owns_barraca(barraca_id)));

drop policy if exists estlog_insert_own on public.estoque_log;
create policy estlog_insert_own on public.estoque_log for insert to authenticated
  with check ((select private.owns_barraca(barraca_id)));

-- ============================================================================
-- 3. RPC DE ONBOARDING DO DONO (CRIA BARRACA + CARDÁPIO INICIAL)
-- ============================================================================

create or replace function public.setup_owner_barraca(p_nome text, p_gs integer default 20)
returns public.barracas
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v_existing public.barracas;
  v_created public.barracas;
  v_slug text;
  v_clean_name text;
begin
  if v_uid is null then
    raise exception 'Usuário não autenticado.';
  end if;

  select * into v_existing from public.barracas where owner_id = v_uid limit 1;
  if found then
    return v_existing;
  end if;

  v_clean_name := coalesce(nullif(trim(p_nome), ''), 'Barraca Sol & Mar');
  v_slug := regexp_replace(lower(v_clean_name), '[^a-z0-9]+', '-', 'g');
  v_slug := trim(both '-' from v_slug);
  if length(v_slug) < 3 then v_slug := 'barraca'; end if;
  v_slug := left(v_slug, 24) || '-' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 4);

  insert into public.barracas (owner_id, slug, nome, gs_count, pal)
  values (v_uid, v_slug, v_clean_name, greatest(1, least(100, coalesce(p_gs, 20))), '3')
  returning * into v_created;

  -- Cardápio inicial realista para começar a operar imediatamente
  insert into public.menu_items (barraca_id, cat, setor, nome, descr, preco, custo, estoque, minimo) values
    (v_created.id, 'Bebidas', 'bar', 'Água de Coco Natural', 'Geladinha no coco ou no copo 400ml à beira-mar', 10.00, 4.00, 48, 20),
    (v_created.id, 'Bebidas', 'bar', 'Cerveja Gelada 600ml', 'Trincando de gelada com copos americanos', 18.00, 9.50, 96, 36),
    (v_created.id, 'Bebidas', 'bar', 'Caipirinha de Limão', 'Limão taiti fresco, gelo e cachaça artesanal', 22.00, 6.00, 40, 15),
    (v_created.id, 'Bebidas', 'bar', 'Refrigerante Lata 350ml', 'Cola, guaraná ou limão bem gelados', 7.50, 3.20, 36, 12),
    (v_created.id, 'Porções', 'coz', 'Isca de Peixe Empanada', '500g de filé de peixe crocante com molho tártaro e limão', 64.00, 24.00, 14, 6),
    (v_created.id, 'Porções', 'coz', 'Camarão ao Alho e Óleo', '400g de camarões salteados no azeite e alho dourado', 78.00, 38.00, 12, 5),
    (v_created.id, 'Porções', 'coz', 'Batata Frita Crocante', 'Porção inteira de 500g sequinha feita na hora', 36.00, 9.00, 22, 8),
    (v_created.id, 'Lanches', 'coz', 'Pastel de Camarão', 'Massa crocante recheada com camarão temperado e catupiry', 18.00, 6.50, 20, 8),
    (v_created.id, 'Sobremesas', 'bar', 'Açaí na Tigela 300ml', 'Acompanha banana fatiada e granola crocante', 19.00, 7.50, 25, 10),
    (v_created.id, 'Pratos', 'coz', 'Moqueca de Peixe (Serve 2)', 'Postas de peixe no leite de coco, arroz e pirão', 145.00, 52.00, 8, 3);

  return v_created;
end;
$$;

revoke all on function public.setup_owner_barraca(text, integer) from public, anon;
grant execute on function public.setup_owner_barraca(text, integer) to authenticated;

-- ============================================================================
-- 4. RPCs BLINDADAS PARA O CLIENTE ANÔNIMO (VIA QR CODE OU PIN)
--    - Nunca expõe custos, financeiro ou outras mesas
--    - Nunca retorna preços nos pedidos da comanda (privacidade no servidor!)
--    - Busca preços no banco e abate estoque atomicamente com idempotência
-- ============================================================================

-- 4.1 Acesso por Código da Barraca + Guarda-Sol + PIN
create or replace function public.client_enter_by_pin(p_slug text, p_gs integer, p_pin text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tok text;
begin
  select c.tok into v_tok
  from public.comandas c
  join public.barracas b on b.id = c.barraca_id
  where lower(b.slug) = lower(trim(coalesce(p_slug, '')))
    and c.aberta = true
    and c.gs = p_gs
    and c.pin = trim(coalesce(p_pin, ''))
  limit 1;

  if v_tok is null then
    return jsonb_build_object('ok', false, 'error', 'Barraca, guarda-sol ou PIN incorreto.');
  end if;

  return jsonb_build_object('ok', true, 'tok', v_tok);
end;
$$;

-- 4.2 Leitura segura do estado do cliente (sem custos e sem preços nos pedidos!)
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

  -- Pedidos da comanda com PREÇOS REMOVIDOS pelo servidor (regra de privacidade)
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', p.id,
    'gs', p.gs,
    'pid', p.pid,
    'pn', p.pn,
    'por', p.por,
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

  -- Apenas os IDs de quem já pagou (sem valores financeiros)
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
      'pess', v_com.pess,
      'ch', v_com.ch,
      'pagosIds', v_pagos_ids
    ),
    'menu', v_menu,
    'pedidos', v_peds
  );
end;
$$;

-- 4.3 Identificação do banhista na comanda
create or replace function public.client_register_guest(p_tok text, p_nome text, p_fone text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_com public.comandas;
  v_fone text := regexp_replace(coalesce(p_fone, ''), '[^0-9]', '', 'g');
  v_nome text := left(trim(coalesce(p_nome, '')), 50);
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

  v_new_pess := coalesce(v_com.pess, '{}'::jsonb) || jsonb_build_object(
    v_fone, jsonb_build_object('id', v_fone, 'nome', v_nome, 'fone', v_fone)
  );

  update public.comandas set pess = v_new_pess where id = v_com.id;

  return jsonb_build_object('ok', true, 'pid', v_fone);
end;
$$;

-- 4.4 Envio de pedido blindado no servidor (trava preço oficial + abate estoque + idempotência 4G)
create or replace function public.client_place_order(
  p_tok text,
  p_pid text,
  p_items jsonb,
  p_idempotency_key text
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
begin
  -- Idempotência: se o 4G oscilou e reenviou a mesma chave, não duplica o pedido!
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

  -- Valida cada item, trava linha no banco, confere preço oficial e abate estoque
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

  insert into public.pedidos (barraca_id, comanda_id, gs, pid, pn, por, idempotency_key, itens)
  values (v_com.barraca_id, v_com.id, v_com.gs, p_pid, coalesce(v_guest->>'nome', 'Cliente'), 'cliente', nullif(trim(coalesce(p_idempotency_key, '')), ''), v_built)
  returning id into v_new_id;

  return jsonb_build_object('ok', true, 'id', v_new_id);
end;
$$;

-- 4.5 Chamar garçom ou pedir a conta
create or replace function public.client_call_service(p_tok text, p_pid text, p_tipo text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_com public.comandas;
  v_guest jsonb;
  v_ch jsonb;
begin
  if p_tipo not in ('garcom', 'conta') then
    return jsonb_build_object('ok', false, 'error', 'Tipo de chamado inválido.');
  end if;

  select * into v_com
  from public.comandas
  where tok = trim(coalesce(p_tok, '')) and aberta = true
  for update;

  if not found then
    return jsonb_build_object('ok', false, 'error', 'Comanda encerrada ou inválida.');
  end if;

  v_guest := v_com.pess -> p_pid;
  v_ch := coalesce(v_com.ch, '{}'::jsonb) || jsonb_build_object(
    p_tipo, jsonb_build_object(
      'em', floor(extract(epoch from now()) * 1000),
      'nome', coalesce(v_guest->>'nome', 'Cliente')
    )
  );

  update public.comandas set ch = v_ch where id = v_com.id;
  return jsonb_build_object('ok', true);
end;
$$;

-- Permissões das RPCs do cliente (anon e authenticated)
revoke all on function public.client_enter_by_pin(text, integer, text) from public;
revoke all on function public.client_get_state(text) from public;
revoke all on function public.client_register_guest(text, text, text) from public;
revoke all on function public.client_place_order(text, text, jsonb, text) from public;
revoke all on function public.client_call_service(text, text, text) from public;

grant execute on function public.client_enter_by_pin(text, integer, text) to anon, authenticated;
grant execute on function public.client_get_state(text) to anon, authenticated;
grant execute on function public.client_register_guest(text, text, text) to anon, authenticated;
grant execute on function public.client_place_order(text, text, jsonb, text) to anon, authenticated;
grant execute on function public.client_call_service(text, text, text) to anon, authenticated;

-- ============================================================================
-- 5. SUPABASE REALTIME (SINCRONIZAÇÃO AO VIVO ENTRE APARELHOS)
-- ============================================================================

do $$
begin
  if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'comandas') then
    alter publication supabase_realtime add table public.comandas;
  end if;
  if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'pedidos') then
    alter publication supabase_realtime add table public.pedidos;
  end if;
  if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'menu_items') then
    alter publication supabase_realtime add table public.menu_items;
  end if;
  if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'historico_vendas') then
    alter publication supabase_realtime add table public.historico_vendas;
  end if;
  if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'estoque_log') then
    alter publication supabase_realtime add table public.estoque_log;
  end if;
end $$;
