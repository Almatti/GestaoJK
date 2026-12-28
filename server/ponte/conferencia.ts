// Conferência diária: lê os títulos alterados no peer (GET /titulos) e aplica o que é dele; o que é nosso só é comparado.
import type { SupabaseClient } from '@supabase/supabase-js';
import { assinar } from '../../src/domain/ponte/assinatura';
import { SIGLA_LOCAL, type SiglaPeer } from '../../src/domain/ponte/configuracao';
import { agoraSegundos } from './servidor';

const JANELA_PADRAO_DIAS = 7;
const MAX_PAGINAS = 200;

export type ResumoConferencia = { titulos: number; erro: string | null };

export async function conferirPeer(
  db: SupabaseClient, sigla: SiglaPeer, url: string, segredo: string,
): Promise<ResumoConferencia> {
  const { data: conexao } = await db.from('jkponte_conexao').select('cursor_conferencia').eq('sigla', sigla).single();
  const desde = (conexao?.cursor_conferencia as string | null)
    ?? new Date(Date.now() - JANELA_PADRAO_DIAS * 86_400_000).toISOString();
  const inicio = new Date().toISOString();

  let cursor: string | null = null;
  let total = 0;
  for (let pagina = 0; pagina < MAX_PAGINAS; pagina++) {
    const params = new URLSearchParams({ desde });
    if (cursor) params.set('cursor', cursor);
    const caminho = `/api/ponte/v1/titulos?${params.toString()}`;
    const timestamp = String(agoraSegundos());

    let resp: Response;
    try {
      resp = await fetch(`${url}${caminho}`, {
        headers: {
          'x-ponte-origem': SIGLA_LOCAL,
          'x-ponte-timestamp': timestamp,
          'x-ponte-assinatura': assinar(segredo, timestamp, caminho),
        },
        signal: AbortSignal.timeout(20_000),
      });
    } catch {
      return { titulos: total, erro: 'falha de conexão' };
    }
    if (!resp.ok) return { titulos: total, erro: `HTTP ${resp.status}` };

    const corpo = await resp.json().catch(() => null) as { titulos?: Record<string, unknown>[]; proximo_cursor?: string | null } | null;
    if (!corpo || !Array.isArray(corpo.titulos)) return { titulos: total, erro: 'resposta inválida' };

    for (const titulo of corpo.titulos) {
      total++;
      const ref = String(titulo.ref ?? '');
      if (ref.startsWith(`${SIGLA_LOCAL}:`)) {
        await db.rpc('jkponte_conferir_local', { p_origem: sigla, p_dados: titulo });
      } else {
        await db.rpc('jkponte_aplicar_evento', {
          p_origem: sigla,
          p_evento: {
            id: `conf:${sigla}:${ref}:${String(titulo.versao)}`,
            tipo: 'titulo.upsert',
            origem: sigla,
            ocorrido_em: new Date().toISOString(),
            dados: titulo,
          },
        });
      }
    }
    cursor = corpo.proximo_cursor ?? null;
    if (!cursor) break;
  }

  await db.from('jkponte_conexao').update({ ultima_conferencia_em: new Date().toISOString(), cursor_conferencia: inicio })
    .eq('sigla', sigla);
  return { titulos: total, erro: null };
}
