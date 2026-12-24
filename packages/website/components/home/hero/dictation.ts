import type { Lang } from "../../site/site-shell";

// The same mishearing in each translation. Only the highlighted word changes.
export const original = "Rekrist";
export const replacement = "Raycast";

const copy = {
  en: {
    subject: "Your favorite Mac apps",
    question: "Which tools do you use to organize your notes?",
    before: "I use Obsidian for my notes. It works well with ",
    after: " and Alfred.",
    label: "Dictation and cloud proofreading demo",
    checking: "Checking",
    corrected: "Name corrected",
    undo: "Undo",
    description:
      "A dictated email reply about Obsidian and Alfred first reads “Rekrist”. In this demo, cloud proofreading corrects the name to “Raycast” and offers Undo.",
  },
  zh: {
    subject: "常用的 Mac 应用",
    question: "你平时用哪些工具整理笔记？",
    before: "我最近在用 Obsidian 整理笔记，配合 ",
    after: " 和 Alfred，效果还不错。",
    label: "语音输入与云端校对演示",
    checking: "校对中",
    corrected: "已纠正 1 处",
    undo: "撤销",
    description:
      "语音输入与云端校对演示。口述用 Obsidian 整理笔记，配合 Raycast 和 Alfred。邮件草稿先将 Raycast 识别为 Rekrist，随后自动纠正，并显示撤销选项。",
  },
  ja: {
    subject: "よく使う Mac アプリ",
    question: "ノートの整理にどのアプリを使っていますか？",
    before: "ノートは Obsidian で整理しています。",
    after: " と Alfred も一緒に使うと便利です。",
    label: "音声入力とクラウド校正の例（日本語訳）",
    checking: "校正中",
    corrected: "1 件修正しました",
    undo: "元に戻す",
    description:
      "音声入力とクラウド校正の例（日本語訳）。Obsidian と Alfred に関する返信で、Rekrist と認識された製品名が Raycast に修正され、元に戻すボタンが表示されます。",
  },
};

export function dictation(lang: Lang) {
  const sample = copy[lang];
  return {
    ...sample,
    spoken: sample.before + replacement + sample.after,
    draft: sample.before + original + sample.after,
  };
}

// Both the automatic loop and scroll replay step through the same draft and correction.
// The first part of autoplay is timed by the moving speech, then the draft lands in Mail.
export const reviewSteps = [
  { phase: "draft", start: 0.29, duration: 800 },
  { phase: "checking", start: 0.42, duration: 1300 },
  { phase: "preview", start: 0.58, duration: 700 },
  { phase: "corrected", start: 0.69, duration: 3200 },
] as const;

export type DictationPhase = "speaking" | (typeof reviewSteps)[number]["phase"];

export function dictationPhaseAt(progress: number): DictationPhase {
  return reviewSteps.findLast((step) => progress >= step.start)?.phase ?? "speaking";
}
