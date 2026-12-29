import type { MetadataRoute } from "next";
import { alternates } from "../lib/product-metadata";
import { productPaths, type Product } from "../lib/product-routes";
import { siteUrl } from "../lib/site-url";

export default function sitemap(): MetadataRoute.Sitemap {
  const products = (Object.keys(productPaths) as Product[]).flatMap((product) =>
    Object.values(productPaths[product]).map((path) => ({
      url: new URL(path, siteUrl).href,
      alternates: { languages: alternates(product) },
    })),
  );
  return [
    ...products,
    ...["/download", "/privacy", "/terms"].map((path) => ({
      url: new URL(path, siteUrl).href,
    })),
  ];
}
