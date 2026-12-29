import type { Metadata } from "next";
import type { ReactNode } from "react";
import { SiteDocument } from "../components/site/site-document";
import { siteUrl } from "../lib/site-url";
import "./globals.css";

export const metadata: Metadata = {
  metadataBase: siteUrl,
  title: "OpenHoot",
  icons: {
    icon: { url: "/brand/icon.svg", type: "image/svg+xml", sizes: "any" },
    apple: { url: "/apple-icon", type: "image/png", sizes: "180x180" },
  },
};

export default function RootLayout({ children }: { children: ReactNode }) {
  return <SiteDocument>{children}</SiteDocument>;
}
