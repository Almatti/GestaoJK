/**
 * Lê as instruções impressas no boleto (texto do beneficiário) e devolve as regras de cobrança que ele traz.
 * Cada cliente/boleto pode vir com instruções diferentes, por isso a leitura é feita sobre o próprio boleto.
 * Ex.: "A partir 02/12/2026 Juros 0,10%/dia." "A partir 02/12/2026 Multa de 4%." "Protesto no 3° dia útil após Venc."
 */

export interface BoletoInstructionRule {
  fine_percent?: number;
  interest_percent?: number;
  interest_period?: 'diario' | 'mensal';
  protest_after_days?: number;
  protest_day_count?: 'corridos' | 'uteis';
}

export interface BoletoInstructionsResult {
  rule: BoletoInstructionRule;
  /** Trechos reconhecidos, para mostrar ao usuário antes de aplicar. */
  found: string[];
}

const NUM = '([\\d]+(?:[.,]\\d+)?)';

function toNumber(s: string): number {
  return Number(s.replace(',', '.'));
}

export function parseBoletoInstructions(text: string): BoletoInstructionsResult {
  const t = text.replace(/\s+/g, ' ').trim();
  const rule: BoletoInstructionRule = {};
  const found: string[] = [];

  const jurosDia = t.match(new RegExp(`juros\\s*(?:de\\s*)?${NUM}\\s*%\\s*(?:/|ao|por|a\\.?)\\s*dia`, 'i'));
  const jurosMes = t.match(new RegExp(`juros\\s*(?:de\\s*)?${NUM}\\s*%\\s*(?:/|ao|por|a\\.?)\\s*m[eê]s`, 'i'));
  if (jurosDia) {
    rule.interest_percent = toNumber(jurosDia[1]!);
    rule.interest_period = 'diario';
    found.push(jurosDia[0]);
  } else if (jurosMes) {
    rule.interest_percent = toNumber(jurosMes[1]!);
    rule.interest_period = 'mensal';
    found.push(jurosMes[0]);
  }

  const multa = t.match(new RegExp(`multa\\s*(?:de\\s*)?${NUM}\\s*%`, 'i'));
  if (multa) {
    rule.fine_percent = toNumber(multa[1]!);
    found.push(multa[0]);
  }

  const protesto = t.match(/protesto\s*(?:no|em|ap[oó]s)?\s*(\d+)\s*[°º]?\s*dias?\s*(?:(útil|util|corrido)s?)?/i);
  if (protesto) {
    rule.protest_after_days = Number(protesto[1]);
    const kind = (protesto[2] ?? '').toLowerCase();
    if (kind.startsWith('út') || kind.startsWith('ut')) rule.protest_day_count = 'uteis';
    else if (kind.startsWith('corr')) rule.protest_day_count = 'corridos';
    found.push(protesto[0]);
  }

  return { rule, found };
}
