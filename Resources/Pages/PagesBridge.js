// My Settings — Pages köprüsü.
// cupertino-files kütüphanesini (CupertinoFiles) kullanarak .pages belgelerini
// basit bir ara modele çevirir ve bu modelden yeni .pages belgesi üretir.
//
// Ara model (Swift tarafındaki PagesModel ile aynı):
//   { blocks: [Block], header?: string, footer?: string }
//   Block = { kind: "paragraph", align?, breakBefore?, spaceBefore?, spaceAfter?, runs: [Run] }
//         | { kind: "table", rows: [[string]], headerRows? }
//   Run   = { text, bold?, italic?, underline?, strike?, size?, font?, color?: "#rrggbb", link? }
//         | { image: base64, name?, width?, height? }
//
// Swift ana uygulaması şu iki işlevi sağlar:
//   MSHost.random(n)      → n rastgele baytın base64'ü
//   MSHost.cancelled()    → işlem iptal edildiyse true

// ---------------------------------------------------------------------------
// JavaScriptCore'da bulunmayan tarayıcı işlevleri (yalnızca kütüphanenin kullandıkları).

(function installRuntime(global) {
  const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  const lookup = new Int16Array(256).fill(-1);
  for (let i = 0; i < alphabet.length; i++) lookup[alphabet.charCodeAt(i)] = i;

  // Bayt dizisi ↔ base64.
  function encodeBytes(bytes) {
    const parts = [];
    let chunk = "";
    for (let i = 0; i < bytes.length; i += 3) {
      const a = bytes[i], b = bytes[i + 1], c = bytes[i + 2];
      chunk += alphabet[a >> 2] + alphabet[((a & 3) << 4) | ((b ?? 0) >> 4)]
        + (b === undefined ? "=" : alphabet[((b & 15) << 2) | ((c ?? 0) >> 6)])
        + (c === undefined ? "=" : alphabet[c & 63]);
      if (chunk.length >= 32768) { parts.push(chunk); chunk = ""; }
    }
    parts.push(chunk);
    return parts.join("");
  }
  function decodeBytes(text) {
    const clean = String(text).replace(/[^A-Za-z0-9+/]/g, "");
    const out = new Uint8Array(Math.floor(clean.length * 3 / 4));
    let bits = 0, value = 0, n = 0;
    for (let i = 0; i < clean.length; i++) {
      value = (value << 6) | lookup[clean.charCodeAt(i)];
      bits += 6;
      if (bits >= 8) { bits -= 8; out[n++] = (value >> bits) & 255; }
    }
    return out.subarray(0, n);
  }
  global.MSBase64 = { encode: encodeBytes, decode: decodeBytes };

  if (typeof global.atob !== "function") {
    global.atob = (text) => {
      const bytes = decodeBytes(text);
      let out = "";
      for (let i = 0; i < bytes.length; i += 8192) out += String.fromCharCode.apply(null, bytes.subarray(i, i + 8192));
      return out;
    };
  }
  if (typeof global.btoa !== "function") {
    global.btoa = (binary) => {
      const s = String(binary);
      const bytes = new Uint8Array(s.length);
      for (let i = 0; i < s.length; i++) {
        const code = s.charCodeAt(i);
        if (code > 255) throw new Error("btoa: Latin-1 dışı karakter");
        bytes[i] = code;
      }
      return encodeBytes(bytes);
    };
  }

  // UTF-8 kodlayıcı/çözücü. "latin1" etiketi Windows-1252 olarak okunur (tarayıcılardaki gibi).
  if (typeof global.TextEncoder !== "function") {
    global.TextEncoder = class {
      get encoding() { return "utf-8"; }
      encode(input = "") {
        const s = String(input);
        const out = [];
        for (let i = 0; i < s.length; i++) {
          let cp = s.charCodeAt(i);
          if (cp >= 0xD800 && cp <= 0xDBFF && i + 1 < s.length) {
            const next = s.charCodeAt(i + 1);
            if (next >= 0xDC00 && next <= 0xDFFF) { cp = 0x10000 + ((cp - 0xD800) << 10) + (next - 0xDC00); i++; }
            else cp = 0xFFFD;
          } else if (cp >= 0xD800 && cp <= 0xDFFF) cp = 0xFFFD;
          if (cp < 0x80) out.push(cp);
          else if (cp < 0x800) out.push(0xC0 | (cp >> 6), 0x80 | (cp & 63));
          else if (cp < 0x10000) out.push(0xE0 | (cp >> 12), 0x80 | ((cp >> 6) & 63), 0x80 | (cp & 63));
          else out.push(0xF0 | (cp >> 18), 0x80 | ((cp >> 12) & 63), 0x80 | ((cp >> 6) & 63), 0x80 | (cp & 63));
        }
        return Uint8Array.from(out);
      }
    };
  }
  if (typeof global.TextDecoder !== "function") {
    const cp1252 = "€\u0081‚ƒ„…†‡ˆ‰Š‹Œ\u008DŽ\u008F"
      + "\u0090‘’“”•–—˜™š›œ\u009DžŸ";
    global.TextDecoder = class {
      constructor(label = "utf-8") {
        const name = String(label).trim().toLowerCase();
        this.singleByte = ["latin1", "l1", "iso-8859-1", "iso8859-1", "ascii", "us-ascii", "windows-1252", "cp1252"].includes(name);
        if (!this.singleByte && !["utf-8", "utf8", "unicode-1-1-utf-8"].includes(name)) {
          throw new RangeError("Desteklenmeyen metin kodlaması: " + label);
        }
      }
      get encoding() { return this.singleByte ? "windows-1252" : "utf-8"; }
      decode(input = new Uint8Array()) {
        const bytes = input instanceof ArrayBuffer ? new Uint8Array(input)
          : ArrayBuffer.isView(input) ? new Uint8Array(input.buffer, input.byteOffset, input.byteLength) : null;
        if (!bytes) throw new TypeError("TextDecoder bir bayt dizisi bekler");
        const units = [];
        let out = "";
        const flush = () => { out += String.fromCharCode.apply(null, units); units.length = 0; };
        for (let i = 0; i < bytes.length;) {
          const b = bytes[i];
          let cp;
          if (this.singleByte) { cp = b >= 0x80 && b <= 0x9F ? cp1252.charCodeAt(b - 0x80) : b; i++; }
          else if (b < 0x80) { cp = b; i++; }
          else {
            const need = b >= 0xF0 && b <= 0xF4 ? 3 : b >= 0xE0 ? 2 : b >= 0xC2 && b < 0xE0 ? 1 : -1;
            cp = need === 1 ? b & 31 : need === 2 ? b & 15 : b & 7;
            let ok = need > 0;
            for (let k = 1; ok && k <= need; k++) {
              const c = bytes[i + k];
              if (c === undefined || (c & 0xC0) !== 0x80) ok = false; else cp = (cp << 6) | (c & 63);
            }
            if (!ok || cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF)) { cp = 0xFFFD; i++; }
            else i += need + 1;
          }
          if (cp >= 0x10000) { cp -= 0x10000; units.push(0xD800 + (cp >> 10), 0xDC00 + (cp & 1023)); }
          else units.push(cp);
          if (units.length >= 8192) flush();
        }
        flush();
        return out;
      }
    };
  }

  if (typeof global.crypto !== "object" || global.crypto === null) global.crypto = {};
  if (typeof global.crypto.getRandomValues !== "function") {
    global.crypto.getRandomValues = (array) => {
      const target = new Uint8Array(array.buffer, array.byteOffset, array.byteLength);
      target.set(decodeBytes(MSHost.random(target.length)).subarray(0, target.length));
      return array;
    };
  }
})(globalThis);

