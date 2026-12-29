import type { Metadata } from "next";
import { pageMetadata } from "../../lib/product-metadata";
import { BlogIndex } from "../../components/site/blog-index";
import { SitePage } from "../../components/site/site-shell";
import { siteFontClass } from "../../lib/site-fonts";
import "../hero.scss";
import "../pages.scss";

const title = "Blog — OpenHoot";
const description =
  "Explore the OpenHoot demo for correcting misheard names in dictation and read the Mac user guide.";

export const metadata: Metadata = {
  ...pageMetadata("/blog", title, description),
  // Keep the empty index out of search until the first post is published.
  robots: { index: false, follow: true },
};

export default function BlogPage() {
  return (
    <SitePage fontClass={siteFontClass} page="blog">
      <BlogIndex />
    </SitePage>
  );
}
