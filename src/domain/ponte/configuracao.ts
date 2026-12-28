// Ponte financeira: identificação dos sistemas e nomes das variáveis de ambiente (só no servidor).

/** Sigla deste sistema no contrato (campo `origem` dos eventos que ele envia). */
export const SIGLA_LOCAL = 'jkgestao' as const;

/** Sistemas com quem a ponte conversa. */
export const SIGLAS_PEER = ['diskchopp', 'multiempresas'] as const;
export type SiglaPeer = (typeof SIGLAS_PEER)[number];

export function isSiglaPeer(valor: string | null | undefined): valor is SiglaPeer {
  return valor != null && (SIGLAS_PEER as readonly string[]).includes(valor);
}

/** Nome da variável com o segredo compartilhado do par (ex.: PONTE_SEGREDO_DISKCHOPP). */
export function nomeVariavelSegredo(sigla: SiglaPeer): string {
  return `PONTE_SEGREDO_${sigla.toUpperCase()}`;
}

/** Nome da variável com a base do outro sistema (ex.: PONTE_URL_DISKCHOPP). */
export function nomeVariavelUrl(sigla: SiglaPeer): string {
  return `PONTE_URL_${sigla.toUpperCase()}`;
}

/** Contrato: segredo com no mínimo 16 caracteres. Abaixo disso a conexão é considerada não configurada. */
export const TAMANHO_MINIMO_SEGREDO = 16;
