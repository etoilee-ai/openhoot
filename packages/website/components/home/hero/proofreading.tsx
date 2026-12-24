"use client";

import { useEffect, useRef, useState } from "react";
import { OpenHootIcon } from "../../site/openhoot-icon";
import type { Lang } from "../../site/site-shell";
import { proofreadingSamples } from "./proofreading-samples";

const copy = {
  en: {
    title: "Catch misheard names.",
    example: "Cloud proofreading demo",
    next: "Next example",
    undo: "Undo",
    replace: "Replace",
  },
  zh: {
    title: "专有名词，听错了也能改",
    example: "云端校对演示",
    next: "换个例子",
    undo: "撤销",
    replace: "替换",
  },
  ja: {
    title: "聞き違えた固有名詞も修正",
    example: "クラウド校正例（日本語訳）",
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
  const [index, setIndex] = useState(0);
  const [phase, setPhase] = useState<"preview" | "applied" | "undone">("preview");
  const stage = useRef<HTMLDivElement>(null);
  const samples = proofreadingSamples[lang];
  const sentence = samples[index];
  const changes = sentence.filter((part) => typeof part !== "string");
  const applied = phase === "applied";

  // Play once as the sample comes into view. An undo stays put until the reader acts.
  useEffect(() => {
    if (phase !== "preview" || !stage.current) return;
    if (window.matchMedia("(prefers-reduced-motion: reduce)").matches) {
      setPhase("applied");
      return;
    }
    let timer: number;
    const observer = new IntersectionObserver(
      ([entry]) => {
        window.clearTimeout(timer);
        if (entry.intersectionRatio >= 0.6) {
          timer = window.setTimeout(() => setPhase("applied"), 700);
        }
      },
      { threshold: 0.6 },
    );
    observer.observe(stage.current);
    return () => {
      observer.disconnect();
      window.clearTimeout(timer);
    };
  }, [phase, index]);

  return (
    <div className="vh-proof-stage" ref={stage} data-applied={applied}>
      <div className="vh-proof-toolbar">
        <span>
          <svg width="20" height="20" viewBox="0 0 20 20" aria-hidden="true">
            <path d="M2 9v2m4-6v10m4-13v16m4-12v8m4-6v4" />
          </svg>
          {t.example}
        </span>
        <button
          type="button"
          onClick={() => {
            setIndex((index + 1) % samples.length);
            setPhase("preview");
          }}
        >
          {t.next}
          <svg width="18" height="18" viewBox="0 0 20 20" aria-hidden="true">
            <path d="M16 8a6.5 6.5 0 1 0-.5 5M16 3v5h-5" />
          </svg>
        </button>
      </div>
      <p className="vh-proof-text" aria-live="polite" aria-atomic="true">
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
        <button type="button" onClick={() => setPhase(applied ? "undone" : "applied")}>
          {applied ? t.undo : t.replace}
        </button>
      </div>
    </div>
  );
}
