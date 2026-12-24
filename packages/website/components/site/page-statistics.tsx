"use client";

import { usePathname } from "next/navigation";
import { useEffect } from "react";
import { reportWebsite } from "../../lib/website-events";

const pages = {
  "/": "home",
  "/assistant": "assistant",
  "/download": "download",
  "/privacy": "privacy",
  "/terms": "terms",
} as const;

export function PageStatistics() {
  const path = usePathname();
  useEffect(() => {
    if (Object.hasOwn(pages, path)) {
      reportWebsite({ event: "website_page_viewed", page: pages[path as keyof typeof pages] });
    }
  }, [path]);
  return null;
}
