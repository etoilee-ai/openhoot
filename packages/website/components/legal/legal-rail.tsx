"use client";

import { useEffect, useRef, useState } from "react";

/** RR2: the quiet "On this page" rail beside a legal document: it stays put and marks the section being read. */
export function LegalRail({ sections }: { sections: { id: string; title: string }[] }) {
  const [active, setActive] = useState<string | undefined>(sections[0]?.id);
  const rail = useRef<HTMLElement>(null);
  // the entry just clicked: its jump may stop at the page bottom, where tracking would pick the last section
  const picked = useRef<string | undefined>(undefined);

  useEffect(() => {
    // measured straight in the scroll handler: a dozen or so rectangles are cheap, and it never lags a frame behind
    const update = () => {
      // the section being read is the last one whose top has reached the upper part of the window
      const line = Math.max(140, window.innerHeight * 0.3);
      let current: string | undefined = sections[0]?.id;
      for (const { id } of sections) {
        const element = document.getElementById(id);
        if (element && element.getBoundingClientRect().top <= line) current = id;
      }
      // at the very bottom the last short sections can never reach the line, so the last one wins,
      // unless the reader has just picked one of them and it is still on screen
      if (window.innerHeight + window.scrollY >= document.documentElement.scrollHeight - 2) {
        const chosen = picked.current ? document.getElementById(picked.current) : null;
        current =
          chosen && chosen.getBoundingClientRect().top < window.innerHeight
            ? picked.current
            : sections.at(-1)?.id;
      }
      setActive(current);
    };
    // the pick ends when the reader scrolls by hand (a click comes after its own pointerdown, so it picks
    // again), or when Back / Forward go somewhere else: then the browser's landing place is measured
    const release = () => {
      picked.current = undefined;
    };
    const navigated = () => {
      if (window.location.hash !== `#${picked.current}`) release();
      update();
    };
    const manual = ["wheel", "touchstart", "keydown", "pointerdown"] as const;
    const navigation = ["popstate", "hashchange"] as const;
    update();
    window.addEventListener("scroll", update, { passive: true });
    window.addEventListener("resize", update);
    manual.forEach((type) => window.addEventListener(type, release, { passive: true }));
    navigation.forEach((type) => window.addEventListener(type, navigated));
    return () => {
      window.removeEventListener("scroll", update);
      window.removeEventListener("resize", update);
      manual.forEach((type) => window.removeEventListener(type, release));
      navigation.forEach((type) => window.removeEventListener(type, navigated));
    };
  }, [sections]);

  // on a short window the rail scrolls on its own: keep the current entry inside it, without moving the page
  useEffect(() => {
    const box = rail.current;
    const link = box?.querySelector<HTMLElement>('a[aria-current="location"]');
    if (!box || !link || box.scrollHeight <= box.clientHeight) return;
    const top = link.getBoundingClientRect().top - box.getBoundingClientRect().top + box.scrollTop;
    if (top < box.scrollTop + 40) box.scrollTop = Math.max(0, top - 40);
    else if (top + link.offsetHeight > box.scrollTop + box.clientHeight - 40)
      box.scrollTop = top + link.offsetHeight - box.clientHeight + 40;
  }, [active]);

  return (
    <nav ref={rail} className="legal-rail" aria-label="On this page">
      <p className="legal-label">On this page</p>
      <ol>
        {sections.map(({ id, title }) => (
          <li key={id}>
            <a
              href={`#${id}`}
              aria-current={id === active ? "location" : undefined}
              onClick={() => {
                picked.current = id;
                setActive(id);
              }}
            >
              {title}
            </a>
          </li>
        ))}
      </ol>
    </nav>
  );
}
