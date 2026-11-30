import React from "react";
import { Img, staticFile } from "remotion";
import { CREAM, INK, Mascot, ORANGE } from "../lib";

export const SF = '-apple-system, "SF Pro Text", "SF Pro Display", system-ui, sans-serif';
export const W = 402;
export const H = 874;

export const StatusBar: React.FC<{ light?: boolean }> = ({ light }) => {
  const c = light ? "#fff" : "#000";
  return (
    <div style={{ position: "absolute", left: 0, top: 0, width: W, height: 54, zIndex: 90, fontFamily: SF, color: c }}>
      <div style={{ position: "absolute", left: 50, top: 19, fontSize: 17, fontWeight: 600, letterSpacing: -0.2 }}>9:41</div>
      <svg style={{ position: "absolute", right: 30, top: 22 }} width={78} height={13} viewBox="0 0 78 13">
        {[0, 1, 2, 3].map((i) => (
          <rect key={i} x={i * 5.2} y={9 - i * 2.6} width={3.4} height={3.4 + i * 2.6} rx={0.9} fill={c} />
        ))}
        <path d="M30 4.2a10 10 0 0 1 13.6 0l-1.5 1.6a7.8 7.8 0 0 0-10.6 0z M32.6 7a6.2 6.2 0 0 1 8.4 0l-1.5 1.6a4 4 0 0 0-5.4 0z M35.2 9.8a2.4 2.4 0 0 1 3.2 0L36.8 11.5z" fill={c} />
        <rect x={50} y={1.5} width={24} height={11} rx={3.2} fill="none" stroke={c} strokeOpacity={0.4} strokeWidth={1} />
        <rect x={52} y={3.5} width={20} height={7} rx={1.8} fill={c} />
        <path d="M75.5 5.2v3.6a1.9 1.9 0 0 0 0-3.6z" fill={c} fillOpacity={0.45} />
      </svg>
    </div>
  );
};

export const AppIcon: React.FC<{ name: string; size?: number }> = ({ name, size = 64 }) => (
  <div style={{ width: size, height: size, borderRadius: size * 0.225, overflow: "hidden", position: "relative" }}>
    <Img src={staticFile(`ios/${name}.png`)} style={{ position: "absolute", left: -size * 0.03, top: -size * 0.03, width: size * 1.06, height: size * 1.06 }} />
  </div>
);

export const HOME_ICONS = [
  { name: "cal", label: "Calendar" },
  { name: "photos", label: "Photos" },
  { name: "reminders", label: "Reminders" },
  { name: "news", label: "News" },
  { name: "maps", label: "Maps" },
  { name: "health", label: "Health" },
  { name: "wallet", label: "Wallet" },
  { name: "settings", label: "Settings" },
];
export const iconPos = (i: number) => ({ x: 31 + (i % 4) * 92.4, y: 74 + Math.floor(i / 4) * 102 });
export const SETTINGS_ICON = { x: iconPos(7).x + 32, y: iconPos(7).y + 32 };

export const Wallpaper: React.FC = () => (
  <div
    style={{
      position: "absolute",
      inset: 0,
      background: "linear-gradient(170deg, #E6DED3 0%, #CDBFB0 55%, #B3A291 100%)",
    }}
  />
);

