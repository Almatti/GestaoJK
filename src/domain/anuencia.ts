/**
 * Declaração de anuência (modelo 30091). Só os dados variam; o texto e o layout são fixos.
 * Sem assinatura digital: o bloco de assinatura fica em branco para o signatário preencher.
 */

export interface Address {
  street?: string | null;
  number?: string | null;
  complement?: string | null;
  district?: string | null;
  city?: string | null;
  state?: string | null;
  cep?: string | null;
}

export interface AnuenciaTitle {
  documentNumber: string;
  amount: number;
  ourNumber: string;
  issueDate: string; // ISO yyyy-mm-dd
  dueDate: string; // ISO yyyy-mm-dd
}

export interface AnuenciaParty {
  personType: 'PF' | 'PJ';
  document: string;
  name?: string;
  stateRegistration?: string;
  address: Address;
}

export interface AnuenciaModel {
  cartorio: string;
  declarant: AnuenciaParty & { name: string };
  payer: AnuenciaParty;
  titles: AnuenciaTitle[];
  localUf: string;
  localCity: string;
}

export const ANUENCIA_CARTORIO = '1º TABELIONATO DE NOTAS E DE PROTESTO DE LETRAS E TÍTULOS';

const digits = (v: string | null | undefined) => (v ?? '').replace(/\D/g, '');

/** CNPJ (14) → 00.000.000/0000-00; CPF (11) → 000.000.000-00. Outros valores voltam como estão. */
export function formatDocument(v: string | null | undefined): string {
  const d = digits(v);
  if (d.length === 14) return `${d.slice(0, 2)}.${d.slice(2, 5)}.${d.slice(5, 8)}/${d.slice(8, 12)}-${d.slice(12)}`;
  if (d.length === 11) return `${d.slice(0, 3)}.${d.slice(3, 6)}.${d.slice(6, 9)}-${d.slice(9)}`;
  return v ?? '';
}

/** 16021100 → 16.021-100 */
export function formatCep(v: string | null | undefined): string {
  const d = digits(v);
  return d.length === 8 ? `${d.slice(0, 2)}.${d.slice(2, 5)}-${d.slice(5)}` : v ?? '';
}

/** Tipo de pessoa pelo documento: 14 dígitos = jurídica, 11 = física. */
export function personTypeOf(document: string | null | undefined): 'PF' | 'PJ' {
  return digits(document).length === 14 ? 'PJ' : 'PF';
}

/** Valor no padrão do modelo: R$282,99 (sem espaço; milhares com ponto). */
export function formatAmount(v: number): string {
  const [int, dec] = Math.abs(v).toFixed(2).split('.') as [string, string];
  const grouped = int.replace(/\B(?=(\d{3})+(?!\d))/g, '.');
  return `R$${v < 0 ? '-' : ''}${grouped},${dec}`;
}

/** Data no padrão do modelo: 8/10/2026 (dia e mês sem zero à esquerda). */
export function formatModelDate(iso: string): string {
  const m = iso.match(/^(\d{4})-(\d{2})-(\d{2})$/);
  return m ? `${Number(m[3])}/${Number(m[2])}/${m[1]}` : '';
}

/** Endereço em uma linha: "Rua X, 426 Bairro". */
export function addressLine(a: Address): string {
  const street = [a.street, a.number].filter((x) => x && String(x).trim()).join(', ');
  return [street, a.district].filter((x) => x && String(x).trim()).join(' ').trim();
}

export function buildAnuenciaModel(input: {
  company: { legal_name?: string | null; document?: string | null; state_registration?: string | null; address?: Address | null };
  payer: { name?: string | null; document?: string | null; address?: Address | null };
  titles: AnuenciaTitle[];
  cartorio?: string | null;
}): AnuenciaModel {
  if (!input.titles.length) throw new Error('Selecione pelo menos um título para a declaração.');
  const payerDoc = digits(input.payer.document);
  if (payerDoc.length !== 11 && payerDoc.length !== 14) throw new Error('O pagador precisa ter CPF ou CNPJ cadastrado.');
  const companyAddress = input.company.address ?? {};
  return {
    cartorio: input.cartorio?.trim() || ANUENCIA_CARTORIO,
    declarant: {
      personType: personTypeOf(input.company.document),
      document: input.company.document ?? '',
      name: input.company.legal_name ?? 'JK CHOPP',
      stateRegistration: input.company.state_registration ?? '',
      address: companyAddress
    },
    payer: {
      personType: personTypeOf(payerDoc),
      document: payerDoc,
      name: input.payer.name ?? '',
      address: input.payer.address ?? {}
    },
    titles: input.titles,
    localUf: companyAddress.state ?? '',
    localCity: companyAddress.city ?? ''
  };
}