// ---------------------------------------------------------------------------
// Okuma ve yazma.

var PagesBridge = (() => {
  // Kütüphane bu dosyadan sonra yüklenir; adlara ilk kullanımda erişilir.
  const library = () => CupertinoFiles;
  const ALIGN_NAMES = ["left", "right", "center", "justify", "natural"];
  const OBJECT_MARK = /[\uFFFC]/g;

  function stopIfCancelled() {
    if (MSHost.cancelled()) throw new Error("İşlem iptal edildi.");
  }

  function hexColor(color) {
    if (!color || typeof color.r !== "number") return undefined;
    const part = (v) => Math.round(Math.max(0, Math.min(1, v)) * 255).toString(16).padStart(2, "0");
    return "#" + part(color.r) + part(color.g) + part(color.b);
  }
  function colorFromHex(hex) {
    const m = /^#?([0-9a-f]{2})([0-9a-f]{2})([0-9a-f]{2})$/i.exec(hex ?? "");
    return m ? { r: parseInt(m[1], 16) / 255, g: parseInt(m[2], 16) / 255, b: parseInt(m[3], 16) / 255 } : undefined;
  }
  function alignName(value) {
    if (typeof value === "number") return ALIGN_NAMES[value];
    if (typeof value === "string") {
      const n = /(\d)$/.exec(value);
      return n ? ALIGN_NAMES[Number(n[1])] : value;
    }
    return undefined;
  }

  /** Kütüphanenin biçim nesnesini modeldeki kısa alanlara çevirir (yalnızca dolu olanlar). */
  function runStyle(f = {}) {
    const style = {};
    if (f.bold) style.bold = true;
    if (f.italic) style.italic = true;
    if (f.underline) style.underline = true;
    if (f.strikethru) style.strike = true;
    if (typeof f.fontSize === "number") style.size = f.fontSize;
    if (f.fontName) style.font = f.fontName;
    const color = hexColor(f.fontColor);
    if (color && color !== "#000000") style.color = color;
    return style;
  }
  function libraryStyle(run) {
    const f = {};
    if (run.bold !== undefined) f.bold = !!run.bold;
    if (run.italic !== undefined) f.italic = !!run.italic;
    if (run.underline) f.underline = 1;
    if (run.strike) f.strikethru = 1;
    if (run.size > 0) f.fontSize = run.size;
    if (run.font) f.fontName = run.font;
    const color = colorFromHex(run.color);
    if (color) f.fontColor = color;
    return f;
  }

  function cellText(value) {
    if (!value) return "";
    switch (value.type) {
      case "text": case "richText": return String(value.value ?? "");
      case "number": return String(value.value);
      case "bool": return value.value ? "TRUE" : "FALSE";
      case "date": return value.value instanceof Date && !isNaN(value.value) ? value.value.toISOString().slice(0, 10) : "";
      case "duration": return String(value.seconds) + " s";
      default: return "";
    }
  }

  function tableBlock(table) {
    const rows = [];
    for (let r = 0; r < table.rowCount; r++) rows.push(new Array(table.columnCount).fill(""));
    for (const cell of table.cells()) {
      if (rows[cell.row] && cell.column < table.columnCount && rows[cell.row][cell.column] === "") {
        rows[cell.row][cell.column] = cellText(cell.value);
      }
    }
    return { kind: "table", rows, headerRows: table.headerRowCount ?? 0 };
  }

  function imageRun(image) {
    const bytes = image.data();
    if (!bytes) return null;
    const run = { image: MSBase64.encode(bytes), name: image.fileName ?? "image.png" };
    const geometry = image.geometry?.() ?? {};
    if (geometry.width > 0) run.width = geometry.width;
    if (geometry.height > 0) run.height = geometry.height;
    return run;
  }

  /** Bir metin deposunu (gövde ya da metin kutusu) blok listesine çevirir. */
  function readStorage(document, storage, images, tables, placed) {
    const blocks = [];
    const sheetObject = storage.stylesheetId !== undefined ? document.object(storage.stylesheetId) : undefined;
    const sheet = sheetObject ? new (library().StylesheetModel)(document.store, sheetObject) : document.stylesheet;
    const text = storage.text;
    const attachments = storage.attachments().filter((a) => a.drawableId !== undefined);
    const links = storage.links();
    const runs = storage.characterStyleRuns();

    for (const paragraph of storage.paragraphs()) {
      stopIfCancelled();
      const resolved = paragraph.styleId !== undefined ? sheet.style(paragraph.styleId)?.resolved() ?? {} : {};
      const props = resolved.paragraph ?? {};
      const block = { kind: "paragraph", runs: [] };
      const align = alignName(props.alignment);
      if (align && align !== "natural" && align !== "left") block.align = align;
      if (props.spaceBefore > 0) block.spaceBefore = props.spaceBefore;
      if (props.spaceAfter > 0) block.spaceAfter = props.spaceAfter;
      // Önceki karakter sayfa (\f) ya da bölüm sonuysa (\u0004) paragraf yeni sayfada başlar.
      const before = text.charCodeAt(paragraph.start - 1);
      if (before === 12 || before === 4 || props.pageBreakBefore) block.breakBefore = true;

      // Biçimin değişebileceği tüm noktalarda metni böl.
      const cuts = new Set([paragraph.start, paragraph.end]);
      const within = (i) => i > paragraph.start && i < paragraph.end;
      for (const r of runs) { if (within(r.start)) cuts.add(r.start); if (within(r.end)) cuts.add(r.end); }
      for (const l of links) { if (within(l.start)) cuts.add(l.start); if (within(l.end)) cuts.add(l.end); }
      for (const a of attachments) {
        if (a.index >= paragraph.start && a.index < paragraph.end) { cuts.add(a.index); cuts.add(a.index + 1); }
      }
      const points = [...cuts].sort((x, y) => x - y);
      for (let i = 0; i + 1 < points.length; i++) {
        const start = points[i], end = points[i + 1];
        const attachment = attachments.find((a) => a.index === start);
        if (attachment) {
          const id = String(attachment.drawableId);
          placed.add(id);
          if (images.has(id)) {
            const run = imageRun(images.get(id));
            if (run) block.runs.push(run);
          } else if (tables.has(id)) {
            // Satır içindeki tablo kendi bloğu olur; paragrafın kalanı yeni bir blokta sürer.
            if (block.runs.length) blocks.push({ ...block, runs: block.runs.splice(0) });
            blocks.push(tableBlock(tables.get(id)));
          }
          continue;
        }
        const piece = text.slice(start, end).replace(OBJECT_MARK, "").replace(/\u2028/g, "\n").replace(/[\u0004\f]/g, "");
        if (!piece) continue;
        const run = { text: piece, ...runStyle({ ...resolved.character, ...storage.characterFormattingAt(start) }) };
        const link = links.find((l) => l.start <= start && l.end >= end);
        if (link?.url) run.link = link.url;
        block.runs.push(run);
      }
      blocks.push(block);
    }
    return blocks;
  }

  function read(base64) {
    stopIfCancelled();
    const document = library().PagesDocument.load(MSBase64.decode(base64));
    const images = new Map(document.images().map((image) => [String(image.id), image]));
    const tables = new Map(document.tables().filter((t) => t.infoObject).map((t) => [String(t.infoObject.identifier), t]));
    const placed = new Set();

    const blocks = document.bodyOrUndefined ? readStorage(document, document.body, images, tables, placed) : [];
    for (const box of document.textBoxes()) {
      if (box.storage?.text) blocks.push(...readStorage(document, box.storage, images, tables, placed));
    }
    // Sayfaya serbest yerleştirilmiş görseller ve tablolar sona eklenir.
    for (const [id, image] of images) {
      if (placed.has(id)) continue;
      const run = imageRun(image);
      if (run) blocks.push({ kind: "paragraph", runs: [run] });
    }
    for (const [id, table] of tables) if (!placed.has(id)) blocks.push(tableBlock(table));

    const section = document.sections()[0];
    const model = { blocks };
    const header = section?.headerText?.(), footer = section?.footerText?.();
    if (header) model.header = header;
    if (footer) model.footer = footer;
    stopIfCancelled();
    return JSON.stringify(model);
  }

  function write(json) {
    stopIfCancelled();
    const model = JSON.parse(json);
    const blocks = Array.isArray(model.blocks) ? model.blocks : [];
    const needsSeed = blocks.some((b) => b.kind === "table") || model.header || model.footer;
    // Boş şablonda tablo bulunmadığından, tablo gerekiyorsa tablolu küçük örnek belgeden başlanır.
    const { PagesDocument, tableSeed } = library();
    const document = needsSeed ? PagesDocument.load(tableSeed) : PagesDocument.blank();
    document.body.setText("");
    for (const section of document.sections()) { section.setHeaderText(""); section.setFooterText(""); }
    if (model.header) document.sections()[0]?.setHeaderText(String(model.header));
    if (model.footer) document.sections()[0]?.setFooterText(String(model.footer));

    const base = document.stylesheet.style("Body") ?? document.stylesheet.style("Normal");
    const baseId = typeof base?.id === "bigint" ? base.id : undefined;
    const templateTable = document.tables().find((t) => t.infoObject !== undefined)?.infoObject?.identifier;
    const styleCache = new Map();
    const pendingLinks = [];
    let tableCount = 0;

    // Aynı hizalama/boşluk birleşimini kullanan paragraflar aynı stili paylaşır.
    function paragraphStyle(block) {
      const paragraph = {};
      if (block.align && block.align !== "left") paragraph.alignment = block.align === "justify" ? "justified" : block.align;
      if (block.spaceBefore > 0) paragraph.spaceBefore = block.spaceBefore;
      if (block.spaceAfter > 0) paragraph.spaceAfter = block.spaceAfter;
      if (block.breakBefore) paragraph.pageBreakBefore = true;
      const key = JSON.stringify(paragraph);
      if (!styleCache.has(key)) {
        styleCache.set(key, document.stylesheet.createParagraphStyle({
          name: "My Settings " + (styleCache.size + 1),
          basedOn: baseId,
          character: { fontName: "Helvetica", fontSize: 12 },
          paragraph,
        }));
      }
      return styleCache.get(key);
    }

    function addParagraph(block) {
      const runs = Array.isArray(block.runs) ? block.runs : [];
      const text = runs.map((r) => (r.image ? "" : String(r.text ?? "").replace(/\r\n?|\n/g, "\u2028"))).join("");
      const index = document.appendParagraph(text, paragraphStyle(block));
      let position = document.paragraphs()[index]?.start ?? 0;
      const width = 595.28 - 2 * 56.69;
      for (const run of runs) {
        stopIfCancelled();
        if (run.image) {
          document.insertInlineImage(position, MSBase64.decode(run.image), {
            fileName: run.name ?? "image.png", width: run.width, height: run.height, maxWidth: width,
          });
          position += 1;
          continue;
        }
        const length = String(run.text ?? "").length;
        if (!length) continue;
        const formatting = libraryStyle(run);
        if (Object.keys(formatting).length) document.applyCharacterFormatting(position, position + length, formatting);
        if (run.link) pendingLinks.push([position, position + length, String(run.link)]);
        position += length;
      }
    }

    function addTable(block) {
      const rows = (block.rows ?? []).map((row) => (Array.isArray(row) ? row : []));
      const rowCount = Math.max(1, rows.length);
      const columnCount = Math.max(1, ...rows.map((r) => r.length));
      if (rowCount * columnCount > 100000) throw new Error("Tablo çok büyük.");
      // Tablo, boş bir paragrafın içine yerleştirilir.
      addParagraph({ kind: "paragraph", runs: [] });
      const at = Math.max(0, document.bodyText.length - 1);
      const table = document.insertInlineTable(at, { withContent: false, name: "Tablo " + (++tableCount), copyOf: templateTable });
      if (table.rowCount < rowCount) table.insertRows(table.rowCount, rowCount - table.rowCount);
      if (table.rowCount > rowCount) table.deleteRows(rowCount, table.rowCount - rowCount);
      if (table.columnCount < columnCount) table.insertColumns(table.columnCount, columnCount - table.columnCount);
      if (table.columnCount > columnCount) table.deleteColumns(columnCount, table.columnCount - columnCount);
      table.nameVisible = false;
      table.setBands({ headerRows: Math.min(block.headerRows ?? 0, rowCount), headerColumns: 0, footerRows: 0 });
      for (let r = 0; r < rowCount; r++) {
        stopIfCancelled();
        for (let c = 0; c < columnCount; c++) table.setCell(r, c, String(rows[r]?.[c] ?? ""));
      }
      for (let c = 0; c < columnCount; c++) table.setColumnWidth(c, 480 / columnCount);
    }

    for (const block of blocks) {
      stopIfCancelled();
      if (block.kind === "table") addTable(block); else addParagraph(block);
    }
    for (const [start, end, url] of pendingLinks) document.insertLink(start, end, url);

    stopIfCancelled();
    const bytes = document.save();
    // Yazılan belge yeniden açılabiliyor mu? Açılamıyorsa yarım dosya üretmek yerine hata ver.
    if (!PagesDocument.load(bytes).bodyOrUndefined) throw new Error("Oluşturulan Pages belgesi doğrulanamadı.");
    return MSBase64.encode(bytes);
  }

  return { read, write };
})();