export const HomeScreen: React.FC = () => (
  <div style={{ position: "absolute", inset: 0, fontFamily: SF }}>
    <Wallpaper />
    {HOME_ICONS.map((ic, i) => {
      const p = iconPos(i);
      return (
        <div key={ic.name} style={{ position: "absolute", left: p.x, top: p.y, width: 64, display: "flex", flexDirection: "column", alignItems: "center" }}>
          <AppIcon name={ic.name} />
          <div style={{ marginTop: 5, fontSize: 12, color: "#fff", textShadow: "0 1px 3px rgba(0,0,0,0.25)", whiteSpace: "nowrap" }}>{ic.label}</div>
        </div>
      );
    })}
    <div
      style={{
        position: "absolute",
        left: 10,
        right: 10,
        top: 772,
        height: 92,
        borderRadius: 38,
        background: "rgba(255,255,255,0.28)",
        border: "1px solid rgba(255,255,255,0.35)",
        display: "flex",
        justifyContent: "center",
        alignItems: "center",
        gap: 24,
      }}
    >
      <AppIcon name="safari" />
      <AppIcon name="messages" />
    </div>
    <div
      style={{
        position: "absolute",
        left: (W - 86) / 2,
        top: 730,
        width: 86,
        height: 28,
        borderRadius: 14,
        background: "rgba(255,255,255,0.25)",
        color: "#fff",
        fontSize: 13,
        display: "flex",
        alignItems: "center",
        justifyContent: "center",
        gap: 4,
      }}
    >
      <svg width={11} height={11} viewBox="0 0 11 11">
        <circle cx={4.6} cy={4.6} r={3.6} stroke="#fff" strokeWidth={1.5} fill="none" />
        <path d="M7.3 7.3 10 10" stroke="#fff" strokeWidth={1.6} strokeLinecap="round" />
      </svg>
      Search
    </div>
  </div>
);

/** The notification banner the shortcut raises: the app icon, "Claude" and "Ask about this". */
export const Banner: React.FC = () => (
  <div
    style={{
      position: "absolute",
      left: 9,
      width: W - 18,
      top: 0,
      height: 66,
      borderRadius: 26,
      background: "rgba(250,249,246,0.94)",
      boxShadow: "0 8px 24px rgba(0,0,0,0.14)",
      fontFamily: SF,
      display: "flex",
      alignItems: "center",
    }}
  >
    <div style={{ marginLeft: 14, width: 38, height: 38, borderRadius: 9, background: CREAM, display: "flex", alignItems: "center", justifyContent: "center", boxShadow: "0 0 0 0.5px rgba(0,0,0,0.08)" }}>
      <Mascot cell={2} blink={false} />
    </div>
    <div style={{ marginLeft: 11, lineHeight: 1.22 }}>
      <div style={{ fontSize: 15, fontWeight: 600, color: "#000" }}>Claude</div>
      <div style={{ fontSize: 15, color: "#000" }}>Ask about this</div>
    </div>
    <div style={{ position: "absolute", right: 16, top: 14, fontSize: 13, color: "rgba(60,60,67,0.6)" }}>now</div>
  </div>
);

export type Entry = { q: string; a: string; buttons: boolean };

/** The chat card: the character and field on top, then each question with its answer and buttons. */
export const Card: React.FC<{ field: string; entries: Entry[]; t: number; pressDoIt?: number }> = ({ field, entries, t, pressDoIt = 0 }) => (
  <div
    style={{
      position: "absolute",
      left: 16,
      width: W - 32,
      top: 0,
      borderRadius: 30,
      background: CREAM,
      boxShadow: "0 10px 30px rgba(0,0,0,0.16)",
      fontFamily: SF,
      paddingBottom: entries.length ? 14 : 0,
    }}
  >
    <div style={{ height: 62, display: "flex", alignItems: "center" }}>
      <div style={{ width: 62, display: "flex", justifyContent: "center" }}>
        <Mascot cell={2} t={t} />
      </div>
      <div
        style={{
          flex: 1,
          marginRight: 12,
          height: 36,
          borderRadius: 18,
          background: "#fff",
          display: "flex",
          alignItems: "center",
          paddingLeft: 14,
          fontSize: 16,
          color: field ? INK : "rgba(41,38,31,0.4)",
        }}
      >
        <span style={{ whiteSpace: "nowrap", overflow: "hidden" }}>{field || "Ask about this"}</span>
        <span style={{ width: 2, height: 20, background: ORANGE, marginLeft: field ? 1 : -1, order: field ? 1 : -1, marginRight: field ? 0 : 1, opacity: Math.floor(t * 2) % 2 === 0 ? 1 : 0 }} />
      </div>
    </div>
    {entries.map((e, i) => (
      <div key={i} style={{ padding: "6px 22px 0 22px" }}>
        <div style={{ fontSize: 13, fontWeight: 600, color: "rgba(41,38,31,0.55)" }}>{e.q}</div>
        {e.a && <div style={{ marginTop: 6, fontSize: 16.5, lineHeight: 1.3, color: INK, whiteSpace: "pre-line" }}>{e.a}</div>}
        {e.buttons && (
          <div style={{ marginTop: 9, display: "flex", gap: 22, fontSize: 13, fontWeight: 600, color: ORANGE }}>
            <span>Copy</span>
            <span style={{ opacity: 1 - 0.45 * pressDoIt }}>Do it</span>
          </div>
        )}
      </div>
    ))}
  </div>
);

