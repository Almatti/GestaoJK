// Assinatura HMAC-SHA256 do contrato da ponte (v1).
// Assinado: `${timestamp}.${corpo}`. No GET, o corpo é o caminho com a query, exatamente como enviado.
import { createHmac, timingSafeEqual } from 'node:crypto';
import { TAMANHO_MINIMO_SEGREDO } from './configuracao';

export const JANELA_ASSINATURA_SEGUNDOS = 300;

export function assinar(segredo: string, timestamp: string, corpo: string): string {
  return createHmac('sha256', segredo).update(`${timestamp}.${corpo}`).digest('hex');
}

export type ResultadoAssinatura =
  | { ok: true }
  | { ok: false; motivo: 'cabecalhos' | 'expirada' | 'assinatura' };

/**
 * Confere a assinatura recebida. Falha fechada: segredo ausente ou curto vira "assinatura inválida",
 * sem revelar qual variável está faltando.
 */
export function verificarAssinatura(p: {
  segredo: string | undefined;
  timestamp: string | null;
  assinatura: string | null;
  corpo: string;
  agoraSegundos: number;
}): ResultadoAssinatura {
  if (!p.segredo || p.segredo.length < TAMANHO_MINIMO_SEGREDO) return { ok: false, motivo: 'assinatura' };
  if (!p.timestamp || !p.assinatura || !/^\d+$/.test(p.timestamp)) return { ok: false, motivo: 'cabecalhos' };
  if (Math.abs(p.agoraSegundos - Number(p.timestamp)) > JANELA_ASSINATURA_SEGUNDOS) return { ok: false, motivo: 'expirada' };

  const esperada = Buffer.from(assinar(p.segredo, p.timestamp, p.corpo), 'hex');
  const recebida = /^[0-9a-f]{64}$/i.test(p.assinatura) ? Buffer.from(p.assinatura, 'hex') : Buffer.alloc(0);
  if (recebida.length !== esperada.length || !timingSafeEqual(recebida, esperada)) return { ok: false, motivo: 'assinatura' };
  return { ok: true };
}
