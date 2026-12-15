"use client";

import {
  createContext,
  useContext,
  useEffect,
  useId,
  useRef,
  useState,
  type ReactNode,
} from "react";
import { QUOTE_A, QUOTE_B } from "../../lib/brand-mark";

/** The public site's languages. Legal text and what happens inside the demo screens stay English. */
export type Lang = "en" | "zh" | "ja";
export const LANGS: { id: Lang; short: string; name: string }[] = [
  { id: "en", short: "EN", name: "English" },
  { id: "zh", short: "中文", name: "简体中文" },
  { id: "ja", short: "日本語", name: "日本語" },
];
export type NavCopy = {
  how: string;
  privacy: string;
  terms: string;
  download: string;
  language: string;
};
export const NAV_COPY: Record<Lang, NavCopy> = {
  en: {
    how: "How it works",
    privacy: "Privacy",
    terms: "Terms",
    download: "Download",
    language: "Language",
  },
  zh: { how: "它能做什么", privacy: "隐私", terms: "条款", download: "下载", language: "语言" },
  ja: {
    how: "できること",
    privacy: "プライバシー",
    terms: "利用規約",
    download: "ダウンロード",
    language: "言語",
  },
};

/** The language chosen last time is kept on this device and shared by every public page. */
export function useSiteLang(): [Lang, (next: Lang) => void] {
  const [lang, setLang] = useState<Lang>("en");
  useEffect(() => {
    try {
      const kept = window.localStorage.getItem("vh-lang");
      if (kept === "zh" || kept === "ja") setLang(kept);
    } catch {
      // storage can be closed to the page; English it is
    }
  }, []);
  useEffect(() => {
    document.documentElement.lang = lang === "zh" ? "zh-Hans" : lang;
  }, [lang]);
  const choose = (next: Lang) => {
    setLang(next);
    try {
      window.localStorage.setItem("vh-lang", next);
    } catch {
      // not kept, still shown
    }
  };
  return [lang, choose];
}

const LangContext = createContext<Lang>("en");
/** The language of the page a component sits in (inside `SitePage`). */
export const usePageLang = () => useContext(LangContext);

/**
 * The quote mark: two interlocking quotes (see lib/brand-mark.ts). The name is kept from the mark it replaced.
 * `lit` draws it as a solid object under a light from the upper left: lighter on top, a bright edge where the
 * light catches it, a darker edge and a soft shadow below. Without it the mark is flat and takes its colour
 * from CSS, which is what the small marks inside the demo screens need.
 */
export function EchoMark({ lit = false }: { lit?: boolean }) {
  const id = useId().replace(/[^a-zA-Z0-9]/g, "");
  if (!lit) {
    return (
      <svg className="vh-echo" viewBox="0 0 100 100" aria-hidden="true">
        <path d={QUOTE_A} />
        <path d={QUOTE_B} />
      </svg>
    );
  }
  return (
    <svg className="vh-echo is-lit" viewBox="0 0 100 100" aria-hidden="true">
      <defs>
        {/* the glass itself: tinted, a little see-through, lighter where the light enters */}
        <linearGradient id={`${id}b`} gradientUnits="userSpaceOnUse" x1="30" y1="8" x2="70" y2="94">
          <stop offset="0" stopColor="#8db0ff" stopOpacity="0.95" />
          <stop offset="0.5" stopColor="#3a74ff" stopOpacity="0.9" />
          <stop offset="1" stopColor="#2a5cf0" stopOpacity="0.82" />
        </linearGradient>
        {/* the edge of the glass catches the light at the upper left and again, faintly, at the lower right */}
        <linearGradient id={`${id}r`} gradientUnits="userSpaceOnUse" x1="22" y1="6" x2="78" y2="94">
          <stop offset="0" stopColor="#fff" stopOpacity="0.95" />
          <stop offset="0.45" stopColor="#fff" stopOpacity="0.08" />
          <stop offset="1" stopColor="#fff" stopOpacity="0.4" />
        </linearGradient>
        {/* a soft reflection across the upper part */}
        <linearGradient id={`${id}s`} gradientUnits="userSpaceOnUse" x1="40" y1="0" x2="60" y2="62">
          <stop offset="0" stopColor="#fff" stopOpacity="0.42" />
          <stop offset="1" stopColor="#fff" stopOpacity="0" />
        </linearGradient>
        <clipPath id={`${id}c`}>
          <path d={QUOTE_A} />
          <path d={QUOTE_B} />
        </clipPath>
        <filter
          id={`${id}f`}
          x="-25%"
          y="-25%"
          width="150%"
          height="160%"
          colorInterpolationFilters="sRGB"
        >
          <feGaussianBlur in="SourceAlpha" stdDeviation="2.8" />
          <feOffset dy="3" result="sh" />
          <feFlood floodColor="#1438c8" floodOpacity="0.32" />
          <feComposite in2="sh" operator="in" result="shC" />
          <feMerge>
            <feMergeNode in="shC" />
            <feMergeNode in="SourceGraphic" />
          </feMerge>
        </filter>
      </defs>
      <g filter={`url(#${id}f)`} fill={`url(#${id}b)`}>
        <path d={QUOTE_A} />
        <path d={QUOTE_B} />
      </g>
      <g clipPath={`url(#${id}c)`}>
        <rect width="100" height="100" fill={`url(#${id}s)`} />
        <g fill="none" stroke={`url(#${id}r)`} strokeWidth="3.4">
          <path d={QUOTE_A} />
          <path d={QUOTE_B} />
        </g>
      </g>
    </svg>
  );
}

