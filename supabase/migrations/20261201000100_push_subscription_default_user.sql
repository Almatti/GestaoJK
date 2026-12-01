-- O aparelho se cadastra sem informar o usuário: o banco preenche com o usuário logado.
-- Sem isso, a gravação era recusada pela regra de segurança (RLS) e o celular nunca recebia push.
alter table public.push_subscriptions alter column user_id set default auth.uid();
