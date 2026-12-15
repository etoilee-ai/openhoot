import { after, NextResponse } from "next/server";
import { directDownload } from "../../../server/analytics";
import { latestMacBuild } from "../../../lib/mac-download";

export const dynamic = "force-dynamic";

/** A plain link to the newest Mac build: redirects straight to the archive. The page at /download does not go
    through here; it reads the same feed on the server and starts the archive itself. */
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
