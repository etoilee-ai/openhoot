import { after, NextResponse } from "next/server";
import { directDownload } from "../../../server/analytics";
import { latestMacBuild } from "../../../lib/mac-download";

export const dynamic = "force-dynamic";

/** Redirect to the same checked DMG used by the download page. */
export async function GET(request: Request) {
  try {
    const response = NextResponse.redirect((await latestMacBuild()).url, 302);
    after(() => directDownload(request, true));
    return response;
  } catch (reason) {
    after(() => directDownload(request, false));
    console.error("download: no build to offer", reason);
    return new NextResponse(
      "The download is unavailable right now. Please try again in a few minutes.",
      { status: 503 },
    );
  }
}
