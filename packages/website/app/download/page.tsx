import type { Metadata } from "next";
import "../hero.scss";
import "../pages.scss";
import { DownloadGuide } from "../../components/site/download-guide";
import { SitePage } from "../../components/site/site-shell";
import { latestMacBuild, type MacBuild } from "../../lib/mac-download";
import { siteFontClass } from "../../lib/site-fonts";

export const metadata: Metadata = {
  title: "Download OpenHoot for Mac",
  description:
    "Download the OpenHoot DMG for Mac and set it up in three steps. Free. macOS 15 or later, Apple silicon.",
  alternates: { canonical: "/download" },
};
export const dynamic = "force-dynamic";

/** The download starts by itself; the page says what to do with it once it has arrived. */
export default async function DownloadPage() {
  let build: MacBuild | null = null;
  try {
    build = await latestMacBuild({ includeVersion: true });
  } catch (reason) {
    console.error("download: no build to offer", reason);
  }
  return (
    <SitePage fontClass={siteFontClass} page="download" current="/download">
      <DownloadGuide url={build?.url} version={build?.version} />
    </SitePage>
  );
}
