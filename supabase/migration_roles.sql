-- ============================================================================
-- PraiaPedido — Migração: Perfis de Equipe (Dono / Atendente / Cozinha) + Convites
-- Rode este script no SQL Editor do Supabase (100% seguro p/ rodar sobre o banco atual)
-- ============================================================================

-- 1. Garantir setores livres no cardápio
alter table public.menu_items drop constraint if exists menu_items_setor_check;
alter table public.menu_items alter column setor set default 'Cozinha';

-- 2. Tabela de Membros da Barraca (perfis reais por usuário)
create table if not exists public.barraca_membros (
  id uuid primary key default gen_random_uuid(),
  barraca_id uuid not null references public.barracas(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  email text not null,
  nome text not null default '',
  role text not null check (role in ('dono', 'atendente', 'cozinha')),
  ativo boolean not null default true,
  created_at timestamptz not null default now(),
  unique (barraca_id, user_id)
);
create index if not exists idx_membros_barraca on public.barraca_membros (barraca_id);
create index if not exists idx_membros_user on public.barraca_membros (user_id);

-- 3. Tabela de Convites (por e-mail autorizado + link p/ WhatsApp)
create table if not exists public.barraca_convites (
  id uuid primary key default gen_random_uuid(),
  barraca_id uuid not null references public.barracas(id) on delete cascade,
  email text not null default '',
  nome text not null default '',
  role text not null check (role in ('dono', 'atendente', 'cozinha')),
  token text not null unique default substr(replace(gen_random_uuid()::text, '-', ''), 1, 16),
  usado boolean not null default false,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists idx_convites_barraca on public.barraca_convites (barraca_id);
create index if not exists idx_convites_email on public.barraca_convites (lower(email));
create index if not exists idx_convites_token on public.barraca_convites (token);

-- 4. Migrar todos os donos já existentes para barraca_membros como 'dono'
insert into public.barraca_membros (barraca_id, user_id, email, nome, role)
select b.id, b.owner_id, coalesce(u.email, ''), coalesce(split_part(u.email, '@', 1), 'Dono'), 'dono'
from public.barracas b
join auth.users u on u.id = b.owner_id
on conflict (barraca_id, user_id) do nothing;

-- 5. Helpers privados de autorização por cargo (schema private, não exposto pela API)
create or replace function private.member_role(p_barraca_id uuid)
returns text
language sql
security definer
set search_path = ''
as $$
  select coalesce(
    (
      select m.role
      from public.barraca_membros m
      where m.barraca_id = p_barraca_id
        and m.user_id = (select auth.uid())
        and m.ativo = true
      limit 1
    ),
    (
      select 'dono'::text
      from public.barracas b
      where b.id = p_barraca_id
        and b.owner_id = (select auth.uid())
      limit 1
    )
  );
$$;

create or replace function private.is_dono(p_barraca_id uuid)
returns boolean
language sql
security definer
set search_path = ''
as $$
  select (select private.member_role(p_barraca_id)) = 'dono';
$$;

create or replace function private.is_staff(p_barraca_id uuid)
returns boolean
language sql
security definer
set search_path = ''
as $$
  select (select private.member_role(p_barraca_id)) in ('dono', 'atendente');
$$;

create or replace function private.is_any_member(p_barraca_id uuid)
returns boolean
language sql
security definer
set search_path = ''
as $$
  select (select private.member_role(p_barraca_id)) in ('dono', 'atendente', 'cozinha');
$$;

revoke all on function private.member_role(uuid) from public, anon, authenticated;
revoke all on function private.is_dono(uuid) from public, anon, authenticated;
revoke all on function private.is_staff(uuid) from public, anon, authenticated;
revoke all on function private.is_any_member(uuid) from public, anon, authenticated;

grant execute on function private.member_role(uuid) to authenticated;
grant execute on function private.is_dono(uuid) to authenticated;
grant execute on function private.is_staff(uuid) to authenticated;
grant execute on function private.is_any_member(uuid) to authenticated;

-- 6. Habilitar RLS e Grants nas novas tabelas
alter table public.barraca_membros enable row level security;
alter table public.barraca_convites enable row level security;

revoke all on public.barraca_membros, public.barraca_convites from anon;
grant select, insert, update, delete on public.barraca_membros, public.barraca_convites to authenticated;

-- 7. Recriar Policies RLS por cargo em TODAS as tabelas

-- BARRACAS: todos os membros lêem; só DONO altera/apaga
drop policy if exists barracas_select_own on public.barracas;
create policy barracas_select_own on public.barracas for select to authenticated
  using ((select private.is_any_member(id)));

drop policy if exists barracas_insert_own on public.barracas;
create policy barracas_insert_own on public.barracas for insert to authenticated
  with check ((select auth.uid()) = owner_id);

drop policy if exists barracas_update_own on public.barracas;
create policy barracas_update_own on public.barracas for update to authenticated
  using ((select private.is_dono(id)))
  with check ((select private.is_dono(id)));

drop policy if exists barracas_delete_own on public.barracas;
create policy barracas_delete_own on public.barracas for delete to authenticated
  using ((select private.is_dono(id)));

-- MENU_ITEMS: todos lêem; DONO cria/edita/remove; ATENDENTE atualiza estoque em venda/estorno
drop policy if exists menu_select_own on public.menu_items;
create policy menu_select_own on public.menu_items for select to authenticated
  using ((select private.is_any_member(barraca_id)));

drop policy if exists menu_insert_own on public.menu_items;
create policy menu_insert_own on public.menu_items for insert to authenticated
  with check ((select private.is_dono(barraca_id)));

drop policy if exists menu_update_own on public.menu_items;
create policy menu_update_own on public.menu_items for update to authenticated
  using ((select private.is_staff(barraca_id)))
  with check ((select private.is_staff(barraca_id)));

drop policy if exists menu_delete_own on public.menu_items;
create policy menu_delete_own on public.menu_items for delete to authenticated
  using ((select private.is_dono(barraca_id)));

-- COMANDAS: todos lêem; DONO e ATENDENTE abrem/editam/fecham; só DONO apaga
drop policy if exists comandas_select_own on public.comandas;
create policy comandas_select_own on public.comandas for select to authenticated
  using ((select private.is_any_member(barraca_id)));

drop policy if exists comandas_insert_own on public.comandas;
create policy comandas_insert_own on public.comandas for insert to authenticated
  with check ((select private.is_staff(barraca_id)));

drop policy if exists comandas_update_own on public.comandas;
create policy comandas_update_own on public.comandas for update to authenticated
  using ((select private.is_staff(barraca_id)))
  with check ((select private.is_staff(barraca_id)));

drop policy if exists comandas_delete_own on public.comandas;
create policy comandas_delete_own on public.comandas for delete to authenticated
  using ((select private.is_dono(barraca_id)));

-- PEDIDOS: todos lêem e atualizam status (Cozinha marca pronto); DONO e ATENDENTE criam; só DONO apaga
drop policy if exists pedidos_select_own on public.pedidos;
create policy pedidos_select_own on public.pedidos for select to authenticated
  using ((select private.is_any_member(barraca_id)));

drop policy if exists pedidos_insert_own on public.pedidos;
create policy pedidos_insert_own on public.pedidos for insert to authenticated
  with check ((select private.is_staff(barraca_id)));

drop policy if exists pedidos_update_own on public.pedidos;
create policy pedidos_update_own on public.pedidos for update to authenticated
  using ((select private.is_any_member(barraca_id)))
  with check ((select private.is_any_member(barraca_id)));

drop policy if exists pedidos_delete_own on public.pedidos;
create policy pedidos_delete_own on public.pedidos for delete to authenticated
  using ((select private.is_dono(barraca_id)));

-- HISTORICO_VENDAS: APENAS DONO lê o faturamento/lucro! Atendente só pode INSERIR ao fechar conta!
drop policy if exists hist_select_own on public.historico_vendas;
create policy hist_select_own on public.historico_vendas for select to authenticated
  using ((select private.is_dono(barraca_id)));

drop policy if exists hist_insert_own on public.historico_vendas;
create policy hist_insert_own on public.historico_vendas for insert to authenticated
  with check ((select private.is_staff(barraca_id)));

-- ESTOQUE_LOG: APENAS DONO lê histórico de estoque; DONO e ATENDENTE registram venda/estorno
drop policy if exists estlog_select_own on public.estoque_log;
create policy estlog_select_own on public.estoque_log for select to authenticated
  using ((select private.is_dono(barraca_id)));

drop policy if exists estlog_insert_own on public.estoque_log;
create policy estlog_insert_own on public.estoque_log for insert to authenticated
  with check ((select private.is_staff(barraca_id)));

-- BARRACA_MEMBROS: membro vê a própria linha; DONO vê e gerencia toda a equipe
drop policy if exists membros_select on public.barraca_membros;
create policy membros_select on public.barraca_membros for select to authenticated
  using (user_id = (select auth.uid()) or (select private.is_dono(barraca_id)));

drop policy if exists membros_insert_dono on public.barraca_membros;
create policy membros_insert_dono on public.barraca_membros for insert to authenticated
  with check ((select private.is_dono(barraca_id)));

drop policy if exists membros_update_dono on public.barraca_membros;
create policy membros_update_dono on public.barraca_membros for update to authenticated
  using ((select private.is_dono(barraca_id)))
  with check ((select private.is_dono(barraca_id)));

drop policy if exists membros_delete_dono on public.barraca_membros;
create policy membros_delete_dono on public.barraca_membros for delete to authenticated
  using ((select private.is_dono(barraca_id)));

-- BARRACA_CONVITES: somente DONO gerencia convites
drop policy if exists convites_select_dono on public.barraca_convites;
create policy convites_select_dono on public.barraca_convites for select to authenticated
  using ((select private.is_dono(barraca_id)));

drop policy if exists convites_insert_dono on public.barraca_convites;
create policy convites_insert_dono on public.barraca_convites for insert to authenticated
  with check ((select private.is_dono(barraca_id)));

drop policy if exists convites_update_dono on public.barraca_convites;
create policy convites_update_dono on public.barraca_convites for update to authenticated
  using ((select private.is_dono(barraca_id)))
  with check ((select private.is_dono(barraca_id)));

drop policy if exists convites_delete_dono on public.barraca_convites;
create policy convites_delete_dono on public.barraca_convites for delete to authenticated
  using ((select private.is_dono(barraca_id)));

-- 8. Atualizar setup_owner_barraca para registrar o criador como 'dono' em barraca_membros
create or replace function public.setup_owner_barraca(p_nome text, p_gs integer default 20)
returns public.barracas
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v_email text;
  v_existing public.barracas;
  v_created public.barracas;
  v_slug text;
  v_clean_name text;
begin
  if v_uid is null then
    raise exception 'Usuário não autenticado.';
  end if;

  select email into v_email from auth.users where id = v_uid;

  select b.* into v_existing
  from public.barracas b
  left join public.barraca_membros m on m.barraca_id = b.id and m.user_id = v_uid and m.ativo = true
  where b.owner_id = v_uid or m.id is not null
  limit 1;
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

  insert into public.barraca_membros (barraca_id, user_id, email, nome, role)
  values (v_created.id, v_uid, coalesce(v_email, ''), coalesce(split_part(v_email, '@', 1), 'Dono'), 'dono')
  on conflict (barraca_id, user_id) do nothing;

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

-- 9. RPCs de Convite da Equipe (E-mail autorizado + Link WhatsApp)

-- 9.1 Prévia pública do convite (ao abrir ?convite=TOKEN)
create or replace function public.get_invite_preview(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_inv public.barraca_convites;
  v_bar public.barracas;
begin
  select * into v_inv
  from public.barraca_convites
  where token = trim(coalesce(p_token, '')) and usado = false
  limit 1;

  if not found then
    return jsonb_build_object('ok', false, 'error', 'Convite inválido ou já utilizado.');
  end if;

  select * into v_bar from public.barracas where id = v_inv.barraca_id;

  return jsonb_build_object(
    'ok', true,
    'barraca_nome', coalesce(v_bar.nome, 'Barraca'),
    'role', v_inv.role,
    'email', v_inv.email,
    'nome', v_inv.nome
  );
end;
$$;

-- 9.2 Aceitar convite por token OU automaticamente por e-mail autorizado após login/cadastro
create or replace function public.claim_my_membership(p_token text default null, p_nome text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v_email text;
  v_inv public.barraca_convites;
  v_mem public.barraca_membros;
  v_nome_final text;
begin
  if v_uid is null then
    return jsonb_build_object('ok', false, 'error', 'Usuário não autenticado.');
  end if;

  select email into v_email from auth.users where id = v_uid;

  -- 1. Tenta aceitar convite pelo token (link WhatsApp)
  if p_token is not null and length(trim(p_token)) > 0 then
    select * into v_inv
    from public.barraca_convites
    where token = trim(p_token) and usado = false
    for update;

    if found then
      if length(trim(coalesce(v_inv.email, ''))) > 0 and lower(trim(v_inv.email)) <> lower(coalesce(v_email, '')) then
        return jsonb_build_object('ok', false, 'error', 'Este convite foi enviado para o e-mail ' || v_inv.email || '. Entre com esse e-mail.');
      end if;

      v_nome_final := coalesce(nullif(trim(p_nome), ''), nullif(trim(v_inv.nome), ''), split_part(coalesce(v_email, ''), '@', 1), 'Equipe');

      insert into public.barraca_membros (barraca_id, user_id, email, nome, role, ativo)
      values (v_inv.barraca_id, v_uid, coalesce(v_email, ''), v_nome_final, v_inv.role, true)
      on conflict (barraca_id, user_id) do update
        set role = excluded.role, ativo = true, nome = excluded.nome;

      update public.barraca_convites set usado = true where id = v_inv.id;
    end if;
  end if;

  -- 2. Aceita automaticamente qualquer convite pendente para o e-mail deste usuário
  for v_inv in
    select * from public.barraca_convites
    where usado = false
      and length(trim(email)) > 0
      and lower(trim(email)) = lower(coalesce(v_email, ''))
    for update
  loop
    v_nome_final := coalesce(nullif(trim(p_nome), ''), nullif(trim(v_inv.nome), ''), split_part(coalesce(v_email, ''), '@', 1), 'Equipe');
    insert into public.barraca_membros (barraca_id, user_id, email, nome, role, ativo)
    values (v_inv.barraca_id, v_uid, coalesce(v_email, ''), v_nome_final, v_inv.role, true)
    on conflict (barraca_id, user_id) do update
      set role = excluded.role, ativo = true;
    update public.barraca_convites set usado = true where id = v_inv.id;
  end loop;

  -- 3. Retorna o vínculo ativo do usuário (priorizando dono se houver mais de um)
  select * into v_mem
  from public.barraca_membros
  where user_id = v_uid and ativo = true
  order by case role when 'dono' then 1 when 'atendente' then 2 else 3 end, created_at asc
  limit 1;

  if found then
    return jsonb_build_object(
      'ok', true,
      'has_barraca', true,
      'barraca_id', v_mem.barraca_id,
      'role', v_mem.role,
      'nome', v_mem.nome,
      'email', v_mem.email
    );
  end if;

  -- Fallback: dono antigo ainda sem linha em barraca_membros
  if exists (select 1 from public.barracas where owner_id = v_uid) then
    insert into public.barraca_membros (barraca_id, user_id, email, nome, role)
    select id, v_uid, coalesce(v_email, ''), coalesce(split_part(v_email, '@', 1), 'Dono'), 'dono'
    from public.barracas where owner_id = v_uid limit 1
    on conflict (barraca_id, user_id) do nothing
    returning * into v_mem;

    return jsonb_build_object(
      'ok', true,
      'has_barraca', true,
      'barraca_id', v_mem.barraca_id,
      'role', 'dono',
      'nome', coalesce(v_mem.nome, 'Dono'),
      'email', coalesce(v_email, '')
    );
  end if;

  return jsonb_build_object('ok', true, 'has_barraca', false);
end;
$$;

revoke all on function public.get_invite_preview(text) from public;
revoke all on function public.claim_my_membership(text, text) from public, anon;

grant execute on function public.get_invite_preview(text) to anon, authenticated;
grant execute on function public.claim_my_membership(text, text) to authenticated;
