import type { Metadata } from "next";
import { OpenHootHero } from "../components/home/hero/openhoot-hero";
import { description, title } from "../lib/home/copy";
import { siteFontClass } from "../lib/site-fonts";
import "./hero.scss";
import "./scroll-demo.scss";
import "./highlights.scss";

export const metadata: Metadata = {
  title,
  description,
  alternates: { canonical: "/" },
  openGraph: {
    title,
    description,
    url: "/",
    type: "website",
    siteName: "OpenHoot",
  },
  // the share image is app/opengraph-image.tsx; show it large on X as well
  twitter: { card: "summary_large_image" },
};

export default function Home() {
  return <OpenHootHero fontClass={siteFontClass} />;
}
