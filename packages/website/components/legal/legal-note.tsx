"use client";

import { usePageLang } from "../site/site-shell";

const NOTE = {
  zh: "法律文本以英文为准，暂未提供译文。",
  ja: "法的文書は英語版のみを提供しています。",
} as const;

/** Legal text is kept in English only; readers who chose another language are told so. */
export function LegalEnglishNote() {
  const lang = usePageLang();
  return lang === "en" ? null : <p className="vp-english">{NOTE[lang]}</p>;
}
