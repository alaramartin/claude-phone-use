import React from "react";
import { Mascot } from "../lib";
import { SF, W } from "./Parts";

const GLASS = "rgba(255,255,255,0.18)";
const C = 68;
const COLS = [28, 120.7, 213.3];
const ROW1 = 118;

const Circle: React.FC<{ x: number; y: number; on?: string; children: React.ReactNode; size?: number }> = ({ x, y, on, children, size = 52 }) => (
  <div
    style={{
      position: "absolute",
      left: x,
      top: y,
      width: size,
      height: size,
      borderRadius: size / 2,
      background: on ?? "rgba(255,255,255,0.22)",
      display: "flex",
      alignItems: "center",
      justifyContent: "center",
    }}
  >
    {children}
  </div>
);

const stroke = { stroke: "#fff", strokeWidth: 2, fill: "none", strokeLinecap: "round" as const, strokeLinejoin: "round" as const };

/** Where the Ask Claude control sits, for the fingertip. */
export const ASK_CONTROL = { x: COLS[2] + 80, y: ROW1 + 270 + C / 2 };

/** Control Center with a few modules and the Ask Claude shortcut control. `pressed` darkens that control. */
export const ControlCenter: React.FC<{ pressed?: number }> = ({ pressed = 0 }) => (
  <div style={{ position: "absolute", inset: 0, fontFamily: SF }}>
    {/* Connectivity */}
    <div style={{ position: "absolute", left: COLS[0], top: ROW1, width: 160, height: 160, borderRadius: 34, background: GLASS }}>
      <Circle x={18} y={18}>
        <svg width={24} height={24} viewBox="0 0 24 24">
          <path d="M21 15.5v-1.8l-7.5-4.6V4.2a1.5 1.5 0 0 0-3 0v4.9L3 13.7v1.8l7.5-2.3v4.6l-2 1.5V21l3.5-1 3.5 1v-1.7l-2-1.5v-4.6z" fill="#fff" />
        </svg>
      </Circle>
      <Circle x={90} y={18} on="#34C759">
        <svg width={24} height={24} viewBox="0 0 24 24">
          <circle cx={12} cy={9} r={1.8} fill="#fff" />
          <path d="M12 11v9M7.6 4.8a6.3 6.3 0 0 0 0 8.4M16.4 4.8a6.3 6.3 0 0 1 0 8.4" {...stroke} />
        </svg>
      </Circle>
      <Circle x={18} y={90} on="#0A84FF">
        <svg width={24} height={24} viewBox="0 0 24 24">
          <path d="M4 10a11.3 11.3 0 0 1 16 0" {...stroke} />
          <path d="M7.4 13.4a6.5 6.5 0 0 1 9.2 0" {...stroke} />
          <circle cx={12} cy={17.4} r={1.8} fill="#fff" />
        </svg>
      </Circle>
      <Circle x={90} y={90} on="#0A84FF">
        <svg width={24} height={24} viewBox="0 0 24 24">
          <path d="M7.5 8l9 8-4.5 4V4l4.5 4-9 8" {...stroke} />
        </svg>
      </Circle>
    </div>
    {/* Now Playing */}
    <div style={{ position: "absolute", left: COLS[2] + 1, top: ROW1, width: 160, height: 160, borderRadius: 34, background: GLASS }}>
      <div style={{ position: "absolute", left: 18, top: 18, fontSize: 15, fontWeight: 600, color: "rgba(255,255,255,0.9)" }}>Not Playing</div>
      <svg style={{ position: "absolute", left: 30, top: 110 }} width={100} height={26} viewBox="0 0 100 26">
        <path d="M18 5l-10 8 10 8zM28 5l-10 8 10 8z" fill="rgba(255,255,255,0.5)" />
        <path d="M44 4v18l15-9z" fill="#fff" />
        <path d="M72 5l10 8-10 8zM82 5l10 8-10 8z" fill="rgba(255,255,255,0.5)" />
      </svg>
    </div>
    {/* Focus */}
    <div style={{ position: "absolute", left: COLS[2] + 1, top: ROW1 + 182, width: 160, height: C, borderRadius: C / 2, background: GLASS, display: "flex", alignItems: "center" }}>
      <Circle x={8} y={8}>
        <svg width={22} height={22} viewBox="0 0 24 24">
          <path d="M15.5 3.5A8.5 8.5 0 1 0 20.5 15a7 7 0 0 1-5-11.5z" fill="#fff" />
        </svg>
      </Circle>
      <div style={{ position: "absolute", left: 70, fontSize: 15, fontWeight: 600, color: "#fff" }}>Focus</div>
    </div>
    {/* Sliders */}
    {[COLS[0], COLS[1]].map((x, i) => (
      <div key={x} style={{ position: "absolute", left: x + (i ? 0 : 0), top: ROW1 + 182, width: C, height: 156, borderRadius: 34, background: GLASS, overflow: "hidden" }}>
        <div style={{ position: "absolute", left: 0, right: 0, bottom: 0, height: i ? 70 : 104, background: "rgba(255,255,255,0.92)" }} />
        <svg style={{ position: "absolute", left: 22, bottom: 16 }} width={24} height={24} viewBox="0 0 24 24">
          {i ? (
            <path d="M4 9.5h3.5L12 5.5v13l-4.5-4H4zM15.5 9a4 4 0 0 1 0 6" stroke="#8E8E93" strokeWidth={1.8} fill="#8E8E93" strokeLinejoin="round" />
          ) : (
            <g>
              <circle cx={12} cy={12} r={3.6} fill="#8E8E93" />
              {Array.from({ length: 8 }).map((_, k) => {
                const a = (k * Math.PI) / 4;
                return <path key={k} d={`M${12 + Math.cos(a) * 6.3} ${12 + Math.sin(a) * 6.3}L${12 + Math.cos(a) * 8.4} ${12 + Math.sin(a) * 8.4}`} stroke="#8E8E93" strokeWidth={1.8} strokeLinecap="round" />;
              })}
            </g>
          )}
        </svg>
      </div>
    ))}
    {/* Ask Claude: a shortcut control */}
    <div
      style={{
        position: "absolute",
        left: COLS[2] + 1,
        top: ROW1 + 270,
        width: 160,
        height: C,
        borderRadius: C / 2,
        background: pressed > 0 ? `rgba(255,255,255,${0.18 + 0.2 * pressed})` : GLASS,
        transform: `scale(${1 - 0.04 * pressed})`,
        display: "flex",
        alignItems: "center",
      }}
    >
      <div style={{ position: "absolute", left: 8, top: 8, width: 52, height: 52, borderRadius: 26, background: "rgba(255,255,255,0.22)", display: "flex", alignItems: "center", justifyContent: "center" }}>
        <svg width={24} height={24} viewBox="0 0 24 24">
          <path d="M12 2.8 20.2 8 12 13.2 3.8 8z" fill="#fff" />
          <path d="M5.6 11.3 3.8 12.5 12 17.7l8.2-5.2-1.8-1.2L12 15.4z" fill="#fff" fillOpacity={0.75} />
          <path d="M5.6 15.8 3.8 17 12 22.2l8.2-5.2-1.8-1.2L12 19.9z" fill="#fff" fillOpacity={0.5} />
        </svg>
      </div>
      <div style={{ position: "absolute", left: 70, fontSize: 15, fontWeight: 600, color: "#fff", lineHeight: 1.15 }}>Ask Claude</div>
    </div>
    <div style={{ position: "absolute", left: (W - 40) / 2, top: 64, width: 40, height: 5, borderRadius: 3, background: "rgba(255,255,255,0)" }} />
  </div>
);
