import { ProductPage } from "../../components/home/product-page";
import { productMetadata } from "../../lib/product-metadata";

export const metadata = productMetadata("/", "ja");

export default function Dictation() {
  return <ProductPage product="/" lang="ja" />;
}
