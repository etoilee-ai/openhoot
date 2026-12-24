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
      title: "Speech stays on your Mac",
      line: "OpenHoot transcribes speech locally. Dictation needs no account.",
    },
    control: {
      title: "You control dictation",
      line: "Press Esc to cancel before the text is inserted.",
    },
    link: "How we handle data",
  },
  zh: {
    title: "在 Mac 上离线听写",
    local: { title: "语音留在这台 Mac 上", line: "OpenHoot 在本机转写，听写无需账号。" },
    control: { title: "听写由你掌控", line: "文字插入前，按 Esc 即可取消。" },
    link: "我们如何处理数据",
  },
  ja: {
    title: "オフラインで音声入力",
    local: {
      title: "音声処理は Mac 上で完結",
      line: "OpenHoot は Mac 上で文字に変換します。音声入力にアカウントは不要です。",
    },
    control: {
      title: "いつでも入力を中止",
      line: "テキストが挿入される前に Esc キーでキャンセルできます。",
    },
    link: "データの取り扱い",
  },
};
