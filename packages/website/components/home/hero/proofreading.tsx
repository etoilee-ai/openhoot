"use client";

import { useEffect, useReducer, useRef, useState } from "react";
import { OpenHootIcon } from "../../site/openhoot-icon";
import type { Lang } from "../../site/site-shell";
import {
  initialPlayback,
  playbackDelay,
  proofreadingSamples,
  updatePlayback,
  type Playback,
  type PlaybackAction,
} from "./proofreading-samples";

const copy = {
  en: {
    title: "Catch misheard names.",
    example: "Cloud proofreading demo",
    pause: "Pause examples",
    play: "Play examples",
    next: "Next example",
    undo: "Undo",
    replace: "Replace",
  },
  zh: {
    title: "专有名词，听错了也能改",
    example: "云端校对演示",
    pause: "暂停轮播",
    play: "开始轮播",
    next: "换个例子",
    undo: "撤销",
    replace: "替换",
  },
  ja: {
    title: "聞き違えた固有名詞も修正",
    example: "クラウド校正例（日本語訳）",
    pause: "自動再生を一時停止",
    play: "自動再生を開始",
    next: "次の例",
    undo: "元に戻す",
    replace: "置換",
  },
};

export function Proofreading({ lang }: { lang: Lang }) {
  return (
    <section className="vh-proof" id="proofreading" aria-labelledby="vh-proof-title">
      <h2 id="vh-proof-title">{copy[lang].title}</h2>
      <ProofreadingExample key={lang} lang={lang} />
    </section>
  );
}

function ProofreadingExample({ lang }: { lang: Lang }) {
  const t = copy[lang];
  const [playback, dispatch] = useReducer(
    (state: Playback, action: PlaybackAction) => updatePlayback(state, action, lang),
    initialPlayback,
  );
  const { index, applied, paused } = playback;
  const [visible, setVisible] = useState(false);
  const stage = useRef<HTMLDivElement>(null);
  const sentence = proofreadingSamples[lang][index];
  const changes = sentence.filter((part) => typeof part !== "string");
  const toggleLabel = paused ? t.play : t.pause;

  useEffect(() => {
    if (!stage.current) return;
    const motion = window.matchMedia("(prefers-reduced-motion: reduce)");
    const respectMotion = () => {
      if (motion.matches) dispatch("reduceMotion");
    };
    respectMotion();
    motion.addEventListener("change", respectMotion);

    let inView = false;
    const updateVisibility = () => setVisible(inView && !document.hidden);
    const observer = new IntersectionObserver(
      ([entry]) => {
        inView = entry.intersectionRatio >= 0.6;
        updateVisibility();
      },
      { threshold: 0.6 },
    );
    observer.observe(stage.current);
    document.addEventListener("visibilitychange", updateVisibility);
    return () => {
      observer.disconnect();
      document.removeEventListener("visibilitychange", updateVisibility);
      motion.removeEventListener("change", respectMotion);
    };
  }, []);

  useEffect(() => {
    const delay = playbackDelay(playback);
    if (!visible || delay === null) return;
    const timer = window.setTimeout(() => dispatch("tick"), delay);
    return () => window.clearTimeout(timer);
  }, [playback, visible]);

  return (
    <div className="vh-proof-stage" ref={stage} data-applied={applied}>
      <div className="vh-proof-toolbar">
        <span>
          <svg width="20" height="20" viewBox="0 0 20 20" aria-hidden="true">
            <path d="M2 9v2m4-6v10m4-13v16m4-12v8m4-6v4" />
          </svg>
          {t.example}
        </span>
        <div className="vh-proof-controls">
          <button
            type="button"
            aria-label={toggleLabel}
            title={toggleLabel}
            onClick={() => dispatch("toggle")}
          >
            <svg width="18" height="18" viewBox="0 0 20 20" aria-hidden="true">
              {paused ? (
                <path d="M5.5 3.5 16 10 5.5 16.5Z" />
              ) : (
                <path d="M7 4v12M13 4v12" strokeWidth="2.5" />
              )}
            </svg>
          </button>
          <button type="button" aria-label={t.next} title={t.next} onClick={() => dispatch("next")}>
            <svg width="18" height="18" viewBox="0 0 20 20" aria-hidden="true">
              <path d="M4 4.5 12.5 10 4 15.5ZM16 4v12" />
            </svg>
          </button>
        </div>
      </div>
      <p className="vh-proof-text" aria-live={paused ? "polite" : "off"} aria-atomic="true">
        {(["original", "correction"] as const).map((form) => (
          <span key={form} aria-hidden={form !== (applied ? "correction" : "original")}>
            {sentence.map((part) =>
              typeof part === "string" ? part : <mark key={part.original}>{part[form]}</mark>,
            )}
          </span>
        ))}
      </p>
      <div className="vh-proof-strip">
        <OpenHootIcon size={21} />
        <div className="vh-proof-changes">
          {changes.map(({ original, correction }) => (
            <span key={original}>
              <del>{original}</del>
              <span aria-hidden="true">→</span>
              <ins>{correction}</ins>
            </span>
          ))}
        </div>
        <button type="button" onClick={() => dispatch(applied ? "undo" : "apply")}>
          {applied ? t.undo : t.replace}
        </button>
      </div>
    </div>
  );
}