export function AppleGlyph() {
  return (
    <svg className="vh-apple" viewBox="0 0 24 24" aria-hidden="true">
      <path d="M17.05 20.28c-.98.95-2.05.8-3.08.35-1.09-.46-2.09-.48-3.24 0-1.44.62-2.2.44-3.06-.35C2.79 15.25 3.51 7.59 9.05 7.31c1.35.07 2.29.74 3.08.8 1.18-.24 2.31-.93 3.57-.84 1.51.12 2.65.72 3.4 1.8-3.12 1.87-2.38 5.98.48 7.13-.57 1.5-1.31 2.99-2.54 4.09zM12.03 7.25c-.15-2.23 1.66-4.07 3.74-4.25.29 2.58-2.34 4.5-3.74 4.25z" />
    </svg>
  );
}

/** The glass bar at the top of every public page. `how` is where "How it works" leads: an anchor on the
    homepage, the homepage itself from anywhere else. `current` marks the page being read. */
export function SiteNav({
  lang,
  onLang,
  scrolled,
  how = "/#how",
  onHow,
  current,
}: {
  lang: Lang;
  onLang: (next: Lang) => void;
  scrolled?: boolean;
  how?: string;
  onHow?: (event: React.MouseEvent) => void;
  current?: "/privacy" | "/terms" | "/download";
}) {
  const copy = NAV_COPY[lang];
  const [open, setOpen] = useState(false);
  useEffect(() => {
    if (!open) return;
    const close = (event: Event) => {
      if (
        event instanceof KeyboardEvent
          ? event.key === "Escape"
          : !(event.target as Element).closest(".vh-lang")
      )
        setOpen(false);
    };
    window.addEventListener("pointerdown", close);
    window.addEventListener("keydown", close);
    return () => {
      window.removeEventListener("pointerdown", close);
      window.removeEventListener("keydown", close);
    };
  }, [open]);
  return (
    <header className="vh-top" data-scrolled={scrolled || undefined}>
      <nav className="vh-nav" aria-label="Main">
        <a className="vh-brand" href="/" aria-label="OpenHoot home">
          <EchoMark lit />
          <span className="vh-wordmark">
            OpenHoot
            <i aria-hidden="true" />
          </span>
        </a>
        <div className="vh-links">
          <a href={how} onClick={onHow}>
            {copy.how}
          </a>
          <a href="/privacy" aria-current={current === "/privacy" ? "page" : undefined}>
            {copy.privacy}
          </a>
          <a href="/terms" aria-current={current === "/terms" ? "page" : undefined}>
            {copy.terms}
          </a>
        </div>
        <div className="vh-nav-end">
          <div className="vh-lang" data-open={open || undefined}>
            <button
              type="button"
              aria-haspopup="menu"
              aria-expanded={open}
              aria-label={copy.language}
              onClick={() => setOpen((was) => !was)}
            >
              <svg viewBox="0 0 20 20" aria-hidden="true">
                <circle cx="10" cy="10" r="7.2" />
                <path d="M2.8 10h14.4M10 2.8c2.3 2 3.4 4.400 3.400 7.200S12.300 15.200 10 17.200c-2.300-2-3.400-4.400-3.400-7.200S7.700 4.800 10 2.800Z" />
              </svg>
              {LANGS.find((item) => item.id === lang)?.short}
            </button>
            <ul role="menu">
              {LANGS.map((item) => (
                <li key={item.id} role="none">
                  <button
                    type="button"
                    role="menuitemradio"
                    aria-checked={item.id === lang}
                    tabIndex={open ? 0 : -1}
                    onClick={() => {
                      onLang(item.id);
                      setOpen(false);
                    }}
                  >
                    {item.name}
                    <svg viewBox="0 0 16 16" aria-hidden="true">
                      <path d="m3.6 8.5 3 3 5.8-6.600" />
                    </svg>
                  </button>
                </li>
              ))}
            </ul>
          </div>
          <a className="vh-nav-cta" href="/download">
            <AppleGlyph />
            {copy.download}
          </a>
        </div>
      </nav>
    </header>
  );
}

