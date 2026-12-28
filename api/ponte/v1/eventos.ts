// POST /api/ponte/v1/eventos — recebe um lote assinado de outro sistema e devolve o resultado de cada evento.
import { verificarAssinatura } from '../../../src/domain/ponte/assinatura';
import { isSiglaPeer } from '../../../src/domain/ponte/configuracao';
import { validarLote } from '../../../src/domain/ponte/eventos';
import { agoraSegundos, clienteServico, resposta, segredoDoPeer } from '../../../server/ponte/servidor';

export async function POST(request: Request): Promise<Response> {
  const corpo = await request.text();
  const origem = request.headers.get('x-ponte-origem');
  if (!isSiglaPeer(origem)) return resposta(401, { erro: 'Assinatura inválida' });

  const verificacao = verificarAssinatura({
    segredo: segredoDoPeer(origem),
    timestamp: request.headers.get('x-ponte-timestamp'),
    assinatura: request.headers.get('x-ponte-assinatura'),
    corpo,
    agoraSegundos: agoraSegundos(),
  });
  if (!verificacao.ok) return resposta(401, { erro: 'Assinatura inválida' });

  let json: unknown;
  try {
    json = JSON.parse(corpo);
  } catch {
    return resposta(400, { erro: 'JSON inválido' });
  }
  const lote = validarLote(json);
  if (!lote.ok) return resposta(400, { erro: lote.motivo });

  const db = clienteServico();
  const resultados: { id: string; resultado: string; mensagem: string }[] = [];
  for (const evento of lote.eventos) {
    const { data, error } = await db.rpc('jkponte_aplicar_evento', { p_origem: origem, p_evento: evento });
    if (error || !data) {
      // Falha de banco: 5xx para o remetente tentar o lote inteiro de novo (os já processados são ignorados pelo id).
      return resposta(503, { erro: 'Indisponível, tente novamente' });
    }
    const r = data as { id: string; resultado: string; mensagem?: string };
    resultados.push({ id: r.id, resultado: r.resultado, mensagem: r.mensagem ?? '' });
  }
  return resposta(200, { resultados });
}

export async function GET(): Promise<Response> {
  return resposta(405, { erro: 'Use POST' });
}
