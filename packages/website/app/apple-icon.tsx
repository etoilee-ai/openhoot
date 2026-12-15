import { ImageResponse } from "next/og";
import { brandBackground, echoMarkUri } from "../lib/brand-mark";

/* iOS rounds the corners itself, so the square is full-bleed and opaque */
export const size = { width: 180, height: 180 };
export const contentType = "image/png";

export default function AppleIcon() {
  return new ImageResponse(
    <div
      style={{
        width: "100%",
        height: "100%",
        display: "flex",
        alignItems: "center",
        justifyContent: "center",
        background: brandBackground,
      }}
    >
      <img src={echoMarkUri} width={128} height={128} alt="" />
    </div>,
    size,
  );
}
