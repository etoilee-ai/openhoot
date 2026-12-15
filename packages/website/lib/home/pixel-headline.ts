// The hero headline drawn as squares (canvas CC2). Static: the copy is fixed here, never user or API content.
// Rows run top to bottom, `#` is lit. Capitals are 7 rows; lowercase descenders use row 8.
const GLYPHS: Record<string, string> = {
  A: ".###./#...#/#...#/#####/#...#/#...#/#...#",
  L: "#..../#..../#..../#..../#..../#..../#####",
  P: "####./#...#/#...#/####./#..../#..../#....",
  R: "####./#...#/#...#/####./#.#../#..#./#...#",
  S: ".####/#..../#..../.###./....#/....#/####.",
  a: "...../...../.###./....#/.####/#...#/.####",
  d: "....#/....#/.####/#...#/#...#/#...#/.####",
  e: "...../...../.###./#...#/#####/#..../.###.",
  g: "...../...../.####/#...#/#...#/.####/....#/.###.",
  h: "#..../#..../####./#...#/#...#/#...#/#...#",
  i: "#/./#/#/#/#/#",
  k: "#.../#.../#..#/#.#./##../#.#./#..#",
  m: "...../...../##.#./#.#.#/#.#.#/#...#/#...#",
  n: "...../...../####./#...#/#...#/#...#/#...#",
  p: "...../...../####./#...#/#...#/####./#..../#....",
  s: "...../...../.####/#..../.###./....#/####.",
  t: ".#../.#../####/.#../.#../.#../..##",
  v: "...../...../#...#/#...#/#...#/.#.#./..#..",
  w: "...../...../#...#/#...#/#.#.#/#.#.#/.#.#.",
  y: "...../...../#...#/#...#/#...#/.####/....#/.###.",
  ".": "././././././#",
};

const ROWS = 8; // one line of text, descenders included
const LINE_GAP = 2; // blank rows between the two lines
const SPACE = 3; // columns for a word space
const INSET = 0.06; // each square is 0.88 of its cell
const SIZE = 0.88;
const RADIUS = 0.17;

/** One cell per lit pixel; one blank column between glyphs. A character without a glyph is a space. */
function layout(text: string) {
  const cells: Array<[number, number]> = [];
  let x = 0;
  for (const ch of text) {
    const glyph = GLYPHS[ch];
    if (!glyph) {
      x += SPACE;
      continue;
    }
    const rows = glyph.split("/");
    const width = Math.max(...rows.map((row) => row.length));
    rows.forEach((row, y) => {
      for (let i = 0; i < row.length; i++) if (row[i] === "#") cells.push([x + i, y]);
    });
    x += width + 1;
  }
  return { width: Math.max(1, x - 1), cells };
}

/** The headline as one inline SVG, every line centred on the widest. Decorative: the real text sits beside it. */
export function pixelHeadlineSvg(lines: string[]): string {
  const laid = lines.map(layout);
  const width = Math.max(...laid.map((line) => line.width));
  const height = lines.length * ROWS + (lines.length - 1) * LINE_GAP;
  const groups = laid
    .map((line, index) => {
      const left = (width - line.width) / 2;
      const top = index * (ROWS + LINE_GAP);
      const rects = line.cells
        .map(
          ([x, y]) =>
            `<rect x="${left + x + INSET}" y="${top + y + INSET}" width="${SIZE}" height="${SIZE}" rx="${RADIUS}"/>`,
        )
        .join("");
      return `<g class="h1-px-l${index + 1}">${rects}</g>`;
    })
    .join("");
  return `<svg class="h1-px" viewBox="0 0 ${width} ${height}" width="${width * 7}" height="${height * 7}" aria-hidden="true" focusable="false">${groups}</svg>`;
}
