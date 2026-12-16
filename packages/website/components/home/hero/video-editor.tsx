import { type CSSProperties, type Ref, useImperativeHandle, useState } from "react";

export type EditPhase = "original" | "selected" | "cut" | "playing" | "done";
export type VideoPlayback = { seek: (progress: number) => void };

const clips = ["Coast", "City", "Peaks"];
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
  open,
  phase,
  command,
  playback,
  removed,
}: {
  ref: Ref<VideoPlayback>;
  open: boolean;
  phase: EditPhase;
  command: string;
  playback?: number;
  removed?: number;
}) {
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
  const shot = selected ? "City" : position >= clipFrames ? "Peaks" : "Coast";
  const progress = (position - (shot === "Peaks" ? clipFrames : 0)) / clipFrames;
  const zoom = selected ? 1 : shot === "Peaks" ? 1.1 - progress * 0.1 : 1 + progress * 0.1;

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
          <b>Sea to Sky</b>
          <svg viewBox="0 0 24 24">
            <path d="M12 15V2m-5 5 5-5 5 5M7 10H4v11h16V10h-3" />
          </svg>
        </div>
        <div className="vh-editor-workspace">
          <div className="vh-editor-media">
            <b>Project media</b>
            {clips.map((name) => (
              <div key={name} data-current={name === shot || undefined}>
                <i data-clip={name.toLowerCase()} />
                <span>
                  {name}
                  <small>00:02</small>
                </span>
              </div>
            ))}
          </div>
          <div className="vh-editor-viewer">
            <div data-clip={shot.toLowerCase()} style={{ transform: `scale(${zoom})` }} />
          </div>
          <div className="vh-editor-inspector">
            <b>Video</b>
            <span>{shot}.mov</span>
            <hr />
            <b>Transform</b>
            <div>
              Scale <span>{Math.round(100 * zoom)}%</span>
            </div>
            <div>
              Rotation <span>0°</span>
            </div>
            <hr />
            <div>
              Opacity <span>100%</span>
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
            Delete
          </div>
        </div>
        <div className="vh-editor-timeline">
          <div className="vh-editor-ruler">
            {[0, 1, 2, 3, 4, 5, 6].map((second) => (
              <span key={second}>00:0{second}</span>
            ))}
          </div>
          <div className="vh-editor-film">
            {clips.map((name) => (
              <div className="vh-editor-clip" key={name} data-clip={name.toLowerCase()}>
                <b>{name}</b>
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
