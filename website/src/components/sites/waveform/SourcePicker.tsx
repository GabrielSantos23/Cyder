"use client";

import { useEffect, useState } from "react";
import { FolderOpen } from "lucide-react";
import { BrandIcon, type Brand } from "./BrandIcon";

const sources: { name: string; brand?: Brand; color: string; note: string }[] = [
  { name: "YouTube Music", brand: "youtubemusic", color: "#ff3b3b", note: "Search songs and artists, with no account needed." },
  { name: "SoundCloud", brand: "soundcloud", color: "#ff7a2f", note: "Find remixes, sets and uploads from independent artists." },
  { name: "Spotify", brand: "spotify", color: "#1ed760", note: "Your playlists, likes and mixes, played through your Premium account." },
  { name: "Bandcamp", brand: "bandcamp", color: "#4cc3d9", note: "Listen to the artists and labels who sell there directly." },
  { name: "Your files", color: "#ffd40a", note: "Play the music already saved on your PC." },
];
const n = sources.length;
const offsetOf = (i: number, active: number) => ((i - active + n + 2) % n) - 2;

/* A row of sources that slides the chosen one into the brackets. Plays one lap, then waits. */
export function SourcePicker() {
  const [{ active, prev }, setPos] = useState({ active: 0, prev: 0 });
  const [steps, setSteps] = useState(n);

  useEffect(() => {
    if (!steps || matchMedia("(prefers-reduced-motion: reduce)").matches) return;
    const id = setTimeout(() => {
      setPos((p) => ({ active: (p.active + 1) % n, prev: p.active }));
      setSteps(steps - 1);
    }, 2400);
    return () => clearTimeout(id);
  }, [steps]);

  const pick = (i: number) => {
    setSteps(0);
    setPos((p) => (p.active === i ? p : { active: i, prev: p.active }));
  };

  return (
    <div className="mt-14 text-center">
      <div role="group" aria-label="Choose a music source" className="relative h-36 overflow-clip [--step:7.5rem] sm:[--step:12rem]">
        <span aria-hidden="true" className="absolute top-1/2 left-1/2 size-36 -translate-1/2 *:absolute *:size-3.5 *:border-ember">
          <i className="top-0 left-0 border-t-2 border-l-2" />
          <i className="top-0 right-0 border-t-2 border-r-2" />
          <i className="bottom-0 left-0 border-b-2 border-l-2" />
          <i className="right-0 bottom-0 border-r-2 border-b-2" />
        </span>
        {sources.map((s, i) => {
          const offset = offsetOf(i, active);
          // An item that wraps to the other end jumps there, so it never crosses the middle.
          const wraps = Math.abs(offset - offsetOf(i, prev)) > 2;
          return (
            <button
              key={s.name}
              type="button"
              aria-pressed={offset === 0}
              onClick={() => pick(i)}
              onFocus={() => pick(i)}
              className={`absolute top-1/2 left-1/2 flex h-28 w-28 cursor-pointer flex-col items-center justify-center gap-3 rounded-xl text-sm font-medium text-white ${wraps ? "" : "transition-[transform,opacity] duration-500 ease-out"}`}
              style={{
                transform: `translate(calc(-50% + var(--step) * ${offset}), -50%) scale(${offset ? 0.85 : 1})`,
                opacity: [1, 0.7, 0.45][Math.abs(offset)],
              }}
            >
              <span style={{ color: s.color }}>
                {s.brand ? <BrandIcon name={s.brand} className="size-10" /> : <FolderOpen className="size-10" aria-hidden="true" />}
              </span>
              <span className="whitespace-nowrap">{s.name}</span>
            </button>
          );
        })}
      </div>
      <p className="mx-auto mt-6 min-h-14 max-w-md text-lg text-soft">{sources[active].note}</p>
    </div>
  );
}
