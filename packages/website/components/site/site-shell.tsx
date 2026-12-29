"use client";

import {
  createContext,
  useContext,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
  type ReactNode,
} from "react";
import { usePathname } from "next/navigation";
import { languageTags, productPaths, productRoute, type Lang } from "../../lib/product-routes";
import { OpenHootIcon } from "./openhoot-icon";
import "../../app/product-nav.scss";

export const OPENHOOT_REPOSITORY_URL = "https://github.com/etoilee-ai/openhoot";

/** The public site's languages. Legal text stays in English. */
export type { Lang };
export const LANGS: { id: Lang; short: string; name: string }[] = [
  { id: "en", short: "EN", name: "English" },
  { id: "zh", short: "中文", name: "简体中文" },
  { id: "ja", short: "日本語", name: "日本語" },
];
export type NavCopy = {
  main: string;
  home: string;
  footer: string;
  blog: string;
  beta: string;
  dictation: string;
  assistant: string;
  privacy: string;
  terms: string;
  download: string;
  language: string;
};
export const NAV_COPY: Record<Lang, NavCopy> = {
  en: {
    main: "Main",
    home: "OpenHoot home",
    footer: "Footer",
    blog: "Blog",
    beta: "Beta",
    dictation: "Dictation",
    assistant: "Voice Assistant",
    privacy: "Privacy",
    terms: "Terms",
    download: "Download",
    language: "Language",
  },
  zh: {
    main: "主导航",
    home: "OpenHoot 首页",
    footer: "页脚",
    blog: "博客",
    beta: "测试版",
    dictation: "语音输入",
    assistant: "语音助手",
    privacy: "隐私",
    terms: "条款",
    download: "下载",
    language: "语言",
  },
  ja: {
    main: "メイン",
    home: "OpenHoot ホーム",
    footer: "フッター",
    blog: "ブログ",
    beta: "ベータ",
    dictation: "音声入力",
    assistant: "音声アシスタント",
    privacy: "プライバシー",
    terms: "利用規約",
    download: "ダウンロード",
    language: "言語",
  },
};

export function referringProduct() {
  if (document.referrer.startsWith(location.origin + "/")) {
    return productRoute(new URL(document.referrer).pathname);
  }
}

function preferredSiteLang(): Lang {
  const previous = referringProduct();
  if (previous) return previous.lang;
  try {
    const saved = window.localStorage.getItem("vh-lang");
    if (saved === "en" || saved === "zh" || saved === "ja") return saved;
  } catch {
    // Storage may be disabled. The browser preference still applies.
  }
  const locale = navigator.languages?.[0] || navigator.language || "en";
  const primary = locale.split("-")[0].toLowerCase();
  return primary === "zh" || primary === "ja" ? primary : "en";
}

