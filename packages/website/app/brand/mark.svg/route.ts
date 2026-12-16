import { brandSvg } from "../../../lib/brand-mark";

export const dynamic = "force-static";

export function GET() {
  return brandSvg("mark.svg");
}
