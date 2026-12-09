-- Grupo de tamanhos passa a guardar o PREÇO POR LITRO (o valor do barril = litro × tamanho).
-- Ex.: R$ 10,00/L → 30 L = R$ 300,00 e 50 L = R$ 500,00. Os valores já gravados eram por litro (o que o usuário digitou).
alter table public.customer_size_group_prices drop constraint customer_size_group_prices_unit_price_check;
alter table public.customer_size_group_prices rename column unit_price to price_per_liter;
alter table public.customer_size_group_prices alter column price_per_liter type numeric(14,4);
alter table public.customer_size_group_prices add constraint customer_size_group_prices_price_per_liter_check check (price_per_liter >= 0);

-- Resolução: o grupo vale entre o preço do tamanho exato e o preço por litro do cliente.
create or replace function public.resolve_price(p_customer uuid, p_product uuid, p_keg_size uuid, p_date date default public.today_sp())
returns table (source text, unit_price numeric, price_per_liter numeric, liters numeric)
language plpgsql stable security invoker set search_path = public as $$
declare v_liters numeric := 1; v numeric; v_kind text;
begin
  if p_keg_size is not null then select k.liters into v_liters from keg_sizes k where k.id = p_keg_size; end if;
  v_liters := coalesce(v_liters, 1);
  -- 1. cliente + tamanho exato (preço do barril)
  select cpp.unit_price into v from customer_product_prices cpp
   where cpp.customer_id = p_customer and cpp.product_id = p_product and cpp.keg_size_id = p_keg_size
     and p_date between cpp.valid_from and coalesce(cpp.valid_to, 'infinity') limit 1;
  if v is not null then return query select 'cliente_barril', v, round(v / v_liters, 4), v_liters; return; end if;
  -- 2. cliente + grupo de tamanhos que contém o tamanho (preço por litro)
  select g.price_per_liter into v from customer_size_group_prices g
   where g.customer_id = p_customer and g.product_id = p_product and p_keg_size = any(g.keg_size_ids)
     and p_date between g.valid_from and coalesce(g.valid_to, 'infinity') limit 1;
  if v is not null then return query select 'cliente_grupo', round(v * v_liters, 2), v, v_liters; return; end if;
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