/** Each product URL keeps its own language before and after hydration. */
export function useSiteLang(): [Lang, (next: Lang) => void] {
  const routeLang = productRoute(usePathname())?.lang;
  const [sharedLang, setSharedLang] = useState<Lang>("en");
  const lang = routeLang ?? sharedLang;
  useLayoutEffect(() => {
    if (!routeLang) setSharedLang(preferredSiteLang());
  }, [routeLang]);
  useLayoutEffect(() => {
    document.documentElement.lang = languageTags[lang];
  }, [lang]);
  const choose = (next: Lang) => {
    // A product link navigates. Keep the previous document intact for Back.
    if (!routeLang) setSharedLang(next);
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

export function AppleGlyph() {
  return (
    <svg className="vh-apple" viewBox="0 0 24 24" aria-hidden="true">
      <path d="M17.05 20.28c-.98.95-2.05.8-3.08.35-1.09-.46-2.09-.48-3.24 0-1.44.62-2.2.44-3.06-.35C2.79 15.25 3.51 7.59 9.05 7.31c1.35.07 2.29.74 3.08.8 1.18-.24 2.31-.93 3.57-.84 1.51.12 2.65.72 3.4 1.8-3.12 1.87-2.38 5.98.48 7.13-.57 1.5-1.31 2.99-2.54 4.09zM12.03 7.25c-.15-2.23 1.66-4.07 3.74-4.25.29 2.58-2.34 4.5-3.74 4.25z" />
    </svg>
  );
}

/** Both product pages use the same links, including when the header is pinned. */
export function SiteNav({
  lang,
  onLang,
  scrolled,
  current,
}: {
  lang: Lang;
  onLang: (next: Lang) => void;
  scrolled?: boolean;
  current?: "/" | "/assistant" | "/privacy" | "/terms" | "/download";
}) {
  const copy = NAV_COPY[lang];
  const [open, setOpen] = useState(false);
  const languageButton = useRef<HTMLButtonElement>(null);
  useEffect(() => {
    if (!open) return;
    const close = (event: Event) => {
      if (event instanceof KeyboardEvent) {
        if (event.key !== "Escape") return;
        languageButton.current?.focus();
      } else if ((event.target as Element).closest(".vh-lang")) return;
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
      <nav className="vh-nav" aria-label={copy.main}>
        <a className="vh-brand" href={productPaths["/"][lang]} aria-label={copy.home}>
          <OpenHootIcon size={28} />
          <span className="vh-wordmark">
            OpenHoot
            <i aria-hidden="true" />
          </span>
        </a>
        <div className="vh-products">
          <a href={productPaths["/"][lang]} aria-current={current === "/" ? "page" : undefined}>
            {copy.dictation}
          </a>
          <a
            href={productPaths["/assistant"][lang]}
            aria-current={current === "/assistant" ? "page" : undefined}
          >
            {copy.assistant} <span className="vh-beta">{copy.beta}</span>
          </a>
        </div>
        <div className="vh-nav-end">
          <div className="vh-lang" data-open={open || undefined}>
            <button
              type="button"
              ref={languageButton}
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
            <ul role="menu" aria-label={copy.language}>
              {LANGS.map((item) => {
                const props = {
                  role: "menuitemradio",
                  lang: languageTags[item.id],
                  "aria-checked": item.id === lang,
                  tabIndex: open ? 0 : -1,
                  onClick: () => {
                    onLang(item.id);
                    languageButton.current?.focus();
                    setOpen(false);
                  },
                };
                const label = (
                  <>
                    {item.name}
                    <svg viewBox="0 0 16 16" aria-hidden="true">
                      <path d="m3.6 8.5 3 3 5.8-6.600" />
                    </svg>
                  </>
                );
                return (
                  <li key={item.id} role="none">
                    {current === "/" || current === "/assistant" ? (
                      <a
                        {...props}
                        href={productPaths[current][item.id]}
                        hrefLang={props.lang}
                        onClick={(event) => {
                          if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey)
                            return;
                          if (item.id === lang) event.preventDefault();
                          if (location.hash === "#proofreading" || location.hash === "#how") {
                            event.currentTarget.hash = location.hash;
                          }
                          props.onClick();
                        }}
                      >
                        {label}
                      </a>
                    ) : (
                      <button {...props} type="button">
                        {label}
                      </button>
                    )}
                  </li>
                );
              })}
            </ul>
          </div>
          <a className="vh-nav-github" href={OPENHOOT_REPOSITORY_URL} aria-label="GitHub">
            <svg width="18" height="18" viewBox="0 0 24 24" fill="currentColor" aria-hidden="true">
              <path d="M12 .3a12 12 0 0 0-3.8 23.38c.6.11.82-.26.82-.58l-.02-2.24c-3.34.73-4.04-1.42-4.04-1.42-.54-1.39-1.33-1.76-1.33-1.76-1.09-.74.08-.73.08-.73 1.21.09 1.84 1.24 1.84 1.24 1.07 1.84 2.81 1.31 3.5 1 .11-.78.42-1.31.76-1.61-2.67-.3-5.47-1.33-5.47-5.93 0-1.31.47-2.38 1.24-3.22-.12-.3-.54-1.52.12-3.17 0 0 1.01-.32 3.3 1.23a11.5 11.5 0 0 1 6 0c2.29-1.55 3.3-1.23 3.3-1.23.66 1.65.24 2.87.12 3.17.77.84 1.24 1.91 1.24 3.22 0 4.61-2.81 5.62-5.49 5.92.43.37.82 1.11.82 2.23l-.01 3.3c0 .32.22.7.82.58A12 12 0 0 0 12 .3Z" />
            </svg>
            <span>GitHub</span>
          </a>
          <a
            className="vh-nav-cta"
            href="/download"
            aria-label={copy.download}
            aria-current={current === "/download" ? "page" : undefined}
          >
            <AppleGlyph />
            <svg className="vh-download-arrow" viewBox="0 0 20 20" aria-hidden="true">
              <path
                d="M10 2v11m-4-4 4 4 4-4M3 13v4h14v-4"
                fill="none"
                stroke="currentColor"
                strokeWidth="1.8"
                strokeLinecap="round"
                strokeLinejoin="round"
              />
            </svg>
            <span>{copy.download}</span>
          </a>
        </div>
      </nav>
    </header>
  );
}

/** The foot of every public page: the name drawn in outline across the full width, then the links. When it
    scrolls into view the letters spread to their places; a band of light crosses it now and then, and the
    pointer fills the letters it is over. */
export function SiteFoot({ lang }: { lang: Lang }) {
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
        <nav aria-label={copy.footer}>
          <a href={productPaths["/"][lang]}>{copy.dictation}</a>
          <a href={productPaths["/assistant"][lang]}>{copy.assistant}</a>
          <a href="/download">{copy.download}</a>
          <a href="/blog">{copy.blog}</a>
          <a href="/privacy">{copy.privacy}</a>
          <a href="/terms">{copy.terms}</a>
          <a className="vh-foot-github" href={OPENHOOT_REPOSITORY_URL}>
            GitHub
          </a>
        </nav>
        <span>© 2026 OpenHoot</span>
      </div>
    </footer>
  );
}

/** Shared header and footer for the download and legal pages. */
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
