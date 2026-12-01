import { PDFDocument, StandardFonts, rgb } from "pdf-lib";
import QRCode from "qrcode";
import { pdfSafe } from "../reports/pdf";

export interface CertData { code: string; name: string; class: string; school: string; issued_on: string; attendance_pct: number }

/** One A4 landscape page. The QR opens the public check page, so a printed copy can be verified by anyone. */
export async function certificatePdf(d: CertData, verifyUrl: string): Promise<Uint8Array> {
  const doc = await PDFDocument.create();
  const font = await doc.embedFont(StandardFonts.Helvetica), bold = await doc.embedFont(StandardFonts.HelveticaBold);
  const W = 842, H = 595, navy = rgb(0.043, 0.239, 0.569), grey = rgb(0.27, 0.33, 0.42);
  const page = doc.addPage([W, H]);
  page.drawRectangle({ x: 24, y: 24, width: W - 48, height: H - 48, borderColor: navy, borderWidth: 3 });
  const center = (t: string, y: number, size: number, f = font, color = rgb(0.1, 0.1, 0.1)) => {
    const s = pdfSafe(t); page.drawText(s, { x: (W - f.widthOfTextAtSize(s, size)) / 2, y, size, font: f, color }); };
  center("Certificate of Completion", H - 110, 32, bold, navy);
  center("This certifies that", H - 160, 14, font, grey);
  center(d.name, H - 215, 30, bold);
  center(`completed ${d.class}`, H - 260, 18);
  center(`at ${d.school}`, H - 285, 14, font, grey);
  center(`with an attendance rate of ${d.attendance_pct}%`, H - 320, 14);
  center(`Issued ${d.issued_on}`, H - 345, 12, font, grey);
  const png = await QRCode.toBuffer(verifyUrl, { type: "png", margin: 1, width: 240, color: { dark: "#0B3D91", light: "#FFFFFF" } });
  const img = await doc.embedPng(png);
  page.drawImage(img, { x: 72, y: 60, width: 110, height: 110 });
  page.drawText("Scan to check this certificate", { x: 196, y: 130, size: 11, font: bold, color: navy });
  page.drawText(pdfSafe(verifyUrl), { x: 196, y: 112, size: 9, font, color: grey });
  page.drawText(`Code ${d.code}`, { x: 196, y: 94, size: 9, font, color: grey });
  page.drawText("Eduquench", { x: W - 130, y: 60, size: 14, font: bold, color: navy });
  return doc.save();
}
