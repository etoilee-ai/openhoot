export const productPaths = {
  "/": { en: "/", zh: "/zh", ja: "/ja" },
  "/assistant": { en: "/assistant", zh: "/zh/assistant", ja: "/ja/assistant" },
} as const;

export type Product = keyof typeof productPaths;
export type Lang = keyof (typeof productPaths)["/"];
export const languageTags = { en: "en", zh: "zh-Hans", ja: "ja" } as const;

export function productRoute(path: string) {
  for (const product of Object.keys(productPaths) as Product[]) {
    const paths = productPaths[product];
    for (const lang of Object.keys(paths) as Lang[]) {
      if (path === paths[lang]) return { product, lang };
    }
  }
}
