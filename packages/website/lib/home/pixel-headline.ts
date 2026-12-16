// The share card uses a fixed headline, never user or API content.
// Rows run top to bottom, `#` is lit. Capitals are 7 rows; lowercase descenders use row 8.
const GLYPHS: Record<string, string> = {
  A: ".###./#...#/#...#/#####/#...#/#...#/#...#",
  B: "####./#...#/#...#/####./#...#/#...#/####.",
  D: "####./#...#/#...#/#...#/#...#/#...#/####.",
  J: "..###/...#./...#./...#./...#./#..#./.##..",
  L: "#..../#..../#..../#..../#..../#..../#####",
  P: "####./#...#/#...#/####./#..../#..../#....",
  R: "####./#...#/#...#/####./#.#../#..#./#...#",
  S: ".####/#..../#..../.###./....#/....#/####.",
  T: "#####/..#../..#../..#../..#../..#../..#..",
  a: "...../...../.###./....#/.####/#...#/.####",
  d: "....#/....#/.####/#...#/#...#/#...#/.####",
  e: "...../...../.###./#...#/#####/#..../.###.",
  g: "...../...../.####/#...#/#...#/.####/....#/.###.",
  h: "#..../#..../####./#...#/#...#/#...#/#...#",
  i: "#/./#/#/#/#/#",
  k: "#.../#.../#..#/#.#./##../#.#./#..#",
  m: "...../...../##.#./#.#.#/#.#.#/#...#/#...#",
  n: "...../...../####./#...#/#...#/#...#/#...#",
  o: "...../...../.###./#...#/#...#/#...#/.###.",
  p: "...../...../####./#...#/#...#/####./#..../#....",
  s: "...../...../.####/#..../.###./....#/####.",
  t: ".#../.#../####/.#../.#../.#../..##",
  u: "...../...../#...#/#...#/#...#/#...#/.####",
  v: "...../...../#...#/#...#/#...#/.#.#./..#..",
  w: "...../...../#...#/#...#/#.#.#/#.#.#/.#.#.",
  y: "...../...../#...#/#...#/#...#/.####/....#/.###.",
  ",": "../../../../../.#/.#/#.",
  ".": "././././././#",
};

const ROWS = 8; // one line of text, descenders included
const SPACE = 3; // columns for a word space
const INSET = 0.06; // each square is 0.88 of its cell
const SIZE = 0.88;
const RADIUS = 0.17;

/** One cell per lit pixel; one blank column between glyphs. */
function layout(text: string) {
  const cells: Array<[number, number]> = [];
  let x = 0;
  for (const ch of text) {
    if (ch === " ") {
      x += SPACE;
      continue;
    }
    const glyph = GLYPHS[ch];
    if (!glyph) throw new Error(`Missing share card glyph for "${ch}"`);
    const rows = glyph.split("/");
    const width = Math.max(...rows.map((row) => row.length));
    rows.forEach((row, y) => {
      for (let i = 0; i < row.length; i++) if (row[i] === "#") cells.push([x + i, y]);
    });
    x += width + 1;
  }
  return { width: Math.max(1, x - 1), cells };
}

/** Keep each line independent so the short closing phrase can be set larger on the card. */
export function pixelHeadlineLine(text: string, width: number, fill: string) {
  const { width: columns, cells } = layout(text);
  const rects = cells
    .map(
      ([x, y]) =>
        `<rect x="${x + INSET}" y="${y + INSET}" width="${SIZE}" height="${SIZE}" rx="${RADIUS}"/>`,
    )
    .join("");
  const svg = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${columns} ${ROWS}" fill="${fill}">${rects}</svg>`;
  return {
    src: `data:image/svg+xml,${encodeURIComponent(svg)}`,
    width,
    height: Math.round((width * ROWS) / columns),
  };
}
