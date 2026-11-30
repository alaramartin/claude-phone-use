import React from "react";
import { SF, W, H } from "./Parts";

const BG = "#F2F2F7";
const LABEL = "#000";
const SECONDARY = "rgba(60,60,67,0.6)";
const SEP = "rgba(60,60,67,0.18)";

const Glyph: React.FC<{ kind: string }> = ({ kind }) => {
  const s = { stroke: "#fff", strokeWidth: 1.9, fill: "none", strokeLinecap: "round" as const, strokeLinejoin: "round" as const };
  switch (kind) {
    case "wifi":
      return (
        <g>
          <path d="M5 10.5a10 10 0 0 1 14 0" {...s} />
          <path d="M8 13.6a5.6 5.6 0 0 1 8 0" {...s} />
          <circle cx={12} cy={17} r={1.6} fill="#fff" />
        </g>
      );
    case "bt":
      return <path d="M8 8.5l8 7-4 3.5V5l4 3.5-8 7" {...s} />;
    case "cell":
      return (
        <g>
          <circle cx={12} cy={9} r={1.6} fill="#fff" />
          <path d="M12 10.5V19M8.2 5.5a5.5 5.5 0 0 0 0 7M15.8 5.5a5.5 5.5 0 0 1 0 7" {...s} />
        </g>
      );
    case "link":
      return (
        <g>
          <path d="M10.5 13.5l3-3" {...s} />
          <path d="M9 11.5l-2 2a2.8 2.8 0 0 0 4 4l2-2M15 12.5l2-2a2.8 2.8 0 0 0-4-4l-2 2" {...s} />
        </g>
      );
    case "battery":
      return (
        <g>
          <rect x={4.5} y={8.5} width={13.5} height={7} rx={1.8} {...s} strokeWidth={1.5} />
          <rect x={6.3} y={10.2} width={8.5} height={3.6} rx={0.6} fill="#fff" />
          <path d="M19.6 11v2" {...s} strokeWidth={1.6} />
        </g>
      );
    case "gear":
      return (
        <g>
          <circle cx={12} cy={12} r={5.8} {...s} strokeWidth={2.4} strokeDasharray="2.3 2.25" />
          <circle cx={12} cy={12} r={2.2} {...s} strokeWidth={1.6} />
        </g>
      );
    case "access":
      return (
        <g>
          <circle cx={12} cy={6.6} r={1.6} fill="#fff" />
          <path d="M6.5 9.5h11M12 9.5v4.5l-2.6 5M12 14l2.6 5" {...s} />
        </g>
      );
    case "action":
      return <rect x={9.5} y={6} width={5} height={12} rx={2.5} {...s} />;
    case "appearance":
      return (
        <g>
          <circle cx={12} cy={12} r={6} {...s} />
          <path d="M12 6a6 6 0 0 1 0 12z" fill="#fff" />
        </g>
      );
    case "camera":
      return (
        <g>
          <path d="M5 9.2c0-.9.7-1.6 1.6-1.6h1.8l1.3-1.8h4.6l1.3 1.8h1.8c.9 0 1.6.7 1.6 1.6v7.2c0 .9-.7 1.6-1.6 1.6H6.6c-.9 0-1.6-.7-1.6-1.6z" {...s} strokeWidth={1.6} />
          <circle cx={12} cy={12.6} r={2.8} {...s} strokeWidth={1.6} />
        </g>
      );
    case "control":
      return (
        <g>
          <rect x={5} y={6.5} width={14} height={4.6} rx={2.3} {...s} strokeWidth={1.5} />
          <circle cx={16.6} cy={8.8} r={1.4} fill="#fff" />
          <rect x={5} y={12.9} width={14} height={4.6} rx={2.3} {...s} strokeWidth={1.5} />
          <circle cx={7.4} cy={15.2} r={1.4} fill="#fff" />
        </g>
      );
    case "sun":
      return (
        <g>
          <circle cx={12} cy={12} r={3.2} fill="#fff" />
          {Array.from({ length: 8 }).map((_, i) => {
            const a = (i * Math.PI) / 4;
            return <path key={i} d={`M${12 + Math.cos(a) * 5.6} ${12 + Math.sin(a) * 5.6}L${12 + Math.cos(a) * 7.4} ${12 + Math.sin(a) * 7.4}`} {...s} strokeWidth={1.7} />;
          })}
        </g>
      );
    default:
      return null;
  }
};

const RowIcon: React.FC<{ color: string; kind: string }> = ({ color, kind }) => (
  <div style={{ width: 30, height: 30, borderRadius: 8, background: color, flexShrink: 0 }}>
    <svg width={30} height={30} viewBox="-1 -1 26 26">
      <Glyph kind={kind} />
    </svg>
  </div>
);

