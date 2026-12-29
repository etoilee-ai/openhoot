"use client";

import { usePathname } from "next/navigation";
import { useEffect, type ReactNode } from "react";
import { languageTags, productRoute } from "../../lib/product-routes";
import { reportWebsite } from "../../lib/website-events";

const pages = {
  "/": "home",
  "/assistant": "assistant",
  "/download": "download",
  "/privacy": "privacy",
  "/terms": "terms",
} as const;

/** Static product URLs set the document language in the initial HTML as well as on navigation. */
export function SiteDocument({ children }: { children: ReactNode }) {
  const pathname = usePathname();
  const route = productRoute(pathname);
  const path = route?.product ?? pathname;
  useEffect(() => {
    if (Object.hasOwn(pages, path)) {
      reportWebsite({ event: "website_page_viewed", page: pages[path as keyof typeof pages] });
    }
  }, [path]);
  return (
    <html lang={languageTags[route?.lang ?? "en"]}>
      <body>{children}</body>
    </html>
  );
}
