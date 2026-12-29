"use client";

import { productPaths } from "../../lib/product-routes";
import { OPENHOOT_REPOSITORY_URL, usePageLang } from "./site-shell";
import styles from "./blog-index.module.css";

const copy = {
  en: {
    title: "OpenHoot Blog",
    empty: "We haven’t published any posts yet.",
    demo: "See how cloud proofreading corrects misheard names",
    guide: "Read the user guide on GitHub",
  },
  zh: {
    title: "OpenHoot 博客",
    empty: "这里还没有文章。",
    demo: "看演示，了解云端校对如何纠正听错的专有名词",
    guide: "在 GitHub 阅读使用指南（英文）",
  },
  ja: {
    title: "OpenHoot ブログ",
    empty: "まだ記事はありません。",
    demo: "固有名詞の聞き間違いを直すクラウド校正のデモを見る",
    guide: "GitHub でユーザーガイドを読む（英語）",
  },
};

export function BlogIndex() {
  const lang = usePageLang();
  const text = copy[lang];
  return (
    <main className="vp-head">
      <h1>{text.title}</h1>
      <p>{text.empty}</p>
      <div className={styles.resources}>
        <a href={`${productPaths["/"][lang]}#proofreading`}>
          {text.demo} <span aria-hidden="true">→</span>
        </a>
        <a href={`${OPENHOOT_REPOSITORY_URL}/blob/main/docs/guides/usage.md`} hrefLang="en">
          {text.guide} <span aria-hidden="true">↗</span>
        </a>
      </div>
    </main>
  );
}
