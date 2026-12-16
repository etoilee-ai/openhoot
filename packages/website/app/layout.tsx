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
  icons: {
    icon: { url: "/brand/icon.svg", type: "image/svg+xml", sizes: "any" },
    apple: { url: "/apple-icon", type: "image/png", sizes: "180x180" },
  },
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
