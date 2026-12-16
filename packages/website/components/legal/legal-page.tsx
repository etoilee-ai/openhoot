import type { ReactNode } from "react";
import "../../app/hero.scss";
import "../../app/pages.scss";
import { siteFontClass } from "../../lib/site-fonts";
import { OpenHootIcon } from "../site/openhoot-icon";
import { SitePage } from "../site/site-shell";
import { legalEmail, legalEntity } from "./legal-info";
import { LegalEnglishNote } from "./legal-note";
import { LegalRail } from "./legal-rail";

export { legalEntity, legalEmail };

export const LegalMail = () => <a href={`mailto:${legalEmail}`}>{legalEmail}</a>;

/** `short` is a one-line name for the contents rail and list; `title` stays the full section heading. */
export type LegalSection = { id: string; title: string; short: string; body: ReactNode };

/** A legal document inside the public site's bar and foot. `intro` is an optional designed page in front of
    the text (the privacy page's plain account of where a sentence goes); the document then follows as its
    second part. Each page carries its own effective date. */
export function LegalPage({
  current,
  title,
  effective,
  summary,
  sections,
  intro,
}: {
  current: "/privacy" | "/terms";
  title: string;
  effective: string;
  summary: ReactNode[];
  sections: LegalSection[];
  intro?: ReactNode;
}) {
  const Heading = intro ? "h2" : "h1";
  return (
    <SitePage fontClass={siteFontClass} page="legal" current={current}>
      {intro}
      <main id="policy">
        <header className="vp-legal-head" data-first={intro ? undefined : ""}>
          <Heading>{title}</Heading>
          <p className="vp-meta">
            Effective {effective} · {legalEntity}
          </p>
        </header>
        {/* a contents rail that stays put on the left, the text in one reading column; one column below 1000px */}
        <div className="vp-doc">
          <aside className="vp-aside">
            <LegalRail sections={sections.map(({ id, short }) => ({ id, title: short }))} />
          </aside>
          <article className="vp-text">
            <LegalEnglishNote />
            {/* the abstract: what the document says, before the document says it */}
            <div className="vp-short">
              <p className="legal-label">In short</p>
              <ul>
                {summary.map((item, index) => (
                  <li key={index}>{item}</li>
                ))}
              </ul>
            </div>
            <details className="vp-contents">
              <summary>Contents</summary>
              <ol>
                {sections.map((section) => (
                  <li key={section.id}>
                    <a href={`#${section.id}`}>{section.short}</a>
                  </li>
                ))}
              </ol>
            </details>
            {sections.map((section, index) => (
              <section key={section.id} id={section.id} aria-labelledby={`${section.id}-title`}>
                <h2 id={`${section.id}-title`}>
                  <span className="legal-num">{index + 1}</span>
                  {section.title}
                </h2>
                {section.body}
              </section>
            ))}
            <p className="vp-end" aria-hidden="true">
              <OpenHootIcon size={28} />
            </p>
          </article>
        </div>
      </main>
    </SitePage>
  );
}
