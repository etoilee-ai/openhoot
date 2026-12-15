import { Bricolage_Grotesque, Instrument_Serif, Poppins } from "next/font/google";

/* Poppins sets the public pages; next/font self-hosts it, so visitors never call Google */
const poppins = Poppins({
  subsets: ["latin"],
  weight: ["400", "500", "600"],
  display: "swap",
  variable: "--font-poppins",
});

/* English headings are set in an italic serif */
const serif = Instrument_Serif({
  subsets: ["latin"],
  weight: "400",
  style: "italic",
  display: "swap",
  variable: "--font-serif",
});

/* The wordmark alone is set in a grotesque with more character */
const word = Bricolage_Grotesque({
  subsets: ["latin"],
  axes: ["opsz"],
  display: "swap",
  variable: "--font-word",
});

/** The font variables every public page puts on its root element. */
export const siteFontClass = `${poppins.variable} ${serif.variable} ${word.variable}`;
