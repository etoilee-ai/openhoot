import type { Metadata } from "next";
import type { ReactNode } from "react";
import { PageStatistics } from "../components/site/page-statistics";
import { description } from "../lib/home/copy";
import { siteUrl } from "../lib/site-url";
import "./globals.css";

export const metadata: Metadata = {
  metadataBase: siteUrl,
  title: "OpenHoot",
  description,
};

export default function RootLayout({ children }: { children: ReactNode }) {
  return (
    <html lang="en">
      <body>
        {children}
        <PageStatistics />
      </body>
    </html>
  );
}
