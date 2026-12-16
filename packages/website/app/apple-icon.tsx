import { ImageResponse } from "next/og";
import { openHootIconUri } from "../lib/brand-mark";

export const size = { width: 180, height: 180 };
export const contentType = "image/png";

export default async function AppleIcon() {
  // iOS applies its own mask to the opaque square.
  return new ImageResponse(
    <div style={{ display: "flex", background: "#0c0b10" }}>
      <img src={await openHootIconUri()} {...size} alt="" />
    </div>,
    size,
  );
}
