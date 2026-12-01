/**
 * Gera o PDF da Declaração de Anuência (modelo 30091) com as mesmas posições do modelo original.
 * Coordenadas em pontos (A4); "yTop" é a borda superior do texto, como no modelo.
 */
import { PDFDocument, StandardFonts, rgb, type PDFFont, type PDFPage } from 'pdf-lib';
import { addressLine, formatAmount, formatCep, formatDocument, formatModelDate, type AnuenciaModel } from '@/domain/anuencia';

const PAGE_W = 595.32;
const PAGE_H = 841.92;
const ASCENT = 0.905; // ascendente da Helvetica/Arial em relação ao corpo do texto
const TEAL = rgb(0, 54 / 255, 65 / 255);
const BLACK = rgb(0, 0, 0);
const LINE = rgb(0.2, 0.2, 0.2);
const ROW_H = 17.02;

// Colunas da tabela de títulos (bordas em pontos)
const COLS = [45.16, 164.29, 256.58, 358.69, 463.42, 568.8];
const TABLE_TOP = 404.51;
const HEADER_BOTTOM = 420.87;
const HEADERS = ['Número do documento', 'Valor:', 'Nosso Número', 'Data de Emissão', 'Data de Vencimento'];

function y(yTop: number, size: number) {
  return PAGE_H - (yTop + ASCENT * size);
}

function text(p: PDFPage, s: string, x: number, yTop: number, size: number, font: PDFFont, color = TEAL) {
  p.drawText(s, { x, y: y(yTop, size), size, font, color });
  return x + font.widthOfTextAtSize(s, size);
}

function textRight(p: PDFPage, s: string, xRight: number, yTop: number, size: number, font: PDFFont, color = TEAL) {
  return text(p, s, xRight - font.widthOfTextAtSize(s, size), yTop, size, font, color);
}

function textCenter(p: PDFPage, s: string, xL: number, xR: number, yTop: number, size: number, font: PDFFont, color = BLACK) {
  return text(p, s, (xL + xR) / 2 - font.widthOfTextAtSize(s, size) / 2, yTop, size, font, color);
}

function hline(p: PDFPage, x0: number, x1: number, yTop: number, thickness = 0.75) {
  p.drawLine({ start: { x: x0, y: PAGE_H - yTop }, end: { x: x1, y: PAGE_H - yTop }, thickness, color: LINE });
}

function vline(p: PDFPage, x: number, yTop0: number, yTop1: number) {
  p.drawLine({ start: { x, y: PAGE_H - yTop0 }, end: { x, y: PAGE_H - yTop1 }, thickness: 0.75, color: LINE });
}

/** Rótulo (teal) seguido do valor (preto), com o valor logo após o rótulo. */
function labelValue(p: PDFPage, label: string, value: string, x: number, yTop: number, size: number, regular: PDFFont, bold: PDFFont, boldLabel = false) {
  const lf = boldLabel ? bold : regular;
  const end = text(p, label, x, yTop, size, lf);
  text(p, value, end + 3, yTop, size, regular, BLACK);
}

function radio(p: PDFPage, cx: number, cy: number, selected: boolean) {
  p.drawCircle({ x: cx, y: PAGE_H - cy, size: 4, borderWidth: 0.8, borderColor: TEAL, color: rgb(1, 1, 1) });
  if (selected) p.drawCircle({ x: cx, y: PAGE_H - cy, size: 2.2, color: BLACK });
}

/** Palavras (com trechos em negrito colados, ex.: "declarante" + ",") para justificar o parágrafo. */
function tokenize(runs: { t: string; bold: boolean }[]): { t: string; bold: boolean }[][] {
  const tokens: { t: string; bold: boolean }[][] = [];
  let cur: { t: string; bold: boolean }[] = [];
  for (const r of runs) {
    r.t.split(' ').forEach((part, i) => {
      if (i > 0 && cur.length) {
        tokens.push(cur);
        cur = [];
      }
      if (part) cur.push({ t: part, bold: r.bold });
    });
  }
  if (cur.length) tokens.push(cur);
  return tokens;
}

