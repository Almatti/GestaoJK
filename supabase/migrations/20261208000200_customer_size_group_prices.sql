-- Preço do cliente por barril com vários tamanhos (ex.: JK PILSEN 30 L e 50 L = mesmo valor).
-- Hierarquia do pedido: 1) linha do cliente para o tamanho exato · 2) grupo de tamanhos do cliente
-- · 3) preço do cliente por litro · 4) tabela comercial · 5) preço padrão do produto.
-- Não usa customer_product_prices para não conflitar com a restrição de sobreposição por litro/tamanho.

create table public.customer_size_group_prices (
  id uuid primary key default gen_random_uuid(),
  customer_id uuid not null references public.customers(id),
  product_id uuid not null references public.products(id),
  keg_size_ids uuid[] not null check (cardinality(keg_size_ids) > 0),
  unit_price numeric(14,2) not null check (unit_price >= 0),  -- preço do barril inteiro, para qualquer tamanho do grupo
  valid_from date not null default public.today_sp(),
  valid_to date,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  check (valid_to is null or valid_to >= valid_from)
);
-- Um cliente só pode ter um preço de grupo vigente por produto em cada período.
alter table public.customer_size_group_prices add constraint ex_size_group_price_overlap exclude using gist
  (customer_id with =, product_id with =, daterange(valid_from, coalesce(valid_to, 'infinity'::date), '[]') with &&);

-- Os tamanhos informados precisam existir e não podem se repetir.
create or replace function public.size_group_prices_check() returns trigger language plpgsql set search_path = public as $$
begin
  if (select count(*) from keg_sizes k where k.id = any(new.keg_size_ids))
     <> (select count(distinct x) from unnest(new.keg_size_ids) x) then
    raise exception 'Tamanhos do grupo inválidos ou repetidos' using errcode = '22023';
  end if;
  return new;
end $$;
create trigger trg_size_group_prices_check before insert or update on public.customer_size_group_prices
  for each row execute function public.size_group_prices_check();

select public.attach_audit('public.customer_size_group_prices');

-- RLS no mesmo padrão das demais tabelas de clientes (recurso 'clientes'; sem exclusão física).
insert into public.resource_tables (table_name, resource, allow_delete) values ('customer_size_group_prices', 'clientes', false);
alter table public.customer_size_group_prices enable row level security;
create policy p_select on public.customer_size_group_prices for select to authenticated using (public.has_perm('clientes', 'view'));
create policy p_insert on public.customer_size_group_prices for insert to authenticated with check (public.has_perm('clientes', 'create'));
create policy p_update on public.customer_size_group_prices for update to authenticated
  using (public.has_perm('clientes', 'edit')) with check (public.has_perm('clientes', 'edit'));

-- Resolução de preço: insere o grupo de tamanhos entre o preço do tamanho exato e o preço por litro.
create or replace function public.resolve_price(p_customer uuid, p_product uuid, p_keg_size uuid, p_date date default public.today_sp())
returns table (source text, unit_price numeric, price_per_liter numeric, liters numeric)
language plpgsql stable security invoker set search_path = public as $$
declare v_liters numeric := 1; v numeric; v_kind text;
begin
  if p_keg_size is not null then select k.liters into v_liters from keg_sizes k where k.id = p_keg_size; end if;
  v_liters := coalesce(v_liters, 1);
  -- 1. cliente + tamanho exato
  select cpp.unit_price into v from customer_product_prices cpp
   where cpp.customer_id = p_customer and cpp.product_id = p_product and cpp.keg_size_id = p_keg_size
     and p_date between cpp.valid_from and coalesce(cpp.valid_to, 'infinity') limit 1;
  if v is not null then return query select 'cliente_barril', v, round(v / v_liters, 4), v_liters; return; end if;
  -- 2. cliente + grupo de tamanhos que contém o tamanho
  select g.unit_price into v from customer_size_group_prices g
   where g.customer_id = p_customer and g.product_id = p_product and p_keg_size = any(g.keg_size_ids)
     and p_date between g.valid_from and coalesce(g.valid_to, 'infinity') limit 1;
  if v is not null then return query select 'cliente_grupo', v, round(v / v_liters, 4), v_liters; return; end if;
  -- 3. cliente por litro
  select cpp.price_per_liter into v from customer_product_prices cpp
   where cpp.customer_id = p_customer and cpp.product_id = p_product and cpp.keg_size_id is null
     and p_date between cpp.valid_from and coalesce(cpp.valid_to, 'infinity') limit 1;
  if v is not null then return query select 'cliente_litro', round(v * v_liters, 2), v, v_liters; return; end if;
  -- 4. tabela comercial vigente do cliente, ou tabela do segmento
  select pti.price_per_unit into v from commercial_conditions cc
    join price_table_items pti on pti.price_table_id = cc.price_table_id and pti.product_id = p_product
   where cc.customer_id = p_customer and p_date between cc.valid_from and coalesce(cc.valid_to, 'infinity')
     and p_date between pti.valid_from and coalesce(pti.valid_to, 'infinity')
   order by pti.valid_from desc limit 1;
  if v is null then
    select c.segment into v_kind from customers c where c.id = p_customer;
    select pti.price_per_unit into v from price_tables pt join price_table_items pti on pti.price_table_id = pt.id
     where pt.active and pt.applies_to = v_kind and pti.product_id = p_product
       and p_date between pti.valid_from and coalesce(pti.valid_to, 'infinity')
     order by pti.valid_from desc limit 1;
  end if;
  if v is not null then return query select 'tabela', round(v * v_liters, 2), v, v_liters; return; end if;
  -- 5. preço padrão do barril / produto
  select pv.price into v from product_variants pv where pv.product_id = p_product and pv.keg_size_id = p_keg_size and pv.active;
  if v is not null then return query select 'produto_barril', v, round(v / v_liters, 4), v_liters; return; end if;
  select p.price_per_unit into v from products p where p.id = p_product;
  return query select 'produto_litro', round(coalesce(v, 0) * v_liters, 2), coalesce(v, 0), v_liters;
end $$;
