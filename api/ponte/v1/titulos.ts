// GET /api/ponte/v1/titulos?desde=<ISO8601>&cursor=<opaco> — lista títulos deste sistema alterados desde a data (conferência).
import { verificarAssinatura } from '../../../src/domain/ponte/assinatura';
import { isSiglaPeer } from '../../../src/domain/ponte/configuracao';
import { codificarCursor, decodificarCursor } from '../../../src/domain/ponte/eventos';
import { agoraSegundos, clienteServico, resposta, segredoDoPeer } from '../../../server/ponte/servidor';

const LIMITE_PAGINA = 100;

export async function GET(request: Request): Promise<Response> {
  const url = new URL(request.url);
  // Assinatura cobre o caminho com a query exatamente como foi enviada (contrato, seção 2).
  const caminhoComQuery = url.pathname + url.search;
  const origem = request.headers.get('x-ponte-origem');
  if (!isSiglaPeer(origem)) return resposta(401, { erro: 'Assinatura inválida' });

  const verificacao = verificarAssinatura({
    segredo: segredoDoPeer(origem),
    timestamp: request.headers.get('x-ponte-timestamp'),
    assinatura: request.headers.get('x-ponte-assinatura'),
    corpo: caminhoComQuery,
    agoraSegundos: agoraSegundos(),
  });
  if (!verificacao.ok) return resposta(401, { erro: 'Assinatura inválida' });

  const desde = url.searchParams.get('desde');
  if (!desde || Number.isNaN(Date.parse(desde))) return resposta(400, { erro: 'Parâmetro desde inválido (ISO 8601)' });
  const cursor = decodificarCursor(url.searchParams.get('cursor'));
  if (cursor === 'invalido') return resposta(400, { erro: 'Cursor inválido' });

  const { data, error } = await clienteServico().rpc('jkponte_titulos_para', {
    p_desde: new Date(desde).toISOString(),
    p_apos: cursor?.ts ?? null,
    p_apos_ref: cursor?.ref ?? null,
    p_limite: LIMITE_PAGINA,
  });
  if (error || !data) return resposta(503, { erro: 'Indisponível, tente novamente' });

  const pagina = data as { titulos: unknown[]; proximo: { ts: string; ref: string } | null };
  return resposta(200, {
    titulos: pagina.titulos,
    proximo_cursor: pagina.proximo ? codificarCursor(pagina.proximo) : null,
  });
}