/** Parágrafo justificado com trechos em negrito. */
function justify(p: PDFPage, runs: { t: string; bold: boolean }[], x0: number, x1: number, yTop: number, size: number, regular: PDFFont, bold: PDFFont, last: boolean) {
  const font = (b: boolean) => (b ? bold : regular);
  const tokens = tokenize(runs);
  const widthOf = (tok: { t: string; bold: boolean }[]) => tok.reduce((s, seg) => s + font(seg.bold).widthOfTextAtSize(seg.t, size), 0);
  const natural = tokens.reduce((s, tok) => s + widthOf(tok), 0);
  const gaps = tokens.length - 1;
  const gap = last || gaps <= 0 ? regular.widthOfTextAtSize(' ', size) : (x1 - x0 - natural) / gaps;
  let x = x0;
  for (const tok of tokens) {
    for (const seg of tok) {
      text(p, seg.t, x, yTop, size, font(seg.bold), TEAL);
      x += font(seg.bold).widthOfTextAtSize(seg.t, size);
    }
    x += gap;
  }
}

/** Gera o PDF da declaração. Retorna os bytes (application/pdf). */
export async function buildAnuenciaPdf(m: AnuenciaModel): Promise<Uint8Array> {
  const doc = await PDFDocument.create();
  const page = doc.addPage([PAGE_W, PAGE_H]);
  const reg = await doc.embedFont(StandardFonts.Helvetica);
  const bold = await doc.embedFont(StandardFonts.HelveticaBold);
  const extra = (m.titles.length - 1) * ROW_H; // tabela cresce com mais títulos; o restante desce junto
  const dy = (v: number) => v + extra;
  const SIZE = 10;

  // Título e cartório
  text(page, 'Declaração de Anuência', 222.24, 32.72, 16, bold, TEAL);
  const cartLabelEnd = text(page, 'Ao Cartório:', 46.8, 81.83, SIZE, bold, TEAL);
  text(page, m.cartorio, cartLabelEnd + 2.5, 81.83, SIZE, bold, BLACK);

  // Declarante
  const decPJ = m.declarant.personType === 'PJ';
  text(page, 'Declarante:', 46.8, 127.06, SIZE, bold, TEAL);
  radio(page, 194.4, 152.5, !decPJ);
  text(page, 'Pessoa Física', 201.24, 146.98, SIZE, reg, TEAL);
  radio(page, 307.6, 152.5, decPJ);
  text(page, 'Pessoa Jurídica', 314.64, 146.98, SIZE, reg, TEAL);
  labelValue(page, decPJ ? 'CNPJ:' : 'CPF:', formatDocument(m.declarant.document), 46.8, 168.95, SIZE, reg, bold);
  labelValue(page, 'Inscrição Estadual:', m.declarant.stateRegistration ?? '', 46.8, 185.87, SIZE, reg, bold);
  labelValue(page, 'Endereço:', addressLine(m.declarant.address), 46.8, 202.91, SIZE, reg, bold);
  labelValue(page, 'CEP:', formatCep(m.declarant.address.cep), 46.8, 219.94, SIZE, reg, bold);
  text(page, 'UF:', 131.88, 219.94, SIZE, reg, TEAL);
  text(page, m.declarant.address.state ?? '', 150.48, 219.94, SIZE, reg, BLACK);
  text(page, 'Cidade:', 180.0, 219.94, SIZE, reg, TEAL);
  text(page, m.declarant.address.city ?? '', 217.44, 219.94, SIZE, reg, BLACK);

  // Texto da declaração (quebras de linha como no modelo)
  const L = [
    [{ t: 'O ', bold: false }, { t: 'declarante', bold: true }, { t: ', por meio do seu representante legal abaixo identificado e assinado, declara para todos os fins e efeitos', bold: false }],
    [{ t: 'de direito que o(s) título(s) de crédito de responsabilidade do ', bold: false }, { t: 'pagador', bold: true }, { t: ', objeto de protesto neste cartório, está(ão)', bold: false }],
    [{ t: 'devidamente quitado(s), razão pela qual o declarante não se opõe ao cancelamento do protesto.', bold: false }]
  ];
  justify(page, L[0]!, 46.8, 581.12, 242.62, SIZE, reg, bold, false);
  justify(page, L[1]!, 46.8, 581.12, 254.62, SIZE, reg, bold, false);
  justify(page, L[2]!, 46.8, 581.12, 266.63, SIZE, reg, bold, true);

  // Pagador
  const payPJ = m.payer.personType === 'PJ';
  text(page, 'Pagador:', 46.8, 293.63, SIZE, bold, TEAL);
  radio(page, 194.4, 316.9, !payPJ);
  text(page, 'Pessoa Física', 201.24, 311.38, SIZE, reg, TEAL);
  radio(page, 307.6, 316.9, payPJ);
  text(page, 'Pessoa Jurídica', 314.64, 311.38, SIZE, reg, TEAL);
  labelValue(page, payPJ ? 'CNPJ:' : 'CPF:', formatDocument(m.payer.document), 46.8, 333.34, SIZE, reg, bold);
  labelValue(page, 'Endereço:', addressLine(m.payer.address), 46.8, 350.26, SIZE, reg, bold);
  labelValue(page, 'CEP:', formatCep(m.payer.address.cep), 46.8, 367.3, SIZE, reg, bold);
  text(page, 'UF:', 131.88, 367.3, SIZE, reg, TEAL);
  text(page, m.payer.address.state ?? '', 150.48, 367.3, SIZE, reg, BLACK);
  text(page, 'Cidade:', 180.0, 367.3, SIZE, reg, TEAL);
  text(page, m.payer.address.city ?? '', 217.44, 367.3, SIZE, reg, BLACK);

  // Tabela de títulos
  text(page, 'Dados do(s) Título(s)', 46.8, 390.95, SIZE, reg, TEAL);
  const bottom = dy(437.89);
  hline(page, COLS[0]!, COLS[COLS.length - 1]!, TABLE_TOP);
  hline(page, COLS[0]!, COLS[COLS.length - 1]!, HEADER_BOTTOM);
  hline(page, COLS[0]!, COLS[COLS.length - 1]!, bottom);
  for (let i = 0; i < m.titles.length; i++) {
    hline(page, COLS[0]!, COLS[COLS.length - 1]!, HEADER_BOTTOM + (i + 1) * ROW_H, i === m.titles.length - 1 ? 0.75 : 0.5);
  }
  for (const c of COLS) vline(page, c, TABLE_TOP, bottom);
  HEADERS.forEach((h, i) => textCenter(page, h, COLS[i]!, COLS[i + 1]!, 407.02, SIZE, bold, TEAL));
  m.titles.forEach((t, r) => {
    const rowTop = HEADER_BOTTOM + r * ROW_H + 3.2;
    const values = [t.documentNumber, formatAmount(t.amount), t.ourNumber, formatModelDate(t.issueDate), formatModelDate(t.dueDate)];
    values.forEach((v, i) => textCenter(page, v, COLS[i]!, COLS[i + 1]!, rowTop, 9, reg, BLACK));
  });

  // Fecho e local/data (sem data, como no modelo)
  text(page, 'Por ser verdade, firma a presente declaração para que produza os efeitos legais a que se destina.', 46.8, dy(448.06), SIZE, reg, TEAL);
  const localEnd = text(page, 'Local e data:', 46.8, dy(468.94), SIZE, reg, TEAL);
  text(page, m.localUf, 109.2, dy(468.94), SIZE, reg, BLACK);
  text(page, m.localCity, 151.68, dy(468.94), SIZE, reg, BLACK);
  void localEnd;

  // Assinatura: linha e campos em branco para preenchimento manual
  hline(page, 172.8, 441.82, dy(538.04), 0.75);
  text(page, 'Nome do Signatário:', 174.36, dy(539.74), SIZE, bold, TEAL);
  text(page, 'RG:', 174.36, dy(553.9), SIZE, bold, TEAL);
  text(page, 'CPF:', 174.36, dy(567.46), SIZE, bold, TEAL);

  // Rodapé do formulário
  textRight(page, 'Modelo 30091 - Versão 11/9/2018 - Página 1/1', 572.04, 819.88, 8, reg, TEAL);

  return doc.save();
}

/** Baixa o arquivo no aparelho/navegador. */
export function downloadPdf(bytes: Uint8Array, fileName: string) {
  const url = URL.createObjectURL(new Blob([bytes as BlobPart], { type: 'application/pdf' }));
  const a = Object.assign(document.createElement('a'), { href: url, download: fileName });
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}
