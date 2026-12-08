-- Grants da tabela de grupos de tamanhos: o acesso real é dado pelo RLS (has_perm 'clientes').
-- Mantém o mesmo padrão de customer_product_prices; remove privilégios desnecessários (TRUNCATE/REFERENCES/TRIGGER) de anon e authenticated.
revoke all on public.customer_size_group_prices from anon, authenticated;
grant select, insert, update on public.customer_size_group_prices to authenticated;
