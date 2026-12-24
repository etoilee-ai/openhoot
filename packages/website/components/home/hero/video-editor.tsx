import { type CSSProperties, type Ref, useImperativeHandle, useState } from "react";
import type { Lang } from "../../site/site-shell";

export type EditPhase = "original" | "selected" | "cut" | "playing" | "done";
export type VideoPlayback = { seek: (progress: number) => void };

const clips = ["coast", "city", "peaks"] as const;
const copy = {
  en: {
    title: "Sea to Sky",
    media: "Project media",
    clips: { coast: "Coast", city: "City", peaks: "Peaks" },
    video: "Video",
    transform: "Transform",
    scale: "Scale",
    rotation: "Rotation",
    opacity: "Opacity",
    remove: "Delete",
  },
  zh: {
    title: "从海岸到云端",
    media: "项目素材",
    clips: { coast: "海岸", city: "城市", peaks: "山峰" },
    video: "视频",
    transform: "变换",
    scale: "缩放",
    rotation: "旋转",
    opacity: "不透明度",
    remove: "删除",
  },
  ja: {
    title: "海から空へ",
    media: "プロジェクト素材",
    clips: { coast: "海岸", city: "街", peaks: "山頂" },
    video: "ビデオ",
    transform: "変形",
    scale: "拡大縮小",
    rotation: "回転",
    opacity: "不透明度",
    remove: "削除",
  },
};
const fps = 25;
const clipFrames = 2 * fps;
const waveform = Array.from({ length: 240 }, (_, n) => {
  const height = Math.round(2 + Math.abs(Math.sin(n * 4.2) * Math.cos(n * 0.18)) * 16);
  return `M${n * 4 + 2} ${20 - height}v${height * 2}`;
}).join("");

function timecode(frame: number) {
  return `00:0${Math.floor(frame / fps)}:${String(frame % fps).padStart(2, "0")}`;
}

/** The same clock drives the viewer, timecode and playhead. Only the editor re-renders during playback. */
export function VideoEditor({
  ref,
  lang,
  open,
  phase,
  command,
  playback,
  removed,
}: {
  ref: Ref<VideoPlayback>;
  lang: Lang;
  open: boolean;
  phase: EditPhase;
  command: string;
  playback?: number;
  removed?: number;
}) {
  const c = copy[lang];
  const [frame, setFrame] = useState(0);
  useImperativeHandle(
    ref,
    () => ({
      seek: (progress) => setFrame(Math.round(progress * clipFrames * 2)),
    }),
    [],
  );
  const selected = phase === "selected";
  const trimmed = phase !== "original" && !selected;
  const playing = phase === "playing";
  const duration = (trimmed ? 2 : 3) * clipFrames;
  const current = playback === undefined ? frame : Math.round(playback * duration);
  const position = selected
    ? clipFrames * 1.5
    : phase === "done"
      ? duration
      : playing
        ? current
        : 0;
  const shot = selected ? "city" : position >= clipFrames ? "peaks" : "coast";
  const progress = (position - (shot === "peaks" ? clipFrames : 0)) / clipFrames;
  const zoom = selected ? 1 : shot === "peaks" ? 1.1 - progress * 0.1 : 1 + progress * 0.1;

  return (
    <>
      <div
        className="vh-win vh-editor"
        data-open={open || undefined}
        data-phase={phase}
        style={removed === undefined ? undefined : ({ "--removed": removed } as CSSProperties)}
        data-cut={trimmed || undefined}
      >
        <div className="vh-editor-bar">
          <div className="vh-lights">
            <i />
            <i />
            <i />
          </div>
          <b>{c.title}</b>
          <svg viewBox="0 0 24 24">
            <path d="M12 15V2m-5 5 5-5 5 5M7 10H4v11h16V10h-3" />
          </svg>
        </div>
        <div className="vh-editor-workspace">
          <div className="vh-editor-media">
            <b>{c.media}</b>
            {clips.map((id) => (
              <div key={id} data-current={id === shot || undefined}>
                <i data-clip={id} />
                <span>
                  {c.clips[id]}
                  <small>00:02</small>
                </span>
              </div>
            ))}
          </div>
          <div className="vh-editor-viewer">
            <div data-clip={shot} style={{ transform: `scale(${zoom})` }} />
          </div>
          <div className="vh-editor-inspector">
            <b>{c.video}</b>
            <span>{c.clips[shot]}.mov</span>
            <hr />
            <b>{c.transform}</b>
            <div>
              {c.scale} <span>{Math.round(100 * zoom)}%</span>
            </div>
            <div>
              {c.rotation} <span>0°</span>
            </div>
            <hr />
            <div>
              {c.opacity} <span>100%</span>
            </div>
          </div>
        </div>
        <div className="vh-editor-controls">
          <div className="vh-editor-clock">
            {timecode(position)} <span>/ {timecode(duration)}</span>
          </div>
          <svg viewBox="0 0 24 24">
            <path d="M6 5v14m13-14L9 12l10 7Z" />
          </svg>
          <div className="vh-editor-play">
            <svg viewBox="0 0 24 24">
              <path d={playing ? "M6 4h4v16H6zM14 4h4v16h-4z" : "M6 3v18l15-9Z"} />
            </svg>
          </div>
          <svg viewBox="0 0 24 24">
            <path d="M18 5v14M5 5l10 7-10 7Z" />
          </svg>
          <div className="vh-editor-delete">
            <svg viewBox="0 0 24 24">
              <path d="M3 6h18M9 6V3h6v3M6 6l1 15h10l1-15M10 10v7m4-7v7" />
            </svg>
            {c.remove}
          </div>
        </div>
        <div className="vh-editor-timeline">
          <div className="vh-editor-ruler">
            {[0, 1, 2, 3, 4, 5, 6].map((second) => (
              <span key={second}>00:0{second}</span>
            ))}
          </div>
          <div className="vh-editor-film">
            {clips.map((id) => (
              <div className="vh-editor-clip" key={id} data-clip={id}>
                <b>{c.clips[id]}</b>
              </div>
            ))}
          </div>
          <div className="vh-editor-audio">
            <svg viewBox="0 0 960 40" preserveAspectRatio="none">
              <path d={waveform} />
            </svg>
          </div>
          <div
            className="vh-editor-head"
            style={{ left: `${(position / (3 * clipFrames)) * 100}%` }}
          />
        </div>
      </div>
      <div
        className="vh-editor-command"
        data-visible={(open && (selected || phase === "cut" || playing)) || undefined}
      >
        <svg viewBox="0 0 20 20">
          <path d="M2 9v2m4-6v10m4-13v16m4-12v8m4-6v4" />
        </svg>
        {command}
      </div>
    </>
  );
}
