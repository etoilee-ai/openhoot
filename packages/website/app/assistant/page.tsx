import type { Metadata } from "next";
import { OpenHootHero } from "../../components/home/hero/openhoot-hero";
import { siteFontClass } from "../../lib/site-fonts";
import "../hero.scss";
import "../scroll-demo.scss";

const title = "Voice Assistant Beta — OpenHoot";
const description =
  "Ask Codex or Claude Code to work across Mac apps by voice. See simulated tasks, check progress and learn what your agent can access.";

export const metadata: Metadata = {
  title,
  description,
  alternates: { canonical: "/assistant" },
  openGraph: { title, description, url: "/assistant", type: "website", siteName: "OpenHoot" },
  twitter: { card: "summary_large_image" },
};

export default function Assistant() {
  return <OpenHootHero fontClass={siteFontClass} assistant />;
}
