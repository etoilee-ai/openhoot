import type { Metadata } from "next";
import { Poppins } from "next/font/google";
import localFont from "next/font/local";
import Link from "next/link";
import { echoMarkUri } from "../lib/brand-mark";

/* the same self-hosted Poppins as the homepage, and the site's Geist Mono for the label */
const poppins = Poppins({ subsets: ["latin"], weight: ["400", "600"], display: "swap" });
const geistMono = localFont({
  src: "../public/fonts/geist-mono-latin.woff2",
  weight: "100 900",
  display: "swap",
});

export const metadata: Metadata = { title: "Page not found — OpenHoot" };

/** The site-wide 404: the homepage's dark ground and echo mark, one sentence, one way back. */
export default function NotFound() {
  return (
    <main
      className={`${poppins.className} flex min-h-svh flex-col items-center justify-center bg-[#131209] px-4 text-center text-white`}
    >
      {/* decorative: the shared echo mark, so its geometry lives in one place */}
      <img className="size-10" src={echoMarkUri} width={40} height={40} alt="" aria-hidden="true" />
      <p
        className={`${geistMono.className} mt-8 text-xs uppercase tracking-[0.14em] text-white/45`}
      >
        404 · Page not found
      </p>
      <h1 className="mt-3 text-[32px] leading-10 font-semibold sm:text-[40px] sm:leading-[48px]">
        This page isn&rsquo;t here.
      </h1>
      <p className="mt-3 max-w-[420px] text-balance text-base leading-6 text-white/65">
        The link may be old, or the address mistyped.
      </p>
      <Link
        href="/"
        className="mt-10 inline-flex h-12 items-center gap-2 rounded-xl bg-white px-6 text-base font-semibold text-[#131209] transition-colors hover:bg-[#e8e8e8] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-white"
      >
        Back to OpenHoot
        <svg className="size-4" viewBox="0 0 256 256" fill="currentColor" aria-hidden="true">
          <path d="M224.49,136.49l-72,72a12,12,0,0,1-17-17L187,140H40a12,12,0,0,1,0-24H187L135.51,64.48a12,12,0,0,1,17-17l72,72A12,12,0,0,1,224.49,136.49Z" />
        </svg>
      </Link>
    </main>
  );
}
