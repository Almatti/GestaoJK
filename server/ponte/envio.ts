// Envio da caixa de saída para um peer: lote assinado, respostas aplicadas e novas tentativas agendadas no banco.
import type { SupabaseClient } from '@supabase/supabase-js';
import { assinar } from '../../src/domain/ponte/assinatura';
import { LIMITE_LOTE } from '../../src/domain/ponte/eventos';
import { SIGLA_LOCAL, SIGLAS_PEER, type SiglaPeer } from '../../src/domain/ponte/configuracao';
import { agoraSegundos, peerConfigurado, segredoDoPeer, urlDoPeer } from './servidor';

export type ResumoEnvio = { enviados: number; falha: string | null };

export async function enviarPendentes(
  db: SupabaseClient, sigla: SiglaPeer, url: string, segredo: string,
): Promise<ResumoEnvio> {
  const { data: linhas, error } = await db.from('jkponte_saida')
    .select('id, corpo')
    .eq('destino', sigla).eq('status', 'pendente')
    .lte('proxima_tentativa', new Date().toISOString())
    .order('criado_em').limit(LIMITE_LOTE);
  if (error) throw new Error('Leitura da fila falhou');
  if (!linhas || linhas.length === 0) return { enviados: 0, falha: null };

  const ids = linhas.map((l) => l.id as string);
  const corpo = JSON.stringify({ eventos: linhas.map((l) => l.corpo) });
  const timestamp = String(agoraSegundos());
  const assinatura = assinar(segredo, timestamp, corpo);

  const registrar = (resultados: unknown[], falha: string | null) => db.rpc('jkponte_registrar_envio', {
    p_destino: sigla, p_resultados: resultados, p_ids: ids, p_falha: falha,
  });

  let resp: Response;
  try {
    resp = await fetch(`${url}/api/ponte/v1/eventos`, {
      method: 'POST',
      headers: {
        'content-type': 'application/json',
        'x-ponte-origem': SIGLA_LOCAL,
        'x-ponte-timestamp': timestamp,
        'x-ponte-assinatura': assinatura,
      },
      body: corpo,
      signal: AbortSignal.timeout(20_000),
    });
  } catch {
    await registrar([], 'falha de conexão');
    return { enviados: 0, falha: 'falha de conexão' };
  }

  if (!resp.ok) {
    const falha = `HTTP ${resp.status}`;
    await registrar([], falha);
    return { enviados: 0, falha };
  }

  const dados: unknown = await resp.json().catch(() => null);
  const resultados = dados && typeof dados === 'object' && Array.isArray((dados as { resultados?: unknown }).resultados)
    ? (dados as { resultados: unknown[] }).resultados
    : null;
  if (!resultados) {
    await registrar([], 'resposta inválida');
    return { enviados: 0, falha: 'resposta inválida' };
  }
  const { data } = await registrar(resultados, null);
  return { enviados: Number((data as { enviados?: number } | null)?.enviados ?? 0), falha: null };
}

/** Envia a fila de todos os peers ativos (usado pelo cron e pelo aviso do banco). Repete enquanto houver lote cheio. */
export async function enviarParaTodos(db: SupabaseClient): Promise<Record<string, unknown>> {
  const resumo: Record<string, unknown> = {};
  for (const sigla of SIGLAS_PEER) {
    await db.from('jkponte_conexao').update({ configurado: peerConfigurado(sigla) }).eq('sigla', sigla);
    const { data: conexao } = await db.from('jkponte_conexao').select('ativo').eq('sigla', sigla).single();
    if (!conexao?.ativo) { resumo[sigla] = 'inativo'; continue; }
    const segredo = segredoDoPeer(sigla);
    const url = urlDoPeer(sigla);
    if (!segredo || !url) { resumo[sigla] = 'não configurado'; continue; }
    let total = 0;
    let falha: string | null = null;
    // Até 20 lotes (2.000 eventos) por chamada; o resto segue no próximo aviso ou na rotina de 2 minutos.
    for (let i = 0; i < 20; i++) {
      const r = await enviarPendentes(db, sigla, url, segredo);
      total += r.enviados;
      falha = r.falha;
      if (r.falha || r.enviados < LIMITE_LOTE) break;
    }
    resumo[sigla] = { enviados: total, falha };
  }
  return resumo;
}
