import type { Metadata } from "next";
import { pageMetadata } from "../../lib/product-metadata";
import "../hero.scss";
import "../pages.scss";
import { DownloadGuide } from "../../components/site/download-guide";
import { SitePage } from "../../components/site/site-shell";
import { latestMacBuild, type MacBuild } from "../../lib/mac-download";
import { siteFontClass } from "../../lib/site-fonts";

export const metadata: Metadata = pageMetadata(
  "/download",
  "Download OpenHoot — Free Dictation for Mac",
  "Download the free, open-source Mac dictation app for Apple silicon and macOS 15 or later. Set up English or Chinese speech-to-text in three steps.",
);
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
