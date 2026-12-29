import type { Metadata } from "next";
import { title as cardAlt } from "./home/copy";
import { productPaths, type Lang, type Product } from "./product-routes";
import { siteUrl } from "./site-url";

const card = { url: "/opengraph-image", width: 1200, height: 630, alt: cardAlt };
const locale = { en: "en_US", zh: "zh_CN", ja: "ja_JP" };

const dictationCopy = {
  en: {
    title: "OpenHoot — Free Mac Dictation for Names and Technical Terms",
    description:
      "Dictate in English or Chinese on your Mac, even offline. Optional cloud proofreading helps correct misheard proper nouns, brand names and technical terms.",
  },
  zh: {
    title: "OpenHoot — Mac 中英文语音输入与专有名词校对",
    description:
      "OpenHoot 是免费开源的 Mac 语音输入工具，支持中英文离线听写。中英混说时，可选的云端校对能对照录音，帮你纠正听错的专有名词和技术术语。",
  },
  ja: {
    title: "OpenHoot — Mac 向けの英語・中国語の音声入力と固有名詞の校正",
    description:
      "Mac で英語や中国語をオフラインで文字起こし。クラウド校正を使うと、聞き違えた固有名詞や専門用語を録音と照らし合わせて修正できます。",
  },
};

const assistantCopy = {
  en: {
    title: "Voice Assistant Beta for Mac — Codex and Claude Code | OpenHoot",
    description:
      "Use Codex or Claude Code by voice on your Mac. Watch simulated tasks, learn how to connect an agent and see what it can access.",
  },
  zh: {
    title: "OpenHoot 语音助手测试版 — 在 Mac 上用语音操作 Codex 和 Claude Code",
    description:
      "在 Mac 上连按两下右侧 Option 键，用语音向 Codex 或 Claude Code 交代任务。查看模拟演示，了解连接方法、任务进度和访问权限。",
  },
  ja: {
    title: "OpenHoot 音声アシスタント ベータ版 — Mac で Codex や Claude Code に音声で依頼",
    description:
      "Mac で Codex や Claude Code に声で作業を依頼。シミュレーションを見ながら、接続方法や進捗の確認、エージェントのアクセス権限を確認できます。",
  },
};

export function alternates(product: Product) {
  const paths = productPaths[product];
  const en = new URL(paths.en, siteUrl).href;
  return {
    en,
    "zh-Hans": new URL(paths.zh, siteUrl).href,
    ja: new URL(paths.ja, siteUrl).href,
    "x-default": en,
  };
}

export function pageMetadata(
  path: string,
  title: string,
  description: string,
  lang: Lang = "en",
): Metadata {
  return {
    title,
    description,
    alternates: { canonical: path },
    openGraph: {
      title,
      description,
      url: path,
      type: "website",
      siteName: "OpenHoot",
      locale: locale[lang],
      images: [card],
    },
    twitter: { card: "summary_large_image", title, description, images: [card] },
  };
}

export function productCopy(product: Product, lang: Lang) {
  return (product === "/" ? dictationCopy : assistantCopy)[lang];
}

export function productMetadata(product: Product, lang: Lang): Metadata {
  const { title, description } = productCopy(product, lang);
  const path = productPaths[product][lang];
  return {
    ...pageMetadata(path, title, description, lang),
    alternates: { canonical: path, languages: alternates(product) },
  };
}
