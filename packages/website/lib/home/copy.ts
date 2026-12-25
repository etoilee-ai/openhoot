export const headline = ["Between Thinking and Doing,", "Just Speak."];
export const title = `OpenHoot — ${headline.join(" ")}`;
export const subtitle = {
  en: "Dictation and Voice Assistant for Mac. Free forever and open source.",
  zh: "Mac 上的语音输入与语音助手，永久免费且开源。",
  ja: "Mac の音声入力と音声アシスタント。ずっと無料、オープンソース。",
};
export const description = `${subtitle.en} Dictate in English or Chinese, clean up speech locally and insert text at the cursor.`;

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
