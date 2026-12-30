"use client";

import { useEffect, useRef } from "react";

// Waveform's thermal ramp, copied from the app's flow_surface.frag.
const STOPS: [number, number[]][] = [
  [0, [6, 18, 86]],
  [0.2, [10, 62, 224]],
  [0.38, [0, 184, 255]],
  [0.54, [118, 245, 92]],
  [0.68, [255, 212, 10]],
  [0.82, [255, 102, 4]],
  [1, [255, 28, 8]],
];
const SHADES = 40;
const COLORS = Array.from({ length: SHADES }, (_, i) => {
  const t = i / (SHADES - 1);
  const k = Math.max(1, STOPS.findIndex(([at]) => at >= t));
  const [a, from] = STOPS[k - 1];
  const [b, to] = STOPS[k];
  const m = (t - a) / (b - a);
  return `rgb(${from.map((c, j) => Math.round(c + (to[j] - c) * m)).join(" ")})`;
});

type Variant = "rise" | "fall" | "blob" | "text";

/* Heat at a point: u runs across in units of the height, y from 0 (top) to 1 (bottom). */
function heat(variant: Variant, u: number, y: number, t: number, aspect: number) {
  if (variant === "blob") {
    const spot = (cx: number, cy: number, r: number) => Math.exp(-((u - cx * aspect) ** 2 / (r * 2.4) + (y - cy) ** 2 / r));
    return (
      spot(0.12 + 0.05 * Math.sin(t * 0.4), 0.16 + 0.06 * Math.cos(t * 0.5), 0.09) +
      0.8 * spot(0.9 + 0.04 * Math.cos(t * 0.35), 0.86 + 0.05 * Math.sin(t * 0.45), 0.08)
    );
  }
  if (variant === "text") return 0.56 + 0.3 * Math.sin(u * 1.5 - t * 0.5 + y * 1.8) + 0.16 * Math.sin(u * 3.7 + t * 0.35 - y * 3);
  const crest = 0.62 + 0.16 * Math.sin(u * 2.1 + t * 0.25) + 0.1 * Math.sin(u * 4.7 - t * 0.2) + 0.05 * Math.sin(u * 9.3 + t * 0.35);
  const depth = variant === "rise" ? y : 1 - y;
  return (depth - 1 + crest) / crest;
}

/* The app's dotted heat map, drawn on a canvas that fills its parent. Decorative. */
export function FlowSurface({ variant, text, cell = 10, className = "" }: { variant: Variant; text?: string; cell?: number; className?: string }) {
  const ref = useRef<HTMLCanvasElement>(null);

  useEffect(() => {
    const canvas = ref.current;
    const ctx = canvas?.getContext("2d");
    if (!canvas || !ctx) return;
    const still = matchMedia("(prefers-reduced-motion: reduce)").matches;
    let cols = 0;
    let rows = 0;
    let mask: Uint8ClampedArray | null = null;
    let raf = 0;
    let last = 0;

    const draw = (now: number) => {
      const t = now / 1000;
      const aspect = cols / rows;
      const shades = COLORS.map(() => new Path2D());
      for (let r = 0; r < rows; r++) {
        for (let c = 0; c < cols; c++) {
          if (mask && mask[(r * cols + c) * 4 + 3] < 110) continue;
          const v = Math.min(1, heat(variant, (c / cols) * aspect, r / rows, t, aspect));
          if (v < 0.04) continue;
          const radius = cell * 0.44 * Math.min(1, 0.25 + v * 1.3);
          const x = (c + 0.5) * cell;
          const y = (r + 0.5) * cell;
          const path = shades[Math.floor(v * (SHADES - 1))];
          path.moveTo(x + radius, y);
          path.arc(x, y, radius, 0, Math.PI * 2);
        }
      }
      ctx.clearRect(0, 0, canvas.width, canvas.height);
      shades.forEach((path, i) => {
        ctx.fillStyle = COLORS[i];
        ctx.fill(path);
      });
    };

    const resize = () => {
      const { clientWidth: w, clientHeight: h } = canvas;
      if (!w || !h) return;
      const dpr = Math.min(2, devicePixelRatio);
      canvas.width = w * dpr;
      canvas.height = h * dpr;
      ctx.scale(dpr, dpr);
      cols = Math.ceil(w / cell);
      rows = Math.ceil(h / cell);
      if (text) {
        // One pixel per dot: the letters are drawn tiny, then read back as a stencil.
        const stencil = new OffscreenCanvas(cols, rows).getContext("2d")!;
        const font = (size: number) => `800 ${size}px ${getComputedStyle(canvas).fontFamily}`;
        stencil.font = font(100);
        const m = stencil.measureText(text);
        const size = Math.min((100 * cols) / m.width, (100 * rows) / (m.actualBoundingBoxAscent + m.actualBoundingBoxDescent));
        stencil.font = font(size);
        stencil.textAlign = "center";
        stencil.fillText(text, cols / 2, (rows + (m.actualBoundingBoxAscent * size) / 100) / 2);
        mask = stencil.getImageData(0, 0, cols, rows).data;
      }
      draw(still ? 4000 : performance.now());
    };

    const loop = (now: number) => {
      raf = requestAnimationFrame(loop);
      if (now - last < 45) return;
      last = now;
      draw(now);
    };

    const size = new ResizeObserver(resize);
    size.observe(canvas);
    if (text) document.fonts.ready.then(resize);
    const seen = new IntersectionObserver(([e]) => {
      cancelAnimationFrame(raf);
      if (e.isIntersecting && !still) raf = requestAnimationFrame(loop);
    });
    seen.observe(canvas);

    return () => {
      cancelAnimationFrame(raf);
      size.disconnect();
      seen.disconnect();
    };
  }, [variant, text, cell]);

  return <canvas ref={ref} aria-hidden="true" className={`pointer-events-none absolute inset-0 size-full ${className}`} />;
}