const ROWS = [
  ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"],
  ["a", "s", "d", "f", "g", "h", "j", "k", "l"],
  ["z", "x", "c", "v", "b", "n", "m"],
];

/** The system keyboard, light. `down` is the key being pressed, if any. */
export const Keyboard: React.FC<{ down?: string }> = ({ down }) => {
  const key = (k: string, w = 33.5) => (
    <div
      key={k}
      style={{
        width: w,
        height: 44,
        borderRadius: 8,
        background: down === k ? "#d4d4d8" : "#fff",
        boxShadow: "0 1px 0 rgba(0,0,0,0.18)",
        display: "flex",
        alignItems: "center",
        justifyContent: "center",
        fontSize: 22,
        color: "#000",
        fontFamily: SF,
      }}
    >
      {k}
    </div>
  );
  return (
    <div style={{ position: "absolute", left: 0, bottom: 0, width: W, height: 290, background: "rgba(210,212,218,0.96)", paddingTop: 10 }}>
      {ROWS.map((r, i) => (
        <div key={i} style={{ display: "flex", justifyContent: "center", gap: 6, marginBottom: 11, paddingLeft: i === 2 ? 0 : 0 }}>
          {i === 2 && (
            <div style={{ width: 44, height: 44, borderRadius: 8, background: "#aeb1b8", marginRight: 8, display: "flex", alignItems: "center", justifyContent: "center" }}>
              <svg width={20} height={20} viewBox="0 0 20 20"><path d="M10 3 3 10.5h4V17h6v-6.5h4z" fill="none" stroke="#000" strokeWidth={1.5} strokeLinejoin="round" /></svg>
            </div>
          )}
          {r.map((k) => key(k))}
          {i === 2 && (
            <div style={{ width: 44, height: 44, borderRadius: 8, background: "#aeb1b8", marginLeft: 8, display: "flex", alignItems: "center", justifyContent: "center" }}>
              <svg width={24} height={18} viewBox="0 0 24 18"><path d="M8 2h13a1.5 1.5 0 0 1 1.5 1.5v11A1.5 1.5 0 0 1 21 16H8L1.5 9z" fill="none" stroke="#000" strokeWidth={1.5} strokeLinejoin="round" /><path d="M11 6l6 6M17 6l-6 6" stroke="#000" strokeWidth={1.5} strokeLinecap="round" /></svg>
            </div>
          )}
        </div>
      ))}
      <div style={{ display: "flex", justifyContent: "center", gap: 6 }}>
        <div style={{ width: 90, height: 44, borderRadius: 8, background: "#aeb1b8", display: "flex", alignItems: "center", justifyContent: "center", fontSize: 16, fontFamily: SF }}>123</div>
        <div style={{ width: 190, height: 44, borderRadius: 8, background: down === " " ? "#d4d4d8" : "#fff", boxShadow: "0 1px 0 rgba(0,0,0,0.18)", display: "flex", alignItems: "center", justifyContent: "center", fontSize: 16, fontFamily: SF }}>space</div>
        <div style={{ width: 90, height: 44, borderRadius: 8, background: down === "\n" ? "#0a63d8" : "#007aff", display: "flex", alignItems: "center", justifyContent: "center", fontSize: 16, color: "#fff", fontFamily: SF }}>send</div>
      </div>
    </div>
  );
};
