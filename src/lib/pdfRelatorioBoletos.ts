/**
 * Relatório de boletos em PDF (uma situação ou todas), com totais. Gerado no próprio navegador.
 */
import { PDFDocument, StandardFonts, rgb, type PDFFont, type PDFPage } from 'pdf-lib';

export interface BoletoReportRow {
  numero: string;
  cliente: string;
  vencimento: string; // dd/mm/aaaa
  valor: number;
  saldo: number;
  situacao: string;
}

const PAGE_W = 595.28;
const PAGE_H = 841.89;
const MARGIN = 40;
const TEAL = rgb(0, 54 / 255, 65 / 255);
const TEXT = rgb(0.1, 0.1, 0.1);
const MUTED = rgb(0.45, 0.45, 0.45);
const ZEBRA = rgb(0.97, 0.97, 0.97);
const HEAD_BG = rgb(1, 0.945, 0.9);
const LINE = rgb(0.75, 0.75, 0.75);

const COLS = [
  { key: 'numero', label: 'Nº doc.', w: 52, align: 'left' },
  { key: 'cliente', label: 'Cliente', w: 158, align: 'left' },
  { key: 'vencimento', label: 'Vencimento', w: 66, align: 'left' },
  { key: 'valor', label: 'Valor', w: 74, align: 'right' },
  { key: 'saldo', label: 'Saldo', w: 74, align: 'right' },
  { key: 'situacao', label: 'Situação', w: 91, align: 'left' }
] as const;

/** Valor no padrão brasileiro com espaço após R$ (sem caractere especial). */
export function brl(v: number): string {
  const [int, dec] = Math.abs(v).toFixed(2).split('.') as [string, string];
  const grouped = int.replace(/\B(?=(\d{3})+(?!\d))/g, '.');
  return `R$ ${v < 0 ? '-' : ''}${grouped},${dec}`;
}

function fit(font: PDFFont, s: string, maxW: number, size: number): { s: string; size: number } {
  let text = s;
  let sz = size;
  while (font.widthOfTextAtSize(text, sz) > maxW && sz > 6) sz -= 0.25;
  while (font.widthOfTextAtSize(text, sz) > maxW && text.length > 1) text = text.slice(0, -2) + '…';
  return { s: text, size: sz };
}

export async function buildBoletosReportPdf(opts: { title: string; subtitle: string; rows: BoletoReportRow[]; generatedAt: string }): Promise<Uint8Array> {
  const doc = await PDFDocument.create();
  const reg = await doc.embedFont(StandardFonts.Helvetica);
  const bold = await doc.embedFont(StandardFonts.HelveticaBold);
  const tableW = COLS.reduce((s, c) => s + c.w, 0);
  const bottom = MARGIN + 30;
  let page: PDFPage = doc.addPage([PAGE_W, PAGE_H]);
  let pageNo = 1;
  let y: number;

  const header = (p: PDFPage) => {
    p.drawText('JK CHOPP', { x: MARGIN, y: PAGE_H - MARGIN - 14, size: 16, font: bold, color: TEAL });
    p.drawText('Gestão de boletos', { x: MARGIN, y: PAGE_H - MARGIN - 27, size: 8, font: reg, color: MUTED });
    const t = fit(bold, opts.title, 300, 13);
    p.drawText(t.s, { x: PAGE_W - MARGIN - bold.widthOfTextAtSize(t.s, t.size), y: PAGE_H - MARGIN - 14, size: t.size, font: bold, color: TEAL });
    const sub = fit(reg, opts.subtitle, 300, 8.5);
    p.drawText(sub.s, { x: PAGE_W - MARGIN - reg.widthOfTextAtSize(sub.s, sub.size), y: PAGE_H - MARGIN - 27, size: sub.size, font: reg, color: MUTED });
    p.drawLine({ start: { x: MARGIN, y: PAGE_H - MARGIN - 36 }, end: { x: PAGE_W - MARGIN, y: PAGE_H - MARGIN - 36 }, thickness: 1, color: TEAL });
    return PAGE_H - MARGIN - 52;
  };

  const tableHeader = (p: PDFPage, top: number) => {
    p.drawRectangle({ x: MARGIN, y: top - 16, width: tableW, height: 16, color: HEAD_BG });
    let x = MARGIN;
    for (const c of COLS) {
      const tx = c.align === 'right' ? x + c.w - 5 - bold.widthOfTextAtSize(c.label, 8) : x + 5;
      p.drawText(c.label, { x: tx, y: top - 11, size: 8, font: bold, color: TEAL });
      x += c.w;
    }
    return top - 16;
  };

  const footer = (p: PDFPage, n: number) => {
    p.drawText(`Gerado em ${opts.generatedAt}`, { x: MARGIN, y: MARGIN - 8, size: 7.5, font: reg, color: MUTED });
    const t = `Página ${n}`;
    p.drawText(t, { x: PAGE_W - MARGIN - reg.widthOfTextAtSize(t, 7.5), y: MARGIN - 8, size: 7.5, font: reg, color: MUTED });
  };

  y = header(page);
  y = tableHeader(page, y);
  let zebra = false;
  for (const row of opts.rows) {
    if (y - 16 < bottom) {
      footer(page, pageNo);
      page = doc.addPage([PAGE_W, PAGE_H]);
      pageNo++;
      y = header(page);
      y = tableHeader(page, y);
      zebra = false;
    }
    if (zebra) page.drawRectangle({ x: MARGIN, y: y - 16, width: tableW, height: 16, color: ZEBRA });
    zebra = !zebra;
    let x = MARGIN;
    const values: Record<string, string> = { numero: row.numero, cliente: row.cliente, vencimento: row.vencimento, valor: brl(row.valor), saldo: brl(row.saldo), situacao: row.situacao };
    for (const c of COLS) {
      const f = fit(reg, values[c.key] ?? '', c.w - 10, 8.5);
      const tx = c.align === 'right' ? x + c.w - 5 - reg.widthOfTextAtSize(f.s, f.size) : x + 5;
      page.drawText(f.s, { x: tx, y: y - 11.5, size: f.size, font: reg, color: TEXT });
      x += c.w;
    }
    y -= 16;
    page.drawLine({ start: { x: MARGIN, y }, end: { x: MARGIN + tableW, y }, thickness: 0.4, color: LINE });
  }

  // Totais
  const sum = (k: 'valor' | 'saldo') => opts.rows.reduce((s, r) => s + r[k], 0);
  if (y - 60 < bottom) {
    footer(page, pageNo);
    page = doc.addPage([PAGE_W, PAGE_H]);
    pageNo++;
    y = header(page);
  }
  y -= 18;
  page.drawText(`Total de boletos: ${opts.rows.length}`, { x: MARGIN, y, size: 9, font: bold, color: TEAL });
  page.drawText(`Valor: ${brl(sum('valor'))}`, { x: MARGIN + 170, y, size: 9, font: bold, color: TEAL });
  page.drawText(`Saldo: ${brl(sum('saldo'))}`, { x: MARGIN + 340, y, size: 9, font: bold, color: TEAL });
  footer(page, pageNo);
  return doc.save();
}

export const REPORT_COLUMNS = COLS.map((c) => c.key);
