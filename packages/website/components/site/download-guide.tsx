"use client";

import { useEffect, useState } from "react";
import { reportWebsite } from "../../lib/website-events";
import { OpenHootIcon } from "./openhoot-icon";
import { AppleGlyph, usePageLang, type Lang } from "./site-shell";

type Copy = {
  h1: string;
  sub: string;
  again: string;
  failedTitle: string;
  failed: string;
  retry: string;
  facts: { version: string; os: string; chip: string; free: string };
  steps: [
    { title: string; line: (file?: string) => string },
    { title: string; line: string },
    { title: string; line: string },
  ];
  toggles: [string, string, string];
};
const COPY: Record<Lang, Copy> = {
  en: {
    h1: "Your download is on its way.",
    sub: "Three small steps and you are talking to your Mac.",
    again: "Download again",
    failedTitle: "The download isn't available right now.",
    failed: "We couldn’t verify that the DMG is available. Please try again in a few minutes.",
    retry: "Try again",
    facts: { version: "Version", os: "macOS 15 or later", chip: "Apple silicon", free: "Free" },
    steps: [
      {
        title: "Move it to Applications",
        line: (file = "the DMG") => `Open ${file} in Downloads. Drag OpenHoot.app to Applications.`,
      },
      {
        title: "Allow three permissions",
        line: "Allow Microphone and Accessibility for dictation, then Screen & System Audio Recording for Voice Assistant.",
      },
      {
        title: "Pick a speech model, then talk",
        line: "Download the recommended model or choose another under “Show more”. Tap right ⌥ and speak.",
      },
    ],
    toggles: ["Microphone", "Accessibility", "Screen Recording"],
  },
  zh: {
    h1: "下载已经开始",
    sub: "再走三小步，就可以对着 Mac 说话了。",
    again: "重新下载",
    failedTitle: "暂时无法下载",
    failed: "暂时无法确认 DMG 安装包是否可用，请稍后再试。",
    retry: "再试一次",
    facts: { version: "版本", os: "macOS 15 或更高版本", chip: "Apple 芯片", free: "免费" },
    steps: [
      {
        title: "拖进“应用程序”",
        line: (file = "DMG 安装包") =>
          `在“下载”文件夹中双击 ${file}，把 OpenHoot.app 拖进“应用程序”。`,
      },
      {
        title: "允许三项权限",
        line: "为听写开启麦克风和辅助功能，再为语音助手开启屏幕与系统音频录制权限。",
      },
      {
        title: "选一个语音模型，然后开口",
        line: "下载推荐模型，或在「显示更多」里选择其他模型。轻按右 ⌥，说点什么。",
      },
    ],
    toggles: ["麦克风", "辅助功能", "屏幕录制"],
  },
  ja: {
    h1: "ダウンロードを開始しました",
    sub: "あと 3 ステップで、Mac に話しかけられます。",
    again: "もう一度ダウンロード",
    failedTitle: "現在ダウンロードできません",
    failed: "DMG ファイルを確認できませんでした。しばらくしてからもう一度お試しください。",
    retry: "もう一度試す",
    facts: { version: "バージョン", os: "macOS 15 以降", chip: "Apple シリコン", free: "無料" },
    steps: [
      {
        title: "「アプリケーション」に移動",
        line: (file = "DMG ファイル") =>
          `「ダウンロード」で ${file} を開き、OpenHoot.app を「アプリケーション」にドラッグします。`,
      },
      {
        title: "3 つの権限を許可",
        line: "音声入力にはマイクとアクセシビリティを、音声アシスタントには画面収録とシステムオーディオ録音を許可します。",
      },
      {
        title: "音声モデルを選んで、話す",
        line: "おすすめのモデルをダウンロードするか、「Show more」で別のモデルを選びます。右 ⌥ を押して話してください。",
      },
    ],
    toggles: ["マイク", "アクセシビリティ", "画面収録"],
  },
};

/** The download page: the newest build starts downloading once the page is open, and three steps show what
    to do with it. Without a build to offer, the page says so instead of pretending. */
export function DownloadGuide({ url, version }: { url?: string; version?: string }) {
  const copy = COPY[usePageLang()];
  useEffect(() => {
    if (!url) {
      reportWebsite({ event: "website_download_unavailable", source: "page" });
      return;
    }
    // a moment after the page has drawn, so the visitor sees where they are before the browser's download bar
    const timer = window.setTimeout(() => {
      reportWebsite({ event: "website_download_requested", source: "automatic" });
      window.location.assign(url);
    }, 900);
    return () => window.clearTimeout(timer);
  }, [url]);
  const [again, setAgain] = useState(0);
  const art = [
    <div className="vp-drag" key="drag">
      <OpenHootIcon size={56} tile />
      <svg viewBox="0 0 24 24">
        <path d="M5 12h14m0 0-5-5m5 5-5 5" />
      </svg>
      <span className="vp-folder" />
    </div>,
    <div className="vp-toggles" key="toggles">
      {copy.toggles.map((name) => (
        <span key={name}>
          {name}
          <i />
        </span>
      ))}
    </div>,
    <span className="vp-key" key="key">
      <b>⌥</b>
      <span>option</span>
    </span>,
  ];
  return (
    <main data-state={url ? "ready" : "failed"}>
      <header className="vp-head">
        <h1>{url ? copy.h1 : copy.failedTitle}</h1>
        {url ? (
          <p>{copy.sub}</p>
        ) : (
          <p className="vp-fail" role="alert">
            {copy.failed}
          </p>
        )}
        <div className="vp-progress" aria-hidden="true">
          <i key={again} />
        </div>
        <div className="vp-get">
          <a
            className="vp-again"
            href={url ?? "/download"}
            onClick={() => {
              if (url) reportWebsite({ event: "website_download_requested", source: "manual" });
              setAgain((n) => n + 1);
            }}
          >
            <AppleGlyph />
            {url ? copy.again : copy.retry}
          </a>
          <ul className="vp-facts">
            <li>DMG</li>
            {version && (
              <li>
                {copy.facts.version} {version}
              </li>
            )}
            <li>{copy.facts.os}</li>
            <li>{copy.facts.chip}</li>
            <li>{copy.facts.free}</li>
          </ul>
        </div>
      </header>
      <ol className="vp-path" data-steps="3">
        {copy.steps.map((step, n) => (
          <li className="vp-step" key={n}>
            <div className="vp-art" aria-hidden="true">
              {art[n]}
            </div>
            <span className="vp-num">{String(n + 1).padStart(2, "0")}</span>
            <h3>{step.title}</h3>
            <p>{typeof step.line === "string" ? step.line : step.line(url?.split("/").at(-1))}</p>
          </li>
        ))}
      </ol>
    </main>
  );
}
