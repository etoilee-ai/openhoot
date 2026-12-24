"use client";

import { useEffect, useRef, useState } from "react";
import { OpenHootIcon } from "../../site/openhoot-icon";
import type { Lang } from "../../site/site-shell";

const copy = {
  en: {
    feature: "Cloud proofreading · Preview",
    title: "Catch misheard names.",
    line: "OpenHoot can check unclear words against the recording and fix names or technical terms in place.",
    example: "Sample draft",
    next: "Next example",
    undo: "Undo",
    replace: "Replace",
    samples: [
      ["The latest mockups are in ", "Fihma", "Figma", "."],
      ["I use ", "Runecast", "Raycast", " to launch apps."],
      ["We run our analytics on ", "Click House", "ClickHouse", "."],
    ],
    notice:
      "For flagged dictations, Codex can send the full recording, initial transcript and draft to OpenAI. This may use subscription credits.",
    settings: "Requirements and settings",
    setup:
      "Proofreading turns on by default when you first connect ChatGPT through Codex. To keep dictation offline, turn off Enable proofreading in Settings → Capture.",
    needs:
      "Requires Apple silicon, GPU acceleration, Qwen3-ASR 0.6B Q4_K_M in Chinese or automatic mode, microphone input and an account with GPT-6.3 Astra audio access. In supported editors, you have five seconds to undo an automatic correction.",
  },
  zh: {
    feature: "云端校对 · 功能预览",
    title: "专有名词，听错了也能改",
    line: "OpenHoot 会结合录音和上下文，自动纠正听错的产品名和专业术语。",
    example: "听写示例",
    next: "换个例子",
    undo: "撤销",
    replace: "替换",
    samples: [
      ["把今天的会议纪要发到", "飞叔", "飞书", "群里。"],
      ["最新的设计稿已经上传到", "蓝狐", "蓝湖", "了。"],
      ["周五之前做完这个页面的", "交互原形", "交互原型", "。"],
    ],
    notice: "校对疑似错误时，Codex 会将整段录音、原始转写和草稿发送给 OpenAI，可能消耗订阅额度。",
    settings: "使用条件与设置",
    setup:
      "首次通过 Codex 连接 ChatGPT 时，校对默认开启。如需完全离线听写，请在「设置 → 采集」中关闭校对。",
    needs:
      "需使用搭载 Apple 芯片的 Mac、麦克风输入和支持 GPT-6.3 Astra 音频输入的账号。选择 Qwen3-ASR 0.6B Q4_K_M 模型，开启 GPU 加速，语言设为中文或自动。在支持自动替换的编辑器中，改动可在 5 秒内撤销。",
  },
  ja: {
    feature: "クラウド校正 · プレビュー",
    title: "聞き違えた固有名詞も修正",
    line: "聞き取りが曖昧なときは、録音と文脈を照らし合わせ、製品名や専門用語をその場で修正します。",
    example: "入力例（日本語訳）",
    next: "次の例",
    undo: "元に戻す",
    replace: "置換",
    samples: [
      ["最新のデザインは ", "Fihma", "Figma", " にあります。"],
      ["アプリの起動には ", "Runecast", "Raycast", " を使います。"],
      ["データ分析には ", "Click House", "ClickHouse", " を使います。"],
    ],
    notice:
      "誤認識の疑いがある場合、Codex は録音全体、最初の文字起こし、下書きを OpenAI に送信することがあります。ご契約プランの利用枠を消費する場合があります。",
    settings: "利用条件と設定",
    setup:
      "Codex で初めて ChatGPT に接続したとき、校正は既定でオンになります。オフラインで入力するには「設定 → キャプチャ」で校正をオフにしてください。",
    needs:
      "Apple シリコン搭載の Mac、GPU アクセラレーション、中国語または自動モードの Qwen3-ASR 0.6B Q4_K_M、マイク入力、GPT-6.3 Astra の音声入力を利用できるアカウントが必要です。対応するエディタでは自動修正を 5 秒以内に取り消せます。",
  },
};

export function Proofreading({ lang }: { lang: Lang }) {
  const t = copy[lang];
  const [index, setIndex] = useState(0);
  const [phase, setPhase] = useState<"preview" | "applied" | "undone">("preview");
  const stage = useRef<HTMLDivElement>(null);
  const [start, original, correction, end] = t.samples[index];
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
          timer = window.setTimeout(() => setPhase("applied"), 1500);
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
    <section className="vh-proof" id="proofreading" aria-labelledby="vh-proof-title">
      <p className="vh-after-kicker">{t.feature}</p>
      <h2 id="vh-proof-title">{t.title}</h2>
      <p className="vh-after-line">{t.line}</p>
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
              setIndex((index + 1) % t.samples.length);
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
          {start}
          <mark key={applied ? correction : original}>{applied ? correction : original}</mark>
          {end}
        </p>
        <div className="vh-proof-strip">
          <OpenHootIcon size={21} />
          <del>{original}</del>
          <span aria-hidden="true">→</span>
          <ins>{correction}</ins>
          <button type="button" onClick={() => setPhase(applied ? "undone" : "applied")}>
            {applied ? t.undo : t.replace}
          </button>
        </div>
      </div>
      <p className="vh-proof-note">{t.notice}</p>
      <details>
        <summary>{t.settings}</summary>
        <p>{t.setup}</p>
        <p>{t.needs}</p>
      </details>
    </section>
  );
}
