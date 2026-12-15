"use client";

import { privacyCopy } from "../../lib/home/copy";
import { usePageLang, type Lang } from "./site-shell";

const shortcut: Record<Lang, { title: string; line: string }> = {
  en: { title: "Tap once. Just talk.", line: "Tap right Option to start and again to finish." },
  zh: { title: "按一下，开口说", line: "按右侧 Option 键开始，再按一次结束。" },
  ja: { title: "キーを押して話す", line: "右の Option キーで開始し、もう一度押すと終了します。" },
};

export function PrivacyIntro() {
  const lang = usePageLang();
  const copy = privacyCopy[lang];
  const cards = [shortcut[lang], copy.local, copy.control];
  const icons = [
    // a key cap that goes down when pressed
    <svg viewBox="0 0 28 28" key="key" data-icon="key">
      <rect className="vp-i-shade" x="4" y="6.500" width="20" height="18" rx="5.500" />
      <g className="vp-i-cap">
        <rect x="4" y="3.500" width="20" height="18" rx="5.500" />
        <path d="M9.500 9.500h2.700l3.600 6h2.700M15.500 9.500h3" />
      </g>
    </svg>,
    // a lock whose shackle drops shut
    <svg viewBox="0 0 28 28" key="lock" data-icon="lock">
      <path className="vp-i-shackle" d="M9.500 12.500V9a4.500 4.500 0 0 1 9 0v3.500" />
      <rect x="5.500" y="12.500" width="17" height="12" rx="3.800" />
      <path className="vp-i-hole" d="M14 17v3" />
    </svg>,
    // a check that draws itself
    <svg viewBox="0 0 28 28" key="ask" data-icon="ask">
      <circle className="vp-i-ring" cx="14" cy="14" r="10" pathLength="1" />
      <path className="vp-i-tick" d="m9.600 14.400 3 3 5.800-6.500" pathLength="1" />
    </svg>,
  ];
  return (
    <>
      <header className="vp-head">
        <h1>{copy.title}</h1>
        <p>{copy.link}</p>
      </header>
      <ul className="vp-points">
        {cards.map((card, n) => (
          <li key={n}>
            <span aria-hidden="true">{icons[n]}</span>
            <h3>{card.title}</h3>
            <p>{card.line}</p>
          </li>
        ))}
      </ul>
    </>
  );
}