/** The foot of every public page: the name drawn in outline across the full width, then the links. When it
    scrolls into view the letters spread to their places; a band of light crosses it now and then, and the
    pointer fills the letters it is over. */
export function SiteFoot({
  lang,
  how = "/#how",
  onHow,
}: {
  lang: Lang;
  how?: string;
  onHow?: (event: React.MouseEvent) => void;
}) {
  const copy = NAV_COPY[lang];
  const ref = useRef<HTMLElement>(null);
  const [seen, setSeen] = useState(false);
  useEffect(() => {
    const node = ref.current;
    if (!node) return;
    const watch = new IntersectionObserver(([entry]) => setSeen(entry.isIntersecting), {
      threshold: 0.3,
    });
    watch.observe(node);
    return () => watch.disconnect();
  }, []);
  return (
    <footer className="vh-foot" ref={ref} data-seen={seen || undefined}>
      <div
        className="vh-foot-big"
        aria-hidden="true"
        onPointerMove={(event) => {
          // the light is painted inside the letters, so measure from them
          const box = (
            event.currentTarget.firstElementChild ?? event.currentTarget
          ).getBoundingClientRect();
          event.currentTarget.style.setProperty("--mx", `${event.clientX - box.left}px`);
          event.currentTarget.style.setProperty("--my", `${event.clientY - box.top}px`);
        }}
      >
        {/* the outline is a second copy underneath, so the light can be painted inside the first */}
        <span data-text="OpenHoot.">OpenHoot.</span>
      </div>
      <div className="vh-foot-row">
        <nav aria-label="Footer">
          <a href={how} onClick={onHow}>
            {copy.how}
          </a>
          <a href="/download">{copy.download}</a>
          <a href="/privacy">{copy.privacy}</a>
          <a href="/terms">{copy.terms}</a>
        </nav>
        <span>© 2026 OpenHoot</span>
      </div>
    </footer>
  );
}

/** A public page other than the homepage: the same bar and foot around its own content. The bar gathers
    into its dark capsule as soon as the page moves. */
export function SitePage({
  fontClass,
  page,
  current,
  children,
}: {
  fontClass: string;
  page: string;
  current?: "/privacy" | "/terms" | "/download";
  children: ReactNode;
}) {
  const [lang, setLang] = useSiteLang();
  const [scrolled, setScrolled] = useState(false);
  useEffect(() => {
    const update = () => setScrolled(window.scrollY > 24);
    update();
    window.addEventListener("scroll", update, { passive: true });
    return () => window.removeEventListener("scroll", update);
  }, []);
  return (
    <LangContext.Provider value={lang}>
      <div className={`vh ${fontClass}`} data-lang={lang} data-page={page}>
        <SiteNav lang={lang} onLang={setLang} scrolled={scrolled} current={current} />
        <div className="vh-after">
          {children}
          <SiteFoot lang={lang} />
        </div>
      </div>
    </LangContext.Provider>
  );
}
