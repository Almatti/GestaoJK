-- Permite excluir preços personalizados do cliente (por tamanho, por litro e por grupo de tamanhos).
-- Pedidos não referenciam essas linhas (guardam snapshot do preço), então o histórico não é afetado.
-- A exclusão é registrada na auditoria (trigger attach_audit) e exige a permissão 'clientes/edit'.
update public.resource_tables set allow_delete = true where table_name in ('customer_product_prices', 'customer_size_group_prices');
create policy p_delete on public.customer_product_prices for delete to authenticated using (public.has_perm('clientes', 'edit'));
create policy p_delete on public.customer_size_group_prices for delete to authenticated using (public.has_perm('clientes', 'edit'));
grant delete on public.customer_size_group_prices to authenticated;
