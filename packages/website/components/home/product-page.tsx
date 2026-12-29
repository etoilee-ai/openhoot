import { productCopy } from "../../lib/product-metadata";
import { languageTags, productPaths, type Lang, type Product } from "../../lib/product-routes";
import { siteFontClass } from "../../lib/site-fonts";
import { siteUrl } from "../../lib/site-url";
import { OpenHootHero } from "./hero/openhoot-hero";
import "../../app/hero.scss";
import "../../app/scroll-demo.scss";
import "../../app/highlights.scss";

export function ProductPage({ product, lang }: { product: Product; lang: Lang }) {
  const { title, description } = productCopy(product, lang);
  const websiteId = new URL("/#website", siteUrl).href;
  const data = {
    "@context": "https://schema.org",
    "@graph": [
      {
        "@type": "WebSite",
        "@id": websiteId,
        name: "OpenHoot",
        url: siteUrl.href,
      },
      {
        "@type": "WebPage",
        url: new URL(productPaths[product][lang], siteUrl).href,
        name: title,
        description,
        inLanguage: languageTags[lang],
        isPartOf: { "@id": websiteId },
      },
    ],
  };
  return (
    <>
      <script
        type="application/ld+json"
        dangerouslySetInnerHTML={{ __html: JSON.stringify(data).replace(/</g, "\u003c") }}
      />
      <OpenHootHero fontClass={siteFontClass} assistant={product === "/assistant"} />
    </>
  );
}
