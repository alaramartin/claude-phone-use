import React from "react";
import { Easing, interpolate } from "remotion";

export const FPS = 30;

/** How much slower than the scripted timings the videos play. */
export const SLOW = 1.5;

/** 0 to 1 over [a, b] seconds, eased in and out. */
export const ramp = (t: number, a: number, b: number, easing = Easing.bezier(0.4, 0, 0.2, 1)) =>
  interpolate(t, [a, b], [0, 1], { extrapolateLeft: "clamp", extrapolateRight: "clamp", easing });

/** iOS-like spring: quick, no visible overshoot. */
export const settle = (t: number, a: number, dur = 0.45) => ramp(t, a, a + dur, Easing.bezier(0.2, 0.9, 0.25, 1));

export const mix = (a: number, b: number, p: number) => a + (b - a) * p;

/** How many characters of `text` show at time t when typed from `start` at `cps`. */
export const typed = (text: string, t: number, start: number, cps: number) =>
  text.slice(0, Math.max(0, Math.min(text.length, Math.floor((t - start) * cps))));

export const ORANGE = "#D97757";
export const INK = "#29261F";
export const CREAM = "#FAF9F5";

/** The character from App/Character/Mascot.swift: a 14 x 9 grid with a 10-cell body, arms, legs and eyes. */
export const Mascot: React.FC<{ cell: number; t?: number; walking?: boolean; armUp?: boolean; blink?: boolean; color?: string }> = ({
  cell,
  t = 0,
  walking = false,
  armUp = false,
  blink,
  color = ORANGE,
}) => {
  const beat = Math.floor(t / 0.2);
  const blinking = blink ?? t % 3.7 < 0.15;
  const rects: { x: number; y: number; w: number; h: number; c: string }[] = [];
  const add = (x: number, y: number, w: number, h: number, c = color) => rects.push({ x, y, w, h, c });
  add(2, 0, 10, 7);
  add(0, 3, 2, 2);
  add(12, armUp ? 1 : 3, 2, 2);
  [2, 4, 9, 11].forEach((col, i) => {
    const lifted = walking && i % 2 === beat % 2;
    add(col, 7, 1, lifted ? 1 : 2);
  });
  [4, 9].forEach((col) => (blinking ? add(col, 2.4, 1, 0.25, "#1A1714") : add(col, 2, 1, 1, "#1A1714")));
  return (
    <svg width={14 * cell} height={9 * cell} viewBox="0 0 14 9" shapeRendering="crispEdges" style={{ display: "block", overflow: "visible" }}>
      {rects.map((r, i) => (
        <rect key={i} x={r.x} y={r.y} width={r.w} height={r.h} fill={r.c} />
      ))}
    </svg>
  );
};

/** A fingertip: a soft grey dot where a person's tap or drag lands. */
export const Touch: React.FC<{ x: number; y: number; on: number; size?: number }> = ({ x, y, on, size = 44 }) =>
  on <= 0.001 ? null : (
    <div
      style={{
        position: "absolute",
        left: x - size / 2,
        top: y - size / 2,
        width: size,
        height: size,
        borderRadius: size,
        background: "rgba(40,38,34,0.22)",
        border: "1.5px solid rgba(255,255,255,0.7)",
        opacity: on,
        transform: `scale(${0.85 + 0.15 * on})`,
        pointerEvents: "none",
      }}
    />
  );

/** Claude's tap: an orange dot with a ring that spreads out from it. `since` is seconds since the tap. */
export const ClaudeTap: React.FC<{ x: number; y: number; since: number; size?: number }> = ({ x, y, since, size = 40 }) => {
  if (since < -0.1 || since > 0.4) return null;
  const on = since < 0 ? 1 + since / 0.1 : 1 - Math.max(0, since - 0.15) / 0.25;
  const ring = Math.max(0, Math.min(1, since / 0.35));
  return (
    <>
      <div
        style={{
          position: "absolute",
          left: x - size / 2,
          top: y - size / 2,
          width: size,
          height: size,
          borderRadius: size,
          background: "rgba(217,119,87,0.42)",
          border: "1.5px solid rgba(217,119,87,0.9)",
          opacity: on,
          pointerEvents: "none",
        }}
      />
      <div
        style={{
          position: "absolute",
          left: x - size / 2,
          top: y - size / 2,
          width: size,
          height: size,
          borderRadius: size,
          border: "2px solid rgba(217,119,87,0.8)",
          opacity: (1 - ring) * on,
          transform: `scale(${1 + ring * 0.9})`,
          pointerEvents: "none",
        }}
      />
    </>
  );
};

/** How strongly Claude is in control at time t, from 0 to 1, for windows of [start, end] seconds. */
export const inControl = (t: number, windows: [number, number][]) =>
  Math.max(0, ...windows.map(([a, b]) => ramp(t, a, a + 0.2) * (1 - ramp(t, b, b + 0.25))));
