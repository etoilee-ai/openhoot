import { readFile } from "node:fs/promises";
import { join } from "node:path";
import { ImageResponse } from "next/og";
import { openHootIconUri } from "../lib/brand-mark";
import { headline as lines, title } from "../lib/home/copy";
import { pixelHeadlineSvg } from "../lib/home/pixel-headline";

/* The share card: the hero's pixel headline (white, then grey) on the page's dark ground, mark top left */
export const alt = title;
export const size = { width: 1200, height: 630 };
export const contentType = "image/png";

const headline = pixelHeadlineSvg(lines)
  .replace(/ class="h1-px"/, ' xmlns="http://www.w3.org/2000/svg"')
  .replace(/ (width|height)="\d+"/g, "")
  .replace('class="h1-px-l1"', 'fill="#ffffff"')
  .replace('class="h1-px-l2"', 'fill="#8a8a85"');
const [, columns, rows] = headline.match(/viewBox="0 0 ([\d.]+) ([\d.]+)"/)!.map(Number);
const headlineWidth = 1000;

/* the image renderer reads TTF, not the site's WOFF2, so the Poppins it needs ships as Latin subsets */
const font = (file: string) => readFile(join(process.cwd(), "assets/fonts", file));

export default async function OpenGraphImage() {
  const [regular, semibold, icon] = await Promise.all([
    font("poppins-400-latin.ttf"),
    font("poppins-600-latin.ttf"),
    openHootIconUri(),
  ]);
  return new ImageResponse(
    <div
      style={{
        width: "100%",
        height: "100%",
        display: "flex",
        flexDirection: "column",
        background: "#131209",
        backgroundImage:
          "radial-gradient(ellipse 70% 55% at 50% 118%, rgba(84, 120, 255, 0.34), rgba(84, 120, 255, 0) 70%)",
        padding: "64px 72px",
        color: "#ffffff",
        fontFamily: "Poppins",
      }}
    >
      <div style={{ display: "flex", alignItems: "center", gap: 14 }}>
        <img src={icon} width={44} height={44} alt="" />
        <div style={{ display: "flex", fontSize: 36, fontWeight: 600 }}>
          OpenHoot<span style={{ color: "#ffffff" }}>.</span>
        </div>
      </div>
      <div
        style={{
          flex: 1,
          display: "flex",
          flexDirection: "column",
          alignItems: "center",
          justifyContent: "center",
          gap: 36,
        }}
      >
        <img
          src={`data:image/svg+xml,${encodeURIComponent(headline)}`}
          width={headlineWidth}
          height={Math.round((headlineWidth * rows) / columns)}
          alt=""
        />
        <div style={{ fontSize: 30, color: "rgba(255, 255, 255, 0.64)" }}>
          Offline dictation and Voice Assistant for Mac.
        </div>
      </div>
    </div>,
    {
      ...size,
      fonts: [
        { name: "Poppins", data: regular, weight: 400, style: "normal" },
        { name: "Poppins", data: semibold, weight: 600, style: "normal" },
      ],
    },
  );
}
