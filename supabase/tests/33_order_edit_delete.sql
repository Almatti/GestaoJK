-- Edição de pedido confirmado (com justificativa e auditoria) e exclusão só de pedido cancelado sem histórico.
\set QUIET on
set role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);

insert into products (name, sku, cost_per_unit, price_per_unit) values ('JK GOLD (teste edição)', 'JKG-T33', 0, 300);
insert into keg_sizes (liters, label) values (30, '30 L') on conflict (liters) do nothing;
insert into customers (person_type, name, document, status) values ('PJ', 'Cliente Teste Edição', '27011334000117', 'ativo');

create temp table ctx33 as select
  (select id from products where sku = 'JKG-T33') as product,
  (select id from keg_sizes where liters = 30) as keg,
  (select id from customers where document = '27011334000117') as cust;

-- Pedido em orçamento (importado, como no fluxo real)
create temp table ped as select import_order_pdf(jsonb_build_object(
  'customer_id', (select cust from ctx33), 'external_ref', 'PED-TESTE-EDIT-1', 'order_date', '2099-11-28',
  'delivery_address', 'Rua antiga, 1', 'notes', 'original',
  'items', jsonb_build_array(jsonb_build_object('product_id', (select product from ctx33), 'keg_size_id', (select keg from ctx33),
            'quantity', 2, 'liters_per_unit', 30, 'unit_price', 300)))) r;
select t_assert((select (r->>'total')::numeric from ped) = 600, 'pedido de teste criado com total 600');

-- Simula confirmação (status direto como superusuário; a confirmação completa é coberta nos testes 10 e 31)
reset role;
update orders set status = 'confirmado' where id = (select (r->>'order_id')::uuid from ped);
set role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);

-- 1) item de pedido confirmado não muda por fora da função autorizada
select t_expect_error($$update order_items set unit_price = 1 where order_id = (select (r->>'order_id')::uuid from ped)$$,
  'alterar preço direto em pedido confirmado continua bloqueado');

-- 2) justificativa obrigatória
select t_expect_error($$select save_confirmed_order((select (r->>'order_id')::uuid from ped), '{"notes":"x"}'::jsonb,
  (select jsonb_agg(jsonb_build_object('id', id, 'product_id', product_id, 'quantity', quantity, 'unit_price', 250, 'liters_per_unit', 30)) from order_items where order_id = (select (r->>'order_id')::uuid from ped)), 'curta')$$,
  'edição de pedido confirmado exige justificativa');

-- 3) edição autorizada: muda preço e observações, total recalcula e a trava volta a valer
create temp table edit1 as select save_confirmed_order((select (r->>'order_id')::uuid from ped),
  '{"delivery_address":"Rua nova, 2","notes":"editado"}'::jsonb,
  (select jsonb_agg(jsonb_build_object('id', id, 'product_id', product_id, 'keg_size_id', keg_size_id, 'quantity', quantity, 'unit_price', 250, 'liters_per_unit', 30, 'price_source', price_source, 'unit_cost', unit_cost, 'discount', discount)) from order_items where order_id = (select (r->>'order_id')::uuid from ped)),
  'Cliente pediu ajuste de preço combinado') r;
select t_assert((select (r->>'items')::int from edit1) = 1, 'edição autorizada regrava os itens');
select t_assert((select total from orders where id = (select (r->>'order_id')::uuid from ped)) = 500, 'total do pedido recalcula após edição autorizada (2 x 250)');
select t_assert((select delivery_address from orders where id = (select (r->>'order_id')::uuid from ped)) = 'Rua nova, 2', 'endereço de entrega editado em pedido confirmado');
select t_assert(not (select (r->>'has_receivable')::boolean from edit1), 'pedido sem título: aviso de título não é disparado');
select t_expect_error($$update order_items set unit_price = 1 where order_id = (select (r->>'order_id')::uuid from ped)$$,
  'após a edição autorizada, a trava volta a bloquear alteração direta');

-- 4) exclusão de pedido confirmado é recusada (precisa cancelar antes)
select t_expect_error($$select delete_cancelled_order((select (r->>'order_id')::uuid from ped), 'Tentativa de excluir sem cancelar')$$,
  'pedido confirmado não pode ser excluído sem cancelamento');

-- 5) cancelado sem histórico financeiro pode ser excluído (com motivo)
reset role;
update orders set status = 'cancelado' where id = (select (r->>'order_id')::uuid from ped);
set role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);
select t_expect_error($$select delete_cancelled_order((select (r->>'order_id')::uuid from ped), 'curto')$$,
  'exclusão exige motivo');
select delete_cancelled_order((select (r->>'order_id')::uuid from ped), 'Pedido de teste cancelado para exclusão');
select t_assert(not exists (select 1 from orders where external_ref = 'PED-TESTE-EDIT-1'), 'pedido cancelado sem histórico foi excluído');
