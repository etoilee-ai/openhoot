export const headline = ["Between Thinking and Doing,", "Just Speak."];
export const title = `OpenHoot — ${headline.join(" ")}`;
export const subtitle = {
  en: "Dictation and Voice Assistant for Mac. Free forever and open source.",
  zh: "永久免费、开源的语音输入与语音助手。",
  ja: "ずっと無料で使える、オープンソースの音声入力と音声アシスタント。",
};
export const description = `${subtitle.en} Dictate offline or use Voice Assistant with Codex or Claude Code.`;

// The homepage and privacy introduction describe the same Mac build.
export const privacyCopy = {
  en: {
    title: "Offline dictation.",
    local: {
      title: "Local transcription",
      line: "OpenHoot transcribes speech locally. Cloud proofreading is optional.",
    },
    control: {
      title: "You control dictation",
      line: "Press Esc to cancel before the text is inserted.",
    },
    link: "How we handle data",
  },
  zh: {
    title: "在 Mac 上离线听写",
    local: { title: "本机语音转写", line: "OpenHoot 在本机转写，云端校对可选。" },
    control: { title: "听写由你掌控", line: "文字插入前，按 Esc 即可取消。" },
    link: "我们如何处理数据",
  },
  ja: {
    title: "オフラインで音声入力",
    local: {
      title: "Mac 上で文字起こし",
      line: "OpenHoot は Mac 上で文字に変換します。クラウド校正は任意です。",
    },
    control: {
      title: "いつでも入力を中止",
      line: "テキストが挿入される前に Esc キーでキャンセルできます。",
    },
    link: "データの取り扱い",
  },
};
