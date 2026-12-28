// POST /api/ponte/acordar — o próprio banco (pg_net) chama aqui logo que um evento entra na fila de saída,
// e a cada 2 minutos se houver nova tentativa vencida. Autorização: segredo gerado no banco
// (integration_secrets 'ponte'), lido só pelo servidor. Nada além de "enviar o que já está na fila" acontece aqui.
import { timingSafeEqual } from 'node:crypto';
import { enviarParaTodos } from '../../server/ponte/envio';
import { clienteServico, resposta } from '../../server/ponte/servidor';

export async function POST(request: Request): Promise<Response> {
  const recebido = request.headers.get('x-ponte-acordar') ?? '';
  if (recebido.length < 32) return resposta(401, { erro: 'Não autorizado' });
  const db = clienteServico();
  const { data } = await db.from('integration_secrets').select('data').eq('provider', 'ponte').single();
  const esperado = String((data?.data as { webhook_secret?: string } | null)?.webhook_secret ?? '');
  const a = Buffer.from(recebido);
  const b = Buffer.from(esperado);
  if (!esperado || a.length !== b.length || !timingSafeEqual(a, b)) return resposta(401, { erro: 'Não autorizado' });
  return resposta(200, await enviarParaTodos(db));
}

export async function GET(): Promise<Response> {
  return resposta(405, { erro: 'Use POST' });
}
