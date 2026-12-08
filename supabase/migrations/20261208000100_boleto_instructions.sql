-- Protesto padrão passa a ser em dias corridos (próximos boletos). Instruções específicas do boleto são lidas do PDF.
update collection_rules set protest_day_count = 'corridos' where customer_id is null;

-- Aplica as regras lidas nas instruções do boleto ao título (a cobrança lê a regra do título).
-- Só para boleto em aberto. Auditado com o texto das instruções.
create or replace function public.apply_boleto_instructions(p_boleto uuid, p_rule jsonb, p_instructions text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare b boletos; r receivables; v_snap jsonb; v_after int; v_count text; v_planned date;
begin
  if not has_perm('cobranca', 'edit') then raise exception 'Permissão negada: alterar instruções de cobrança' using errcode = '42501'; end if;
  select * into b from boletos where id = p_boleto for update;
  if not found then raise exception 'Boleto não encontrado' using errcode = 'P0002'; end if;
  if b.status <> 'registrado' then raise exception 'Só é possível aplicar instruções a boleto em aberto (%)', b.status using errcode = 'P0001'; end if;
  select * into r from receivables where id = b.receivable_id for update;

  v_snap := coalesce(r.collection_rule_snapshot, '{}'::jsonb) || jsonb_strip_nulls(jsonb_build_object(
    'fine_percent', p_rule->'fine_percent', 'interest_percent', p_rule->'interest_percent',
    'interest_period', p_rule->'interest_period', 'protest_after_days', p_rule->'protest_after_days',
    'protest_day_count', p_rule->'protest_day_count'));

  v_after := coalesce((v_snap->>'protest_after_days')::int, 0);
  v_count := coalesce(v_snap->>'protest_day_count', 'corridos');
  v_planned := case when v_after <= 0 then null
                    when v_count = 'uteis' then add_business_days(b.due_date, v_after)
                    else b.due_date + v_after end;

  perform set_config('app.audit_reason', 'Instruções do boleto aplicadas: ' || left(coalesce(p_instructions, ''), 400), true);
  update receivables set collection_rule_snapshot = v_snap,
         notes = coalesce(notes || E'\n', '') || 'Instruções do boleto aplicadas: ' || left(coalesce(p_instructions, ''), 200)
   where id = r.id;
  update boletos set planned_protest_date = v_planned where id = b.id;

  return jsonb_build_object('boleto', b.document_number, 'rule', v_snap, 'planned_protest_date', v_planned);
end $$;
revoke execute on function public.apply_boleto_instructions(uuid, jsonb, text) from anon, public;
grant execute on function public.apply_boleto_instructions(uuid, jsonb, text) to authenticated;