const Chevron: React.FC = () => (
  <svg width={8} height={14} viewBox="0 0 8 14" style={{ marginLeft: 8 }}>
    <path d="M1.5 1.5 6.5 7l-5 5.5" stroke="rgba(60,60,67,0.3)" strokeWidth={2} fill="none" strokeLinecap="round" strokeLinejoin="round" />
  </svg>
);

export type Row = { label: string; value?: string; icon?: { color: string; kind: string }; chevron?: boolean };

const ROW_H = 52;

/** A grouped list section. `pressed` greys the row with that label. */
export const Group: React.FC<{ rows: Row[]; pressed?: string; pressAmt?: number; top?: number }> = ({ rows, pressed, pressAmt = 0, top = 0 }) => (
  <div style={{ margin: `${top}px 16px 0 16px`, borderRadius: 26, background: "#fff", overflow: "hidden" }}>
    {rows.map((r, i) => (
      <div
        key={r.label}
        style={{
          position: "relative",
          height: ROW_H,
          display: "flex",
          alignItems: "center",
          paddingLeft: 16,
          paddingRight: 18,
          background: r.label === pressed ? `rgba(209,209,214,${pressAmt})` : "transparent",
        }}
      >
        {r.icon && <RowIcon {...r.icon} />}
        <div style={{ marginLeft: r.icon ? 14 : 0, flex: 1, fontSize: 17, color: LABEL, letterSpacing: -0.3 }}>{r.label}</div>
        {r.value && <div style={{ fontSize: 17, color: SECONDARY, letterSpacing: -0.3 }}>{r.value}</div>}
        {(r.chevron ?? true) && <Chevron />}
        {i < rows.length - 1 && <div style={{ position: "absolute", left: r.icon ? 60 : 16, right: 0, bottom: 0, height: 0.5, background: SEP }} />}
      </div>
    ))}
  </div>
);

const BackButton: React.FC = () => (
  <div
    style={{
      position: "absolute",
      left: 16,
      top: 58,
      width: 44,
      height: 44,
      borderRadius: 22,
      background: "rgba(255,255,255,0.85)",
      boxShadow: "0 1px 6px rgba(0,0,0,0.08)",
      display: "flex",
      alignItems: "center",
      justifyContent: "center",
    }}
  >
    <svg width={12} height={20} viewBox="0 0 12 20">
      <path d="M9.5 2 2 10l7.5 8" stroke="#000" strokeWidth={2.4} fill="none" strokeLinecap="round" strokeLinejoin="round" />
    </svg>
  </div>
);

const Page: React.FC<{ title?: string; children: React.ReactNode }> = ({ title, children }) => (
  <div style={{ position: "absolute", inset: 0, width: W, height: H, background: BG, fontFamily: SF, overflow: "hidden" }}>
    {title && (
      <>
        <BackButton />
        <div style={{ position: "absolute", left: 0, right: 0, top: 69, textAlign: "center", fontSize: 17, fontWeight: 600, letterSpacing: -0.4 }}>{title}</div>
      </>
    )}
    {children}
  </div>
);

export const FIRST_PAGE: Row[][] = [
  [
    { label: "Wi-Fi", value: "Home", icon: { color: "#007AFF", kind: "wifi" } },
    { label: "Bluetooth", value: "On", icon: { color: "#007AFF", kind: "bt" } },
    { label: "Cellular", icon: { color: "#34C759", kind: "cell" } },
    { label: "Personal Hotspot", icon: { color: "#34C759", kind: "link" } },
    { label: "Battery", icon: { color: "#34C759", kind: "battery" } },
  ],
  [
    { label: "General", icon: { color: "#8E8E93", kind: "gear" } },
    { label: "Accessibility", icon: { color: "#007AFF", kind: "access" } },
    { label: "Action Button", icon: { color: "#007AFF", kind: "action" } },
    { label: "Appearance", icon: { color: "#1C1C1E", kind: "appearance" } },
    { label: "Camera", icon: { color: "#8E8E93", kind: "camera" } },
    { label: "Control Center", icon: { color: "#8E8E93", kind: "control" } },
    { label: "Display & Brightness", icon: { color: "#007AFF", kind: "sun" } },
  ],
];
/** Where the Battery row sits on the first page. */
export const BATTERY_ROW_Y = 110 + 4.5 * ROW_H;

