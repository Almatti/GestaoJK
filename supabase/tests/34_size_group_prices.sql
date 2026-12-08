-- Preço do cliente por grupo de tamanhos (mesmo valor de barril para 30 e 50 L; 20 L com linha própria).
\set QUIET on
set role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);

insert into products (name, sku, cost_per_unit, price_per_unit) values ('JK PILSEN (teste grupo)', 'JKP-T34', 0, 200);
insert into keg_sizes (liters, label) values (30, '30 L'), (50, '50 L'), (20, '20 L') on conflict (liters) do nothing;
insert into customers (person_type, name, document, status) values ('PJ', 'Cliente Teste Grupo', '12345678000195', 'ativo');

create temp table ctx34 as select
  (select id from products where sku = 'JKP-T34') as product,
  (select id from customers where document = '12345678000195') as cust,
  (select id from keg_sizes where liters = 30) as k30,
  (select id from keg_sizes where liters = 50) as k50,
  (select id from keg_sizes where liters = 20) as k20;

-- 1) grupo 30 L + 50 L com o mesmo valor de barril
insert into customer_size_group_prices (customer_id, product_id, keg_size_ids, unit_price)
  select cust, product, array[k30, k50], 300 from ctx34;
select t_assert((select source from resolve_price((select cust from ctx34), (select product from ctx34), (select k30 from ctx34))) = 'cliente_grupo', '30 L usa o grupo do cliente');
select t_assert((select unit_price from resolve_price((select cust from ctx34), (select product from ctx34), (select k30 from ctx34))) = 300, '30 L cobra o valor do grupo (R$ 300,00)');
select t_assert((select unit_price from resolve_price((select cust from ctx34), (select product from ctx34), (select k50 from ctx34))) = 300, '50 L cobra o mesmo valor do grupo (R$ 300,00)');
select t_assert((select price_per_liter from resolve_price((select cust from ctx34), (select product from ctx34), (select k50 from ctx34))) = 6, 'preço por litro do grupo é derivado do barril (300 / 50 L)');

-- 2) 20 L fora do grupo continua com preço padrão (ou própria linha, quando existir)
select t_assert((select source from resolve_price((select cust from ctx34), (select product from ctx34), (select k20 from ctx34))) <> 'cliente_grupo', '20 L fora do grupo não usa o preço do grupo');

-- 3) linha específica do tamanho tem prioridade sobre o grupo
insert into customer_product_prices (customer_id, product_id, keg_size_id, unit_price)
  select cust, product, k30, 280 from ctx34;
select t_assert((select source from resolve_price((select cust from ctx34), (select product from ctx34), (select k30 from ctx34))) = 'cliente_barril', 'preço do tamanho exato vence o grupo');
select t_assert((select unit_price from resolve_price((select cust from ctx34), (select product from ctx34), (select k30 from ctx34))) = 280, '30 L cobra a linha própria (R$ 280,00)');
select t_assert((select unit_price from resolve_price((select cust from ctx34), (select product from ctx34), (select k50 from ctx34))) = 300, '50 L continua no grupo');

-- 4) grupo vale sobre o preço por litro do cliente
insert into customer_product_prices (customer_id, product_id, price_per_liter)
  select cust, product, 9 from ctx34;
select t_assert((select source from resolve_price((select cust from ctx34), (select product from ctx34), (select k50 from ctx34))) = 'cliente_grupo', 'grupo vence o preço por litro do cliente');

-- 5) validações: sobreposição, tamanho inexistente, tamanho repetido e lista vazia
select t_expect_error($$insert into customer_size_group_prices (customer_id, product_id, keg_size_ids, unit_price)
  select cust, product, array[k50], 310 from ctx34$$, 'não pode haver dois grupos vigentes sobrepostos para o mesmo produto');
select t_expect_error($$insert into customer_size_group_prices (customer_id, product_id, keg_size_ids, unit_price)
  select cust, product, array[gen_random_uuid()], 310 from ctx34$$, 'tamanho inexistente é recusado');
select t_expect_error($$insert into customer_size_group_prices (customer_id, product_id, keg_size_ids, unit_price)
  select cust, product, array[k20, k20], 310 from ctx34$$, 'tamanho repetido é recusado');
select t_expect_error($$insert into customer_size_group_prices (customer_id, product_id, keg_size_ids, unit_price)
  select cust, product, '{}'::uuid[], 310 from ctx34$$, 'grupo sem tamanho é recusado');

-- 6) fim de vigência devolve o cliente ao preço por litro
reset role;
update customer_size_group_prices set valid_to = valid_from where customer_id = (select cust from ctx34);
set role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);
select t_assert((select source from resolve_price((select cust from ctx34), (select product from ctx34), (select k50 from ctx34), current_date + 1)) = 'cliente_litro', 'encerrado o grupo, volta ao preço por litro');

-- 7) exclusão de preço cadastrado por engano (permitida a quem tem 'clientes/edit'; registrada na auditoria)
delete from customer_size_group_prices where customer_id = (select cust from ctx34);
delete from customer_product_prices where customer_id = (select cust from ctx34);
select t_assert(not exists (select 1 from customer_size_group_prices where customer_id = (select cust from ctx34)) and not exists (select 1 from customer_product_prices where customer_id = (select cust from ctx34)), 'preços personalizados do cliente podem ser excluídos');
