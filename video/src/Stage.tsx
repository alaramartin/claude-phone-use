import React from "react";
import { Sequence, staticFile, useVideoConfig } from "remotion";
import { Audio } from "@remotion/media";
import { CREAM, INK, Mascot, ramp } from "./lib";

export type Look = "paper" | "dark" | "clay";

export const LOOKS: Record<Look, { bg: string; dark: boolean }> = {
  paper: { bg: "radial-gradient(90% 90% at 50% 45%, #F5F3EC 0%, #ECE9E0 100%)", dark: false },
  dark: { bg: "radial-gradient(90% 90% at 50% 45%, #2C2B28 0%, #1F1E1C 100%)", dark: true },
  clay: { bg: "radial-gradient(90% 90% at 50% 45%, #C9866A 0%, #B87458 100%)", dark: true },
};

/** The ground and the phone, centred and scaled to sit comfortably in a 1920 x 1080 frame. */
export const Stage: React.FC<{ look: Look; scale?: number; children: React.ReactNode }> = ({ look, scale = 1.04, children }) => (
  <div style={{ position: "absolute", inset: 0, background: LOOKS[look].bg, display: "flex", alignItems: "center", justifyContent: "center" }}>
    <div style={{ transform: `scale(${scale})` }}>{children}</div>
  </div>
);

/** The last beat: the phone's screen turns cream and shows the character over "Claude Phone". */
export const Outro: React.FC<{ t: number; start: number; font: string; w: number; h: number }> = ({ t, start, font, w, h }) => {
  const p = ramp(t, start, start + 0.5);
  if (p <= 0) return null;
  const rise = ramp(t, start + 0.15, start + 0.75);
  const local = t - start;
  const wave = local > 0.9 && local < 2.0 && Math.floor((local - 0.9) / 0.25) % 2 === 0;
  return (
    <div style={{ position: "absolute", inset: 0, background: CREAM, opacity: p, zIndex: 95, display: "flex", flexDirection: "column", alignItems: "center", justifyContent: "center", width: w, height: h }}>
      <div style={{ opacity: rise, transform: `translateY(${(1 - rise) * 14}px)`, display: "flex", flexDirection: "column", alignItems: "center" }}>
        <Mascot cell={8} t={local + 1} armUp={wave} />
        <div style={{ marginTop: 30, fontFamily: font, fontSize: 34, fontWeight: 600, letterSpacing: -0.6, color: INK }}>Claude Phone</div>
      </div>
    </div>
  );
};

export type Cue = { t: number; src: "key" | "tap" | "ding"; vol?: number };

const FILES = { key: "sfx/key.wav", tap: "sfx/mouse-click.wav", ding: "sfx/ding.wav" };
const VOL = { key: 0.16, tap: 0.3, ding: 0.32 };

export const Sounds: React.FC<{ cues: Cue[] }> = ({ cues }) => {
  const { fps } = useVideoConfig();
  return (
    <>
      {cues.map((c, i) => (
        <Sequence key={i} from={Math.round(c.t * fps)} durationInFrames={Math.round(1.6 * fps)} layout="none">
          <Audio src={staticFile(FILES[c.src])} volume={c.vol ?? VOL[c.src]} />
        </Sequence>
      ))}
    </>
  );
};

/** One key tick per character typed from `start` at `cps`. */
export const keyCues = (text: string, start: number, cps: number): Cue[] =>
  Array.from(text).map((_, i) => ({ t: start + (i + 1) / cps, src: "key" as const }));
