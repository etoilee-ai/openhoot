import type { Lang } from "../../site/site-shell";

type Correction = { original: string; correction: string };
type Sample = (string | Correction)[];

// The transcript and the undo strip use the same replacements, in spoken order.
const perplexity = { original: "Probsit", correction: "Perplexity" };
const claude = { original: "Cloud", correction: "Claude" };
const headphones = { original: "Beyer Dynamic", correction: "Beyerdynamic" };
const cookware = { original: "Nercrest", correction: "Le Creuset" };

export const proofreadingSamples: Record<Lang, Sample[]> = {
  en: [
    ["Yesterday I tried ", perplexity, " and Anthropic’s ", claude, " Sonnet."],
    ["For classical music, would you pick Sennheiser or ", headphones, " headphones?"],
    ["I’d love a ", cookware, " pot, but it’s a bit pricey."],
  ],
  zh: [
    ["我昨天试了下 ", perplexity, " 和 Anthropic 的 ", claude, " Sonnet。"],
    ["你觉得 Sennheiser 和 ", headphones, " 哪个耳机更适合听古典音乐？"],
    ["我想买一个 ", cookware, " 的锅，但是感觉有点贵。"],
  ],
  ja: [
    ["最新のデザインは ", { original: "Fihma", correction: "Figma" }, " にあります。"],
    ["アプリの起動には ", { original: "Runecast", correction: "Raycast" }, " を使います。"],
    ["データ分析には ", { original: "Click House", correction: "ClickHouse" }, " を使います。"],
  ],
};
