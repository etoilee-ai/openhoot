import { ProductPage } from "../../components/home/product-page";
import { productMetadata } from "../../lib/product-metadata";

export const metadata = productMetadata("/assistant", "en");

export default function Assistant() {
  return <ProductPage product="/assistant" lang="en" />;
}