export const SettingsHome: React.FC<{ pressed?: string; pressAmt?: number }> = ({ pressed, pressAmt }) => (
  <Page>
    <div style={{ position: "absolute", left: 20, top: 58, fontSize: 34, fontWeight: 700, letterSpacing: 0.2 }}>Settings</div>
    <div style={{ position: "absolute", top: 110, left: 0, right: 0 }}>
      <Group rows={FIRST_PAGE[0]} pressed={pressed} pressAmt={pressAmt} />
      <Group rows={FIRST_PAGE[1]} top={22} />
    </div>
    <div
      style={{
        position: "absolute",
        left: 20,
        right: 20,
        bottom: 30,
        height: 48,
        borderRadius: 24,
        background: "rgba(255,255,255,0.9)",
        boxShadow: "0 2px 14px rgba(0,0,0,0.1)",
        display: "flex",
        alignItems: "center",
        paddingLeft: 16,
        fontSize: 17,
        color: SECONDARY,
        gap: 7,
      }}
    >
      <svg width={17} height={17} viewBox="0 0 17 17">
        <circle cx={7} cy={7} r={5.5} stroke={SECONDARY} strokeWidth={2} fill="none" />
        <path d="M11.2 11.2 15.5 15.5" stroke={SECONDARY} strokeWidth={2.2} strokeLinecap="round" />
      </svg>
      Search
    </div>
  </Page>
);

const BARS = [0.35, 0.3, 0.42, 0.6, 0.72, 0.55, 0.4, 0.66, 0.82, 0.9, 0.78, 0.62, 0.5, 0.7, 0.86, 0.95, 1, 0.92, 0.84, 0.8, 0.88, 0.96, 1, 1];

export const BATTERY_HEALTH_ROW_Y = 446 + 0.5 * ROW_H;

export const BatteryPage: React.FC<{ pressed?: string; pressAmt?: number }> = ({ pressed, pressAmt }) => (
  <Page title="Battery">
    <div style={{ position: "absolute", top: 122, left: 16, right: 16, height: 300, borderRadius: 26, background: "#fff", padding: "18px 18px" }}>
      <div style={{ fontSize: 13, color: SECONDARY, fontWeight: 600, letterSpacing: -0.1 }}>BATTERY LEVEL</div>
      <div style={{ display: "flex", alignItems: "baseline", gap: 8, marginTop: 4 }}>
        <div style={{ fontSize: 34, fontWeight: 700, letterSpacing: 0.2 }}>100%</div>
        <div style={{ fontSize: 15, color: SECONDARY }}>Last charged to 100%</div>
      </div>
      <div style={{ position: "relative", marginTop: 18, height: 170, borderBottom: `1px solid ${SEP}` }}>
        {[0, 1, 2].map((i) => (
          <div key={i} style={{ position: "absolute", left: 0, right: 30, top: i * 56, height: 0.5, background: SEP }} />
        ))}
        {["100%", "50%", "0%"].map((l, i) => (
          <div key={l} style={{ position: "absolute", right: 0, top: i * 56 + (i === 2 ? 60 : -8), fontSize: 11, color: SECONDARY }}>{l}</div>
        ))}
        <div style={{ position: "absolute", left: 0, right: 34, bottom: 0, height: 168, display: "flex", alignItems: "flex-end", gap: 5 }}>
          {BARS.map((b, i) => (
            <div key={i} style={{ flex: 1, height: b * 150, borderRadius: 1.5, background: "#34C759" }} />
          ))}
        </div>
      </div>
      <div style={{ display: "flex", justifyContent: "space-between", marginTop: 6, marginRight: 34, fontSize: 11, color: SECONDARY }}>
        <span>12 A</span>
        <span>6</span>
        <span>12 P</span>
        <span>6</span>
      </div>
    </div>
    <div style={{ position: "absolute", top: 446, left: 0, right: 0 }}>
      <Group rows={[{ label: "Battery Health" }, { label: "Charging" }, { label: "Power Mode" }]} pressed={pressed} pressAmt={pressAmt} />
    </div>
  </Page>
);

export const BatteryHealthPage: React.FC = () => (
  <Page title="Battery Health">
    <div style={{ position: "absolute", top: 122, left: 0, right: 0 }}>
      <Group rows={[{ label: "Battery Health", value: "Normal", chevron: false }]} />
      <div style={{ margin: "8px 36px 0 36px", fontSize: 13, lineHeight: 1.35, color: SECONDARY }}>
        This is a measure of battery capacity relative to when it was new. Lower capacity may result in fewer hours of usage between charges.
      </div>
      <Group
        top={24}
        rows={[
          { label: "Maximum Capacity", value: "92%", chevron: false },
          { label: "Cycle Count", value: "318", chevron: false },
          { label: "Manufacture Date", value: "August 2024", chevron: false },
          { label: "First Use", value: "September 2024", chevron: false },
        ]}
      />
    </div>
  </Page>
);
