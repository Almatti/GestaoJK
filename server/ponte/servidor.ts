// Ponte financeira: utilidades do servidor. Segredos e URLs vêm só de variáveis de ambiente
// e nunca são devolvidos em resposta, log ou mensagem de erro.
import { createClient, type SupabaseClient } from '@supabase/supabase-js';
import { timingSafeEqual } from 'node:crypto';
import {
  nomeVariavelSegredo, nomeVariavelUrl, TAMANHO_MINIMO_SEGREDO, type SiglaPeer,
} from '../../src/domain/ponte/configuracao';

export function clienteServico(): SupabaseClient {
  const url = process.env.SUPABASE_URL ?? process.env.VITE_SUPABASE_URL;
  const chave = process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!url || !chave) throw new Error('Configuração do servidor ausente');
  return createClient(url, chave, { auth: { persistSession: false, autoRefreshToken: false } });
}

export function segredoDoPeer(sigla: SiglaPeer): string | undefined {
  return process.env[nomeVariavelSegredo(sigla)];
}

export function urlDoPeer(sigla: SiglaPeer): string | undefined {
  const v = process.env[nomeVariavelUrl(sigla)];
  return v ? v.replace(/\/+$/, '') : undefined;
}

/** Configurado = segredo com tamanho mínimo e URL definida. Não revela qual dos dois falta. */
export function peerConfigurado(sigla: SiglaPeer): boolean {
  const segredo = segredoDoPeer(sigla);
  return Boolean(segredo && segredo.length >= TAMANHO_MINIMO_SEGREDO && urlDoPeer(sigla));
}

export function agoraSegundos(): number {
  return Math.floor(Date.now() / 1000);
}

export function resposta(status: number, corpo: unknown): Response {
  return new Response(JSON.stringify(corpo), {
    status,
    headers: { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' },
  });
}

/** Cron da Vercel envia `Authorization: Bearer <CRON_SECRET>`. Comparação em tempo constante. */
export function cronAutorizado(request: Request): boolean {
  const segredo = process.env.CRON_SECRET;
  if (!segredo || segredo.length < TAMANHO_MINIMO_SEGREDO) return false;
  const esperado = Buffer.from(`Bearer ${segredo}`);
  const recebido = Buffer.from(request.headers.get('authorization') ?? '');
  return recebido.length === esperado.length && timingSafeEqual(recebido, esperado);
}
